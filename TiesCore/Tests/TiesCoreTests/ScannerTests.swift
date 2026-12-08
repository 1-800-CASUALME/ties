import Testing
import Foundation
@testable import TiesCore

struct StaticProbe: Probe {
    let id: String; let findings: [ProbeFinding]; let failFor: String?
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        if input.person.givenName == failFor { throw HTTPError.status(500, "x") }
        return findings.map { var f = $0; f.displayName = input.fullName; return f }
    }
}

@Test func scannerWritesCandidatesAndJobs() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed"), b = Person(givenName: "Bob", familyName: "Ray")
    try store.upsertPeople([a, b], channels: [])
    let probe = StaticProbe(id: "s", findings: [ProbeFinding(url: "https://site/x", displayName: nil, headline: "CEO", company: nil, location: nil, avatarURL: nil, username: nil,
        pageTitle: nil, snippet: nil, bodyText: nil, pageKind: .serp, evidence: [EvidenceItem(kind: .emailHash, weight: 8, detail: "", sourceURL: nil)], linkedURLs: [])], failFor: "Bob")
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 2)
    var last: ScanProgress?
    for await p in await scanner.run(personIds: [a.id, b.id]) { last = p }
    #expect(last?.finished == true); #expect(last?.completed == 2)
    #expect(try store.candidates(personId: a.id).first?.status == .auto)
    #expect(try store.candidates(personId: b.id).isEmpty)          // probe failed but scan continues; person just has no candidates
    let counts = try store.counts(kind: .scan)
    #expect(counts[.done] == 2)                                       // a failed probe is not a failed job
}

@Test func scannerCancelStopsEarly() async throws {
    let store = try Store.inMemory()
    let people = (0..<20).map { Person(givenName: "P\($0)", familyName: "X") }
    try store.upsertPeople(people, channels: [])
    struct Slow: Probe { let id = "slow"; func run(_ i: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] { try await Task.sleep(for: .milliseconds(30)); return [] } }
    let scanner = Scanner(store: store, probes: [Slow()], client: FakeHTTP(), concurrency: 1)
    var seen = 0
    for await p in await scanner.run(personIds: people.map(\.id)) { seen = p.completed; if seen == 2 { await scanner.cancel() } }
    #expect(seen < 20)
}

// MARK: - Fix round 1: re-entrancy, enqueue-failure event, cancellable backoff

/// Thread-safe call counter for probes that need to behave differently on their first vs.
/// later invocations.
actor CallCounter {
    private(set) var count = 0
    @discardableResult
    func increment() -> Int {
        count += 1
        return count
    }
}

/// Throws `SearchBackendError.challenge` on its first invocation, then succeeds.
struct ChallengeOnceProbe: Probe {
    let id = "challenge-once"
    let counter: CallCounter
    let finding: ProbeFinding
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        if await counter.increment() == 1 { throw SearchBackendError.challenge }
        var f = finding
        f.displayName = input.fullName
        return [f]
    }
}

/// Throws `HTTPError.rateLimited` on its first invocation, then succeeds.
struct RateLimitedOnceProbe: Probe {
    let id = "rate-limited-once"
    let counter: CallCounter
    let finding: ProbeFinding
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        if await counter.increment() == 1 { throw HTTPError.rateLimited(retryAfter: 0.01) }
        var f = finding
        f.displayName = input.fullName
        return [f]
    }
}

/// Always throws `SearchBackendError.challenge`, counting every invocation.
struct AlwaysChallengeProbe: Probe {
    let id = "always-challenge"
    let counter: CallCounter
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        await counter.increment()
        throw SearchBackendError.challenge
    }
}

