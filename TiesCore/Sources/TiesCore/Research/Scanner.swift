import Foundation

/// Orchestrates a research scan across a batch of people: runs every `Probe` for each person,
/// groups and scores the resulting findings, writes the candidates to the `Store`, and streams
/// `ScanProgress` as the run proceeds. Supports pausing (stops starting new people, lets
/// in-flight ones finish) and cancelling (same, but the stream ends promptly afterward, even
/// mid-backoff). Only one run can be active at a time; a `run(personIds:)` call while another is
/// still in progress is rejected with an immediate, single-event stream rather than disturbing
/// the active run.
public actor Scanner {
    /// Shown once the search backend has challenged twice in a row and web search is off for
    /// the rest of the run.
    public static let searchSkippedNotice = "The search engine is blocking searches, so the rest of this run skips the web. Switch engine or research again later."

    /// How many refusals in a row it takes to stop trusting the key. Three, not one: a single
    /// 403 can be a rate limit wearing the wrong status code, and swapping engines over that
    /// would cost more than waiting.
    public static let maxKeyFailures = 3

    /// Shown once an engine has refused the key `maxKeyFailures` times: what happened, and what
    /// the run is doing about it. Built here rather than at the call site so the Scan screen —
    /// and the tests — can match on the exact words.
    public static func keyRefusedNotice(engine: String, fallback: String?, outOfCredit: Bool = false) -> String {
        let what = outOfCredit ? "\(engine) says your key has no credit left." : "\(engine) refused your key."
        guard let fallback else {
            return "\(what) The rest of this run skips the web."
        }
        return "\(what) Searching \(fallback) instead."
    }

    private let store: Store
    /// Mutable because a search probe whose key is refused is swapped, once, for one pointed at
    /// `searchFallback` — the rest of the run keeps its shape, on an engine that answers.
    private var probes: [any Probe]
    private let client: any HTTPClient
    private let weights: ScoringWeights
    /// How deeply each person is researched. Quick skips web search entirely for anyone whose
    /// own links already say who they are.
    private let mode: ScanMode
    private let concurrency: Int
    /// How long to back off after a `SearchBackendError.challenge` before retrying the probe
    /// once. An `init` parameter (rather than a hardcoded 300s) so tests can shorten it.
    private let challengeBackoff: Duration
    /// The wall clock one person gets before the rest of their probes are given up on (spec
    /// §5). `nil` means no cap. Defaults to the mode's own budget; an `init` parameter so tests
    /// can shorten it to something a test can wait out.
    private let perPersonBudget: Duration?
    /// The engine to continue on when the chosen one refuses the key — DuckDuckGo in the app,
    /// which needs none. `nil` means there is nowhere to go and the rest of the run skips the
    /// web, which is still better than a scan that silently finds nothing.
    private let searchFallback: (any SearchBackend)?
    private let clock = ContinuousClock()

    private var paused = false
    private var cancelled = false
    /// Consecutive backend challenges per probe in this run. After `maxChallenges` that probe
    /// is skipped for the remaining people instead of stalling every one of them.
    private var challenges: [String: Int] = [:]
    private let maxChallenges = 2
    private var skippedProbes: Set<String> = []
    /// Consecutive key refusals in this run, counted across everybody rather than per person: a
    /// wrong key is wrong for all of them, and a per-person count would take `concurrency`
    /// times as many people to reach the limit. Reset by any search probe that does answer.
    private var keyFailures = 0
    /// True once the swap has happened. However many refusals follow, the fallback is applied
    /// exactly once per run.
    private var fallbackApplied = false
    /// The refusal the run has to own up to, repeated on every later event so somebody who
    /// looks up mid-run still sees it, and on the final event so the screen does not move on.
    private var keyRefusal: KeyRefusal?
    /// The last search engine to refuse its key in this run, kept for a run too short to reach
    /// `maxKeyFailures`: re-researching one person meets the refusal once, and must still say so.
    private var lastRefusal: (engineId: String, outOfCredit: Bool)?
    private var continuation: AsyncStream<ScanProgress>.Continuation?
    /// The `Task` running the active `execute(personIds:)`. Kept so a run in progress is
    /// visible/trackable beyond just the continuation; `run(personIds:)` is rejected while this
    /// (or `continuation`) is non-nil.
    private var runTask: Task<Void, Never>?
    private var completed = 0
    private var total = 0

    public init(
        store: Store,
        probes: [any Probe],
        client: any HTTPClient,
        weights: ScoringWeights = .default,
        mode: ScanMode = .thorough,
        concurrency: Int = 4,
        challengeBackoff: Duration = .seconds(60),
        perPersonBudget: Duration? = nil,
        searchFallback: (any SearchBackend)? = nil
    ) {
        self.store = store
        self.probes = probes
        self.client = client
        self.weights = weights
        self.mode = mode
        self.concurrency = concurrency
        self.challengeBackoff = challengeBackoff
        self.perPersonBudget = perPersonBudget ?? mode.perPersonBudget
        self.searchFallback = searchFallback
    }

    /// The run-level warning to hang on the next progress event. A refused key outranks a bot
    /// wall, because it is the one the user can do something about.
    private var currentNotice: String? {
        keyRefusal?.notice ?? (skippedProbes.isEmpty ? nil : Scanner.searchSkippedNotice)
    }

    /// Starts scanning `personIds` and returns immediately with a stream of progress events.
    /// The actual work runs in a `Task` owned by the actor (independent of the caller's task),
    /// so the stream keeps delivering events even if the caller doesn't stay suspended on this
    /// call. The stream's final event always has `finished == true` — whether the run completes
    /// normally, fails to enqueue, or (see below) is rejected outright.
    ///
    /// If a scan is already running, this call doesn't touch it: it returns a separate stream
    /// whose only event is `ScanProgress(completed: 0, total: 0, waitingFor: "Another scan is
    /// running", finished: true)`.
    public func run(personIds: [String]) -> AsyncStream<ScanProgress> {
        guard continuation == nil else {
            let (busyStream, busyContinuation) = AsyncStream<ScanProgress>.makeStream(of: ScanProgress.self)
            busyContinuation.yield(ScanProgress(completed: 0, total: 0, currentName: nil, waitingFor: "Another scan is running", finished: true))
            busyContinuation.finish()
            return busyStream
        }

        let (stream, continuation) = AsyncStream<ScanProgress>.makeStream(of: ScanProgress.self)
        self.continuation = continuation
        self.completed = 0
        self.total = personIds.count
        self.cancelled = false
        self.challenges = [:]
        self.skippedProbes = []
        self.keyFailures = 0
        self.fallbackApplied = false
        self.keyRefusal = nil
        self.lastRefusal = nil
        self.paused = false

        runTask = Task {
            await self.execute(personIds: personIds)
        }

        return stream
    }

    /// Stops starting new people once the current batch finishes; in-flight people run to
    /// completion. Checked before every new person is scheduled.
    public func pause() {
        paused = true
    }

    public func resume() {
        paused = false
    }

    /// Stops scheduling any further people. People already in flight finish normally, but a
    /// probe currently backing off after a challenge/rate-limit response gives up its retry
    /// promptly (within one backoff-polling interval) rather than waiting out the full delay.
    /// The stream ends (with a final `finished == true` event) once nothing is left in flight.
    public func cancel() {
        cancelled = true
    }

    private func execute(personIds: [String]) async {
        do {
            try store.enqueue(kind: .scan, personIds: personIds)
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
                    await self.scanPerson(personId: personId)
                }
            }

            while inFlight < maxInFlight, index < personIds.count {
                await waitWhilePaused()
                if cancelled { break }
                startNext()
            }

            while let finishedName = await group.next() {
                inFlight -= 1
                completed += 1
                continuation?.yield(ScanProgress(completed: completed, total: total, currentName: finishedName, finished: false, notice: currentNotice, keyRefusal: keyRefusal))

                // The pause gate sits immediately before `startNext()` (not before this whole
                // block) so a completion that arrives while paused is still counted and
                // reported right away; only *starting the next person* waits on `resume()`.
                if !cancelled {
                    await waitWhilePaused()
                    if !cancelled {
                        startNext()
                    }
                }
            }
        }

        // A run that ends on refusals, with nothing since that answered, has a bad key whether
        // or not it lasted long enough to reach `maxKeyFailures` — one person researched again
        // meets the refusal exactly once. The people it met were searched on the fallback or
        // left failed; either way the run is not a success to move on from in silence.
        if keyRefusal == nil, keyFailures > 0, let lastRefusal {
            keyRefusal = KeyRefusal(
                engineId: lastRefusal.engineId,
                outOfCredit: lastRefusal.outOfCredit,
                fallbackId: searchFallback?.id
            )
        }
        continuation?.yield(ScanProgress(completed: completed, total: total, finished: true, notice: currentNotice, keyRefusal: keyRefusal))
        finishStream()
    }

    /// Hosts where a link says nothing about who owns it: shorteners, and the stores of files
    /// and videos anyone can post to.
    private static let sharedHosts = [
        "bit.ly", "t.co", "lnkd.in", "goo.gl", "tinyurl.com", "wa.me", "t.me",
        "youtube.com", "youtu.be", "docs.google.com", "drive.google.com",
    ]

    /// True when a link the person shared themselves is worth fetching as their identity: a
    /// profile on linkedin.com, github.com or x.com, or their own domain. `SignalRules` only
    /// keeps identity-shaped URLs in the first place, so everything that isn't behind a
    /// shortener or on a file/video host is one of those two.
    static func isCandidateWorthy(_ url: String) -> Bool {
        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host?.lowercased() else { return false }
        return !sharedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private func waitWhilePaused() async {
        while paused && !cancelled {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Sleeps for `duration`, but in ≤250ms chunks, re-checking `cancelled` between each chunk —
    /// so a `cancel()` fired mid-backoff is observed within one chunk instead of only after the
    /// whole duration (which, for a 300s challenge backoff, would otherwise make `cancel()`
    /// effectively unusable for minutes).
    private func sleepUnlessCancelled(_ duration: Duration) async {
        var remaining = duration
        let chunk = Duration.milliseconds(250)
        while remaining > .zero, !cancelled {
            let step = min(remaining, chunk)
            try? await Task.sleep(for: step)
            remaining -= step
        }
    }

    private func finishStream() {
        continuation?.finish()
        continuation = nil
        runTask = nil
    }

    /// Runs every probe for one person, scores the findings, and writes the resulting
    /// candidates to the store. Returns the person's display name (for progress reporting).
    /// Job state ends `.done` once the person has been processed, even if some probes failed
    /// (those are logged and skipped); it ends `.failed` only if the store write throws or
    /// building the `ProbeInput` throws.
    private func scanPerson(personId: String) async -> String {
        let existingPerson = try? store.person(id: personId)
        let displayName = existingPerson?.displayName ?? personId

        continuation?.yield(ScanProgress(completed: completed, total: total, currentName: displayName, finished: false))

        do {
            try store.setJob(kind: .scan, personId: personId, state: .running)

            guard let person = existingPerson else {
                try? store.setJob(kind: .scan, personId: personId, state: .failed, error: "person \(personId) not found")
                return displayName
            }

            // The channels research is allowed to see: a person in a group the user marked
            // private keeps their email and phone out of every query.
            let channels = try store.researchChannels(personId: personId)
            let signals = try? store.signals(personId: personId)
            let probeInput = ProbeInput(person: person, channels: channels, signals: signals)
            // A local binding, because the closures the budget runs the probes in are
            // `@Sendable` and may not capture the actor implicitly.
            let client = self.client

            var findings: [ProbeFinding] = []
            var errors: [String] = []
            var finishedStages: [String] = []
            /// The engine refused this person's search and there was no other to ask.
            var webRefused = false

            // The page probe can run twice for one person — once on the links they shared, once
            // on the URLs on their contact card — and the progress line should say "their pages"
            // once either way.
            func finishStage(_ stage: String) {
                guard !finishedStages.contains(stage) else { return }
                finishedStages.append(stage)
            }

            // A link the person shared or signed with themselves settles who they are, so it is
            // fetched directly rather than hoped for in a search result. In quick mode that
            // makes the web search redundant — the expensive probe skipped for the one case
            // where its answer is already known.
            // Whatever the probes have found when the person's wall clock runs out is what
            // gets scored (spec §5). The deadline is the person's, not the run's: every person
            // gets the same budget however slow the one before them was.
            let deadline = perPersonBudget.map { clock.now.advanced(by: $0) }
            var budgetSpent = false

            /// Everything from `position` on never got its turn.
            func recordBudgetExceeded(from position: Int) {
                budgetSpent = true
                for probe in probes[position...] {
                    errors.append("\(probe.id): budget exceeded")
                }
            }

            let selfLinks = (signals?.links ?? []).filter(Scanner.isCandidateWorthy)
            let skipSearch = mode == .quick && !selfLinks.isEmpty
            if !selfLinks.isEmpty {
                // The probe list's own page probe where there is one, so the run's page budget
                // is the mode's either way.
                let pageProbe = probes.compactMap { $0 as? PageFetchProbe }.first ?? PageFetchProbe(maxPages: mode.pagesFetched)
                continuation?.yield(ScanProgress(
                    completed: completed, total: total, currentName: displayName, finished: false,
                    stage: pageProbe.displayName, finishedStages: finishedStages,
                    notice: currentNotice, keyRefusal: keyRefusal
                ))
                do {
                    findings += try await withinBudget(deadline) {
                        await pageProbe.fetchDirect(urls: selfLinks, input: probeInput, client: client)
                    }
                    finishStage(pageProbe.displayName)
                } catch is BudgetExceeded {
                    recordBudgetExceeded(from: 0)
                } catch {
                    errors.append("\(pageProbe.id): \(error)")
                }
            }

            for (position, probe) in probes.enumerated() where !budgetSpent {
                if skipSearch, probe.id == "search" {
                    continue
                }
                if skippedProbes.contains(probe.id) {
                    errors.append("\(probe.id): skipped after repeated challenges")
                    continue
                }
                continuation?.yield(ScanProgress(
                    completed: completed, total: total, currentName: displayName, finished: false,
                    stage: probe.displayName, finishedStages: finishedStages,
                    notice: currentNotice, keyRefusal: keyRefusal
                ))
                do {
                    let result = try await withinBudget(deadline) { try await probe.run(probeInput, client: client) }
                    findings.append(contentsOf: result)
                    challenges[probe.id] = 0
                    // "Consecutive" means what it says: an engine that answers has earned back
                    // the benefit of the doubt for the next three.
                    if probe is SearchProbe { keyFailures = 0 }
                    finishStage(probe.displayName)
                } catch is BudgetExceeded {
                    recordBudgetExceeded(from: position)
                } catch SearchBackendError.challenge {
                    challenges[probe.id, default: 0] += 1
                    if challenges[probe.id, default: 0] >= maxChallenges {
                        skippedProbes.insert(probe.id)
                        errors.append("\(probe.id): skipped after repeated challenges")
                        continuation?.yield(ScanProgress(
                            completed: completed, total: total, currentName: displayName, finished: false,
                            stage: probe.displayName, finishedStages: finishedStages,
                            notice: currentNotice, keyRefusal: keyRefusal
                        ))
                        continue
                    }
                    continuation?.yield(ScanProgress(
                        completed: completed, total: total, currentName: displayName,
                        waitingFor: "DuckDuckGo", finished: false,
                        stage: probe.displayName, finishedStages: finishedStages
                    ))
                    await sleepUnlessCancelled(challengeBackoff)
                    if !cancelled {
                        do {
                            let retryResult = try await withinBudget(deadline) { try await probe.run(probeInput, client: client) }
                            findings.append(contentsOf: retryResult)
                            challenges[probe.id] = 0
                            finishStage(probe.displayName)
                        } catch is BudgetExceeded {
                            recordBudgetExceeded(from: position)
                        } catch {
                            errors.append("\(probe.id): \(error)")
                            if case SearchBackendError.challenge = error {
                                challenges[probe.id, default: 0] += 1
                                if challenges[probe.id, default: 0] >= maxChallenges {
                                    skippedProbes.insert(probe.id)
                                }
                            }
                        }
                    }
                } catch HTTPError.rateLimited(let retryAfter) {
                    let clampedRetryAfter = min(retryAfter, 120)
                    await sleepUnlessCancelled(.seconds(clampedRetryAfter))
                    if !cancelled {
                        do {
                            let retryResult = try await withinBudget(deadline) { try await probe.run(probeInput, client: client) }
                            findings.append(contentsOf: retryResult)
                            finishStage(probe.displayName)
                        } catch is BudgetExceeded {
                            recordBudgetExceeded(from: position)
                        } catch {
                            errors.append("\(probe.id): \(error)")
                        }
                    }
                } catch let error as SearchBackendError where error.isKeyProblem {
                    // A refused or exhausted key fails every query the same way, so the run
                    // stops asking that engine rather than filling a progress bar with nothing.
                    errors.append("\(probe.id): \(error)")
                    keyFailures += 1
                    let searchProbe = probe as? SearchProbe
                    if let searchProbe {
                        lastRefusal = (searchProbe.backendId, error == .outOfCredit)
                    }
                    if keyFailures >= Scanner.maxKeyFailures, !fallbackApplied, let searchProbe {
                        fallbackApplied = true
                        if let searchFallback {
                            probes[position] = SearchProbe(backend: searchFallback, mode: mode)
                        } else {
                            skippedProbes.insert(probe.id)
                        }
                        keyRefusal = KeyRefusal(
                            engineId: searchProbe.backendId,
                            outOfCredit: error == .outOfCredit,
                            fallbackId: searchFallback?.id
                        )
                        continuation?.yield(ScanProgress(completed: completed, total: total, currentName: displayName, finished: false, stage: probe.displayName, finishedStages: finishedStages, notice: currentNotice, keyRefusal: keyRefusal))
                    }
                    // This person's own search was the one refused, and nothing after this
                    // point would search for them again: the swap above only helps whoever
                    // starts next. So they are searched on the free engine now, while their
                    // budget still runs — the people before the third refusal were exactly the
                    // ones a scan used to mark done with nothing from the web. With nowhere to
                    // fall back to, they end failed instead, so the next run picks them up.
                    if searchProbe != nil {
                        if let searchFallback, !cancelled {
                            let rescue = SearchProbe(backend: searchFallback, mode: mode)
                            do {
                                findings += try await withinBudget(deadline) { try await rescue.run(probeInput, client: client) }
                                finishStage(probe.displayName)
                            } catch is BudgetExceeded {
                                recordBudgetExceeded(from: position)
                            } catch {
                                errors.append("\(probe.id) on \(searchFallback.id): \(error)")
                            }
                        } else {
                            webRefused = true
                        }
                    }
                } catch {
                    errors.append("\(probe.id): \(error)")
                }
            }

            let groups = CandidateGrouper.group(findings)
            let scored = CandidateScorer.score(groups: groups, input: probeInput, weights: weights)

            try store.replaceCandidates(
                personId: personId,
                candidates: scored.map(\.candidate),
                evidence: scored.flatMap(\.evidence),
                pages: scored.flatMap(\.pages)
            )
            // Searched without the web because the key was refused is not done: failed, so
            // the next run (after the key is fixed) researches them again rather than skipping
            // a person whose candidates came from everything except the search.
            try store.setJob(
                kind: .scan, personId: personId, state: webRefused ? .failed : .done,
                error: errors.isEmpty ? nil : errors.joined(separator: "; ")
            )
        } catch {
            try? store.setJob(kind: .scan, personId: personId, state: .failed, error: "\(error)")
        }

        return displayName
    }

    // MARK: - The per-person budget

    /// Thrown when a person's wall-clock budget runs out: the probe in flight is cancelled, no
    /// further one is started, and what has been collected is scored.
    private struct BudgetExceeded: Error {}

    /// Runs `work` under the person's remaining budget, cancelling it and throwing
    /// `BudgetExceeded` if the deadline arrives first. With no deadline the work simply runs.
    private func withinBudget<T: Sendable>(
        _ deadline: ContinuousClock.Instant?,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard let deadline else { return try await work() }
        let remaining = clock.now.duration(to: deadline)
        guard remaining > .zero else { throw BudgetExceeded() }

        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: remaining)
                throw BudgetExceeded()
            }
            defer { group.cancelAll() }
            // The first of the two to finish decides: the work's own result, or the clock.
            return try await group.next()!
        }
    }
}
