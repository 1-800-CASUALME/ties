import Foundation

/// Orchestrates AI extraction across a batch of people: for each, gathers the accepted
/// candidate's pages, picks the model by how hard the person looks, runs it to pull out
/// `ProfileFacts`, embeds the result, and writes a `Profile` to the `Store`. Streams
/// `ScanProgress` as the run proceeds.
///
/// Two providers, one per `ProviderRole`: an easy person (`Difficulty`) goes to `fast`, a hard
/// one to `deep`, and a fast answer that turns out wrong — a broken schema, a prompt too large
/// for its window, a fact check that knocks most of it out — is retried once on `deep`. That
/// escalation is what makes the small default safe: "too small" costs one extra call on a
/// minority of people rather than a worse profile the user never learns about.
///
/// Mirrors `Scanner`'s `AsyncStream`/continuation/cancellation pattern exactly: only one run
/// can be active at a time, and a `run(personIds:)` call while another is still in progress is
/// rejected with an immediate, single-event stream rather than disturbing the active run.
/// Cancelling stops starting new people; people already in flight finish normally.
public actor Extractor {
    private let store: Store
    private let fast: any AIProvider
    private let deep: any AIProvider
    private let embedder: any Embedder
    private let concurrency: Int
    /// The §7.6 second pass, or `nil` when fact-checking is off. It runs on `fast`: checking
    /// is a `.fast` job by design, and the escalation rule is built on its answer.
    private let factChecker: FactChecker?
    /// The role every person in the active run is sent to, or `nil` to route by difficulty.
    private var forcedRole: ProviderRole?

    private var cancelled = false
    private var continuation: AsyncStream<ScanProgress>.Continuation?
    /// The `Task` running the active `execute(personIds:)`. Kept so a run in progress is
    /// visible/trackable beyond just the continuation; `run(personIds:)` is rejected while this
    /// (or `continuation`) is non-nil.
    private var runTask: Task<Void, Never>?
    private var completed = 0
    private var total = 0

    /// `factCheck` adds the §7.6 pass: every extracted fact is re-read against the pages it
    /// cites and marked supported or not before the profile is saved. It costs one extra model
    /// call per person, which is why it is opt-in.
    public init(
        store: Store,
        fast: any AIProvider,
        deep: any AIProvider,
        embedder: any Embedder,
        concurrency: Int = 2,
        factCheck: Bool = false
    ) {
        self.store = store
        self.fast = fast
        self.deep = deep
        self.embedder = embedder
        self.concurrency = concurrency
        self.factChecker = factCheck ? FactChecker(provider: fast) : nil
    }

    /// One provider for both roles: every person goes to it, and nothing ever escalates,
    /// because there is nothing bigger to escalate to.
    public init(
        store: Store,
        provider: any AIProvider,
        embedder: any Embedder,
        concurrency: Int = 2,
        factCheck: Bool = false
    ) {
        self.init(store: store, fast: provider, deep: provider, embedder: embedder, concurrency: concurrency, factCheck: factCheck)
    }

    /// Starts extracting `personIds` and returns immediately with a stream of progress events.
    /// The actual work runs in a `Task` owned by the actor, so the stream keeps delivering
    /// events even if the caller doesn't stay suspended on this call. The stream's final event
    /// always has `finished == true`.
    ///
    /// `role` forces every person in the run to that provider — `.deep` is the "Redo with the
    /// smart model" button. `nil` routes each person by `Difficulty`.
    ///
    /// If a run is already active, this call doesn't touch it: it returns a separate stream
    /// whose only event is `ScanProgress(completed: 0, total: 0, waitingFor: "Another
    /// extraction is running", finished: true)`.
    public func run(personIds: [String], role: ProviderRole? = nil) -> AsyncStream<ScanProgress> {
        guard continuation == nil else {
            let (busyStream, busyContinuation) = AsyncStream<ScanProgress>.makeStream(of: ScanProgress.self)
            busyContinuation.yield(ScanProgress(completed: 0, total: 0, currentName: nil, waitingFor: "Another extraction is running", finished: true))
            busyContinuation.finish()
            return busyStream
        }

        let (stream, continuation) = AsyncStream<ScanProgress>.makeStream(of: ScanProgress.self)
        self.continuation = continuation
        self.completed = 0
        self.total = personIds.count
        self.cancelled = false
        self.forcedRole = role

        runTask = Task {
            await self.execute(personIds: personIds)
        }

        return stream
    }

    /// Stops scheduling any further people once already-in-flight ones finish; the stream ends
    /// (with a final `finished == true` event) once nothing is left in flight.
    public func cancel() {
        cancelled = true
    }

    private func execute(personIds: [String]) async {
        do {
            try store.enqueue(kind: .extract, personIds: personIds)
        } catch {
            continuation?.yield(ScanProgress(completed: completed, total: total, waitingFor: "\(error)", finished: true))
            finishStream()
            return
        }

        let maxInFlight = max(1, concurrency)

        await withTaskGroup(of: String.self) { group in
            var index = 0
            var inFlight = 0

            func startNext() {
                guard !cancelled, index < personIds.count else { return }
                let personId = personIds[index]
                index += 1
                inFlight += 1
                group.addTask {
                    await self.extractPerson(personId: personId)
                }
            }

            while inFlight < maxInFlight, index < personIds.count {
                if cancelled { break }
                startNext()
            }

            while let finishedName = await group.next() {
                inFlight -= 1
                completed += 1
                continuation?.yield(ScanProgress(completed: completed, total: total, currentName: finishedName, finished: false))

                if !cancelled {
                    startNext()
                }
            }
        }

        continuation?.yield(ScanProgress(completed: completed, total: total, finished: true))
        finishStream()
    }

    private func finishStream() {
        continuation?.finish()
        continuation = nil
        runTask = nil
    }

    /// Runs extraction for one person: skips people with nothing to go on, otherwise routes
    /// them to a provider, calls it (escalating to `deep` if the fast answer fails), embeds the
    /// result, and writes the `Profile`. Returns the person's display name (for progress
    /// reporting). Job state ends `.done` once a profile is written, `.skipped` when there's
    /// nothing to extract from, and `.failed` only if the store write or the provider call
    /// throws — an embedding failure alone does not fail the job (the profile is still saved,
    /// with `embedding: nil`).
    private func extractPerson(personId: String) async -> String {
        let existingPerson = try? store.person(id: personId)
        let displayName = existingPerson?.displayName ?? personId

        continuation?.yield(ScanProgress(completed: completed, total: total, currentName: displayName, finished: false))

        do {
            try store.setJob(kind: .extract, personId: personId, state: .running)

            guard let person = existingPerson else {
                try? store.setJob(kind: .extract, personId: personId, state: .failed, error: "person \(personId) not found")
                return displayName
            }

            let pages = try store.pagesForAccepted(personId: personId)

            // Nothing to extract from: no pages, and the address book itself has no
            // organization/job title either.
            if pages.isEmpty, person.organization == nil, person.jobTitle == nil {
                try store.setJob(kind: .extract, personId: personId, state: .skipped)
                return displayName
            }

            let channels = try store.channels(personId: personId)
            let input = ExtractionInput(person: person, channels: channels, pages: pages)
            let role = try forcedRole ?? routedRole(person: person, pages: pages)
            var used = provider(for: role)
            var facts: ProfileFacts

            do {
                facts = try await used.extract(input)
            } catch let error where role == .fast && canEscalate && Self.isWorthRetryingDeep(error) {
                used = deep
                facts = try await deep.extract(input)
            }

            // The fact check runs on the merged facts, before they are embedded and saved, so
            // the profile lands already marked. A checker that fails is not worth failing the
            // extraction over: the facts are still good, they are just still unchecked
            // (`supported == nil`), and the next run can check them again. It does say so,
            // though — a provider whose fact-check answers never parse would otherwise look
            // exactly like a provider that finds every fact supported.
            if let factChecker {
                var checked = false
                do {
                    facts = try await factChecker.check(facts, pages: pages)
                    checked = true
                } catch let error as CancellationError {
                    // Cancellation is not a failed fact check, it is the run being stopped:
                    // swallowing it here would make this person finish as if nothing happened.
                    throw error
                } catch {
                    continuation?.yield(ScanProgress(
                        completed: completed, total: total, currentName: displayName,
                        waitingFor: nil, finished: false,
                        notice: "Fact check unavailable for \(displayName)"
                    ))
                }

                // The check knocking most of the fast model's facts out means it invented
                // them: extract again on the deep model and keep whichever answer the check
                // likes better (ties go to deep, which had the same evidence and more
                // reasoning to spend on it). A deep model that fails here leaves the checked
                // fast facts in place — they are marked, so the user can see what stood.
                if checked, role == .fast, used.spec.id == fast.spec.id, used.model == fast.model,
                   canEscalate, Self.isMostlyUnsupported(facts) {
                    do {
                        let retried = try await factChecker.check(try await deep.extract(input), pages: pages)
                        if Self.supportedCount(retried) >= Self.supportedCount(facts) {
                            facts = retried
                            used = deep
                        }
                    } catch let error as CancellationError {
                        throw error
                    } catch {
                        continuation?.yield(ScanProgress(
                            completed: completed, total: total, currentName: displayName,
                            waitingFor: nil, finished: false,
                            notice: "Could not retry \(displayName) on the deep model"
                        ))
                    }
                }
            }

            let confidence = pages.isEmpty ? 0.3 : min(1.0, 0.4 + 0.1 * Double(pages.count))

            var embedding: [Float]?
            do {
                embedding = try await embedder.embed(person.displayName + "\n" + facts.searchableText)
            } catch {
                // The embedding is a nice-to-have on top of the extracted facts, not something
                // worth failing the whole job over — save the profile without one and surface
                // the failure through `waitingFor` once, so observers can see it happened.
                embedding = nil
                continuation?.yield(ScanProgress(completed: completed, total: total, currentName: displayName, waitingFor: "\(error)", finished: false))
            }

            let profile = Profile(
                personId: personId,
                facts: facts,
                confidence: confidence,
                providerId: used.spec.id,
                model: used.model,
                embedding: embedding,
                embedderId: embedder.id
            )
            try store.upsertProfile(profile)
            try store.setJob(kind: .extract, personId: personId, state: .done)
        } catch {
            try? store.setJob(kind: .extract, personId: personId, state: .failed, error: "\(error)")
        }

        return displayName
    }

    /// Where `Difficulty` sends this person: the scorer's candidates, the best candidate's
    /// evidence, and the pages the model is about to read.
    private func routedRole(person: Person, pages: [SourcePage]) throws -> ProviderRole {
        let candidates = try store.candidates(personId: person.id)
        let evidence = try Difficulty.bestCandidate(in: candidates).map { try store.evidence(candidateId: $0.id) } ?? []
        let report = Difficulty.of(person: person, candidates: candidates, evidence: evidence, pages: pages)
        return report.difficulty == .hard ? .deep : .fast
    }

    private func provider(for role: ProviderRole) -> any AIProvider {
        role == .deep ? deep : fast
    }

    /// True when `deep` is a different model from `fast`. With one provider for both roles a
    /// retry would ask the same model the same question, so nothing escalates.
    private var canEscalate: Bool {
        deep.spec.id != fast.spec.id || deep.model != fast.model
    }

    /// The failures a bigger model might fix: a prompt that didn't fit the window, an answer
    /// that wasn't the schema — and, deliberately, *any* `badResponse`, not just the ones that
    /// read like a model getting it wrong.
    ///
    /// `ProviderError` does not separate "the model answered badly" from "the call didn't
    /// work": a refusal, an empty completion, an HTTP 500 and a request that timed out all
    /// arrive as `.badResponse(String)`, and the only way to tell them apart here would be to
    /// match on the message text, which goes quietly stale the first time someone rewords one.
    /// So the rule errs towards retrying. Being wrong costs one extra call on a person whose
    /// run was already failing; narrowing it wrongly costs a profile the user never gets and
    /// never learns was possible. `.unauthorized`, `.notInstalled` and `.unavailable` are
    /// still out — those are the same answer from any model.
    private static func isWorthRetryingDeep(_ error: any Error) -> Bool {
        switch error {
        case ProviderError.badResponse, ProviderError.contextTooLarge: return true
        case is DecodingError: return true
        default: return false
        }
    }

    /// True when the check rejected more facts than it kept, and at least two: one bad fact
    /// out of one is a bad fact, not a model that made things up.
    private static func isMostlyUnsupported(_ facts: ProfileFacts) -> Bool {
        let flags = checkedFlags(facts)
        let unsupported = flags.filter { !$0 }.count
        return unsupported > flags.count - unsupported && unsupported >= 2
    }

    private static func supportedCount(_ facts: ProfileFacts) -> Int {
        checkedFlags(facts).filter { $0 }.count
    }

    /// Every `supported` verdict over the sourced fact lists, unchecked facts left out. The
    /// same flatten `FactChecker` fills in, so the two always count the same facts.
    private static func checkedFlags(_ facts: ProfileFacts) -> [Bool] {
        facts.sourcedFacts.compactMap(\.supported)
    }
}