@Test func secondRunWhileActiveIsRejected() async throws {
    let store = try Store.inMemory()
    let people = (0..<3).map { Person(givenName: "P\($0)", familyName: "X") }
    try store.upsertPeople(people, channels: [])
    struct Slow: Probe { let id = "slow"; func run(_ i: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] { try await Task.sleep(for: .milliseconds(200)); return [] } }
    let scanner = Scanner(store: store, probes: [Slow()], client: FakeHTTP(), concurrency: 1)

    // The first run's continuation is set synchronously before `run(personIds:)` returns, so by
    // the time this call comes back, the scanner is definitely "active" — no sleep/race needed.
    let firstStream = await scanner.run(personIds: people.map(\.id))
    let firstTask = Task { for await _ in firstStream {} }

    let secondStream = await scanner.run(personIds: people.map(\.id))
    var secondEvents: [ScanProgress] = []
    for await p in secondStream { secondEvents.append(p) }

    #expect(secondEvents.count == 1)
    #expect(secondEvents.first?.finished == true)
    #expect(secondEvents.first?.waitingFor == "Another scan is running")

    await scanner.cancel()
    await firstTask.value
}

@Test func scannerRetriesOnceAfterChallengeThenSucceeds() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    let counter = CallCounter()
    let finding = ProbeFinding(url: "https://site/challenge", displayName: nil, headline: nil, company: nil, location: nil, avatarURL: nil, username: nil,
        pageTitle: nil, snippet: nil, bodyText: nil, pageKind: .serp, evidence: [EvidenceItem(kind: .emailHash, weight: 8, detail: "", sourceURL: nil)], linkedURLs: [])
    let probe = ChallengeOnceProbe(counter: counter, finding: finding)
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 1, challengeBackoff: .milliseconds(5))

    var sawWaitingForDuckDuckGo = false
    for await p in await scanner.run(personIds: [a.id]) {
        if p.waitingFor == "DuckDuckGo" { sawWaitingForDuckDuckGo = true }
    }

    #expect(sawWaitingForDuckDuckGo)
    #expect(try store.candidates(personId: a.id).first?.status == .auto)
    let counts = try store.counts(kind: .scan)
    #expect(counts[.done] == 1)
    #expect(await counter.count == 2)
}

@Test func scannerRetriesOnceAfterRateLimitThenSucceeds() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    let counter = CallCounter()
    let finding = ProbeFinding(url: "https://site/rate-limited", displayName: nil, headline: nil, company: nil, location: nil, avatarURL: nil, username: nil,
        pageTitle: nil, snippet: nil, bodyText: nil, pageKind: .serp, evidence: [EvidenceItem(kind: .emailHash, weight: 8, detail: "", sourceURL: nil)], linkedURLs: [])
    let probe = RateLimitedOnceProbe(counter: counter, finding: finding)
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 1)

    var last: ScanProgress?
    for await p in await scanner.run(personIds: [a.id]) { last = p }

    #expect(last?.finished == true)
    #expect(try store.candidates(personId: a.id).first?.status == .auto)
    #expect(await counter.count == 2)
}

@Test func scannerRetriesChallengeExactlyOnceThenGivesUp() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    let counter = CallCounter()
    let probe = AlwaysChallengeProbe(counter: counter)
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 1, challengeBackoff: .milliseconds(5))

    var last: ScanProgress?
    for await p in await scanner.run(personIds: [a.id]) { last = p }

    #expect(last?.finished == true)
    #expect(try store.candidates(personId: a.id).isEmpty)
    let counts = try store.counts(kind: .scan)
    #expect(counts[.done] == 1)
    #expect(await counter.count == 2)  // one initial call, one retry — never more
}

@Test func scannerCancelDuringBackoffFinishesQuickly() async throws {
    let store = try Store.inMemory()
    let people = (0..<3).map { Person(givenName: "P\($0)", familyName: "X") }
    try store.upsertPeople(people, channels: [])
    let counter = CallCounter()
    let probe = AlwaysChallengeProbe(counter: counter)
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 1, challengeBackoff: .seconds(30))

    let start = ContinuousClock.now
    var finished = false
    for await p in await scanner.run(personIds: people.map(\.id)) {
        if p.waitingFor == "DuckDuckGo" {
            await scanner.cancel()
        }
        if p.finished { finished = true }
    }
    let elapsed = ContinuousClock.now - start

    #expect(finished)
    // Half the 30 s backoff: cancelling cut the wait short, with room for a busy machine.
    #expect(elapsed < .seconds(15))
}

@Test func scannerSkipsAProbeAfterTwoChallengesAndSaysSo() async throws {
    let store = try Store.inMemory()
    let people = (0..<3).map { Person(givenName: "P\($0)", familyName: "X") }
    try store.upsertPeople(people, channels: [])
    let counter = CallCounter()
    let probe = AlwaysChallengeProbe(counter: counter)
    let scanner = Scanner(store: store, probes: [probe], client: FakeHTTP(), concurrency: 1, challengeBackoff: .milliseconds(5))

    var notices: [String] = []
    for await p in await scanner.run(personIds: people.map(\.id)) {
        if let notice = p.notice { notices.append(notice) }
    }

    // Person 1: initial call (challenge 1), retry (challenge 2) → probe skipped from then on.
    #expect(await counter.count == 2)
    #expect(notices.contains(Scanner.searchSkippedNotice))
    let counts = try store.counts(kind: .scan)
    #expect(counts[.done] == 3)
}

// MARK: - Task 7: self-links settle the identity

/// Records how many times it ran, and returns nothing.
struct CountingProbe: Probe {
    let id: String
    let counter: CallCounter
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        await counter.increment()
        return []
    }
}

@Test func scannerSkipsSearchWhenSelfLinkKnown() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    try store.upsertSignals(LocalSignals(personId: a.id, links: ["https://sara.dev"]))
    let http = FakeHTTP()
    http.routes = [("sara.dev", 200, try fixture("page", "html"))]
    let searches = CallCounter()
    let scanner = Scanner(store: store, probes: [CountingProbe(id: "search", counter: searches), PageFetchProbe()],
                          client: http, mode: .quick, concurrency: 1)

    var last: ScanProgress?
    for await p in await scanner.run(personIds: [a.id]) { last = p }

    #expect(last?.finished == true)
    #expect(await searches.count == 0)                                   // the web was never asked
    #expect(http.requested.contains { $0.contains("sara.dev") })         // the link was fetched
    let candidates = try store.candidates(personId: a.id)
    #expect(candidates.count == 1)
    #expect(candidates.first?.status == .auto)
    let evidence = try store.evidence(candidateId: candidates[0].id)
    #expect(evidence.contains { $0.kind == .selfLink })
}

@Test func scannerStillSearchesInThoroughMode() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    try store.upsertSignals(LocalSignals(personId: a.id, links: ["https://sara.dev"]))
    let http = FakeHTTP()
    http.routes = [("sara.dev", 200, try fixture("page", "html"))]
    let searches = CallCounter()
    let scanner = Scanner(store: store, probes: [CountingProbe(id: "search", counter: searches), PageFetchProbe()],
                          client: http, mode: .thorough, concurrency: 1)

    for await _ in await scanner.run(personIds: [a.id]) {}

    #expect(await searches.count == 1)
    #expect(http.requested.contains { $0.contains("sara.dev") })         // still fetched directly
}

@Test func scannerSearchesWhenTheOnlySelfLinkIsAShortener() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a], channels: [])
    try store.upsertSignals(LocalSignals(personId: a.id, links: ["https://bit.ly/3xYz"]))
    let searches = CallCounter()
    let scanner = Scanner(store: store, probes: [CountingProbe(id: "search", counter: searches)],
                          client: FakeHTTP(), mode: .quick, concurrency: 1)

    for await _ in await scanner.run(personIds: [a.id]) {}

    #expect(await searches.count == 1)
}

// MARK: - The per-person budget (spec §5)

/// A probe that takes longer than the person's budget, and counts whether it ever finished.
struct SlowProbe: Probe {
    let id: String
    let delay: Duration
    let finished: CallCounter
    func run(_ input: ProbeInput, client: any HTTPClient) async throws -> [ProbeFinding] {
        try await Task.sleep(for: delay)
        await finished.increment()
        return []
    }
}

private func emailHashFinding(_ url: String) -> ProbeFinding {
    ProbeFinding(url: url, displayName: nil, headline: nil, company: nil, location: nil, avatarURL: nil,
                 username: nil, pageTitle: nil, snippet: nil, bodyText: nil, pageKind: .serp,
                 evidence: [EvidenceItem(kind: .emailHash, weight: 8, detail: "", sourceURL: nil)], linkedURLs: [])
}

@Test func aPersonsBudgetStopsTheProbesAndScoresWhatCameBack() async throws {
    let store = try Store.inMemory()
    let sara = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([sara], channels: [])

    let stuck = CallCounter()
    let never = CallCounter()
    let probes: [any Probe] = [
        StaticProbe(id: "fast", findings: [emailHashFinding("https://site/fast")], failFor: nil),
        SlowProbe(id: "stuck", delay: .seconds(30), finished: stuck),
        SlowProbe(id: "never", delay: .seconds(30), finished: never),
    ]
    let scanner = Scanner(
        store: store, probes: probes, client: FakeHTTP(), concurrency: 1,
        perPersonBudget: .seconds(1)
    )

    let clock = ContinuousClock()
    let start = clock.now
    for await _ in await scanner.run(personIds: [sara.id]) {}
    let elapsed = clock.now - start

    // The budget, not the probe that would have taken half a minute, decided when to stop.
    #expect(elapsed < .seconds(15))
    await #expect(stuck.count == 0)
    await #expect(never.count == 0)

    // What the probes that did finish found is scored and written, rather than thrown away.
    #expect(try store.candidates(personId: sara.id).first?.status == .auto)

    // The person is done, not failed, and the job says which probes never got their turn.
    let job = try #require(try store.jobs(kind: .scan).first { $0.personId == sara.id })
    #expect(job.state == .done)
    let error = try #require(job.error)
    #expect(error.contains("stuck: budget exceeded"))
    #expect(error.contains("never: budget exceeded"))
    #expect(!error.contains("fast:"))
}

/// Username sites are what thorough is for. A quick run asks for none, which is the signal
/// `AppModel.makeScanner` reads to leave `UsernameProbe` out of the probe set altogether — a
/// probe built for zero sites would still derive usernames and still cost a person time.
@Test func quickChecksNoUsernameSitesAndThoroughChecksForty() {
    #expect(ScanMode.quick.usernameSites == 0)
    #expect(ScanMode.thorough.usernameSites == 40)
    // The multiplier is untouched: it is what quick would cost if it ever checked a site again.
    #expect(ScanMode.quick.usernameCandidates == 2)
    #expect(ScanMode.thorough.usernameCandidates == 4)
}

@Test func quickCapsAPersonAtTwentyFiveSecondsAndThoroughDoesNot() async throws {
    #expect(ScanMode.quick.perPersonBudget == .seconds(25))
    #expect(ScanMode.thorough.perPersonBudget == nil)

    // With no cap, a probe slower than any quick budget still runs to completion.
    let store = try Store.inMemory()
    let sara = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([sara], channels: [])
    let done = CallCounter()
    let scanner = Scanner(
        store: store,
        probes: [SlowProbe(id: "slow", delay: .milliseconds(50), finished: done)],
        client: FakeHTTP(), mode: .thorough, concurrency: 1
    )
    for await _ in await scanner.run(personIds: [sara.id]) {}

    await #expect(done.count == 1)
    #expect(try store.jobs(kind: .scan).first { $0.personId == sara.id }?.error == nil)
}
