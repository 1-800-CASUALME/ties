import Testing
import Foundation
@testable import TiesCore

/// Throws whatever it was told to on every query, and counts the queries.
final class FailingBackend: SearchBackend, @unchecked Sendable {
    let id: String; let error: any Error
    private(set) var calls = 0
    init(id: String, error: any Error) { self.id = id; self.error = error }
    func search(_ query: String) async throws -> [SearchHit] { calls += 1; throw error }
}

/// Answers nothing, under whatever id it is given — the free fallback engine's stand-in, so a
/// notice can be checked for the engine name the user will actually read. (`FakeBackend`'s id is
/// fixed at "fake", which no banner should ever say.)
struct NamedBackend: SearchBackend {
    let id: String
    func search(_ query: String) async throws -> [SearchHit] { [] }
}

@Test func mapsCreditStatusesToOutOfCredit() {
    #expect(mapSearchHTTPError(HTTPError.status(402, "")) as? SearchBackendError == .outOfCredit)
    #expect(mapSearchHTTPError(HTTPError.status(432, "usage limit exceeded")) as? SearchBackendError == .outOfCredit)
    #expect(mapSearchHTTPError(HTTPError.status(400, "insufficient credits")) as? SearchBackendError == .outOfCredit)
    #expect(mapSearchHTTPError(HTTPError.status(401, "")) as? SearchBackendError == .unauthorized)
    #expect(mapSearchHTTPError(HTTPError.status(500, "")) as? SearchBackendError == .transport("HTTP 500: "))
}

@Test func searchProbeRethrowsKeyFailuresButNotTimeouts() async throws {
    let refused = SearchProbe(backend: FailingBackend(id: "tavily", error: SearchBackendError.unauthorized))
    await #expect(throws: SearchBackendError.unauthorized) {
        try await refused.run(input(name: ("Sara", "Ahmed"), company: "Acme"), client: FakeHTTP())
    }
    let slow = SearchProbe(backend: FailingBackend(id: "tavily", error: SearchBackendError.timeout))
    #expect(try await slow.run(input(name: ("Sara", "Ahmed"), company: "Acme"), client: FakeHTTP()).isEmpty)
}

@Test func healthCheckReportsEachVerdict() async {
    let ok = FakeBackend(hits: [SearchHealthCheck.query: [SearchHit(url: "https://a", title: "Ada", snippet: "")]])
    guard case .working(let n, _) = await SearchHealthCheck.run(ok) else { Issue.record("expected working"); return }
    #expect(n == 1)
    #expect(await SearchHealthCheck.run(FailingBackend(id: "x", error: SearchBackendError.unauthorized)) == .refused)
    #expect(await SearchHealthCheck.run(FailingBackend(id: "x", error: SearchBackendError.outOfCredit)) == .outOfCredit)
    #expect(await SearchHealthCheck.run(FailingBackend(id: "x", error: SearchBackendError.transport("dns"))) == .unreachable("dns"))
}

@Test func fanOutFusesByCanonicalURLAndKeepsPrimaryText() async throws {
    let primary = FakeBackend(hits: ["q": [SearchHit(url: "https://a.com/", title: "A from primary", snippet: "p"), SearchHit(url: "https://b.com", title: "B", snippet: "")]])
    let secondary = FakeBackend(hits: ["q": [SearchHit(url: "https://c.com", title: "C", snippet: ""), SearchHit(url: "http://a.com", title: "A from secondary", snippet: "s")]])
    let hits = try await FanOutSearchBackend(primary: primary, secondary: secondary).search("q")
    // a.com appears in both lists, so it outranks either list's own first result, and is one hit.
    #expect(hits.first?.title == "A from primary")
    #expect(hits.count == 3)
}

@Test func fanOutSurvivesASecondaryFailureAndRethrowsAPrimaryKeyProblem() async throws {
    let primary = FakeBackend(hits: ["q": [SearchHit(url: "https://a.com", title: "A", snippet: "")]])
    let hits = try await FanOutSearchBackend(primary: primary, secondary: FailingBackend(id: "x", error: SearchBackendError.timeout)).search("q")
    #expect(hits.count == 1)
    let refused = FanOutSearchBackend(primary: FailingBackend(id: "tavily", error: SearchBackendError.unauthorized), secondary: primary)
    await #expect(throws: SearchBackendError.unauthorized) { _ = try await refused.search("q") }
}

@Test func scannerFallsBackAfterThreeRefusalsAndSaysSo() async throws {
    let store = try Store.inMemory()
    let people = (0..<5).map { Person(givenName: "P\($0)", familyName: "Test", organization: "Acme") }
    try store.upsertPeople(people, channels: [])
    let refused = FailingBackend(id: "tavily", error: SearchBackendError.unauthorized)
    let fallback = NamedBackend(id: "duckduckgo")
    let scanner = Scanner(store: store, probes: [SearchProbe(backend: refused, mode: .quick)], client: FakeHTTP(), mode: .quick, concurrency: 1, searchFallback: fallback)
    var notices: [String] = []
    for await p in await scanner.run(personIds: people.map(\.id)) { if let n = p.notice { notices.append(n) } }
    #expect(refused.calls == Scanner.maxKeyFailures)
    #expect(notices.contains(Scanner.keyRefusedNotice(engine: "Tavily", fallback: "DuckDuckGo")))
    #expect(try store.counts(kind: .scan)[.done] == 5)
}

/// The banner has to name the engine whose key is bad even when the query went to two engines
/// at once: that name is the only part of it the user can act on.
@Test func aRefusedKeyNamesTheChosenEngineEvenWhenASecondOpinionWasAsked() async throws {
    let store = try Store.inMemory()
    let people = (0..<5).map { Person(givenName: "P\($0)", familyName: "Test", organization: "Acme") }
    try store.upsertPeople(people, channels: [])
    let refused = FailingBackend(id: "tavily", error: SearchBackendError.unauthorized)
    let free = NamedBackend(id: "duckduckgo")
    // What a thorough run with the second opinion on actually builds: the chosen engine and the
    // free one asked together, with the free one also standing by as the fallback.
    let scanner = Scanner(
        store: store,
        probes: [SearchProbe(backend: FanOutSearchBackend(primary: refused, secondary: free), mode: .quick)],
        client: FakeHTTP(),
        mode: .quick,
        concurrency: 1,
        searchFallback: free
    )
    var notices: [String] = []
    for await p in await scanner.run(personIds: people.map(\.id)) { if let n = p.notice { notices.append(n) } }
    #expect(notices.contains(Scanner.keyRefusedNotice(engine: "Tavily", fallback: "DuckDuckGo")))
    #expect(!notices.contains { $0.contains("two engines") })
}

/// The case `forget` exists for, on the engine that has never been tested: the user hits Test,
/// then pastes a different key before the answer comes back. A verdict about the key that has
/// just been replaced must not land under the one now in the field — and "there was no row to
/// drop" is not a reason to let it.
@Test func forgettingAnUntestedEngineStillAbandonsTheTestInFlight() {
    var ledger = SearchHealthLedger()
    // The Test button reads the generation as it starts the query.
    let started = ledger.generation
    #expect(ledger.health(for: "tavily") == nil)

    // Every keystroke in the key field forgets the verdict. There isn't one yet.
    ledger.forget("tavily")

    // The first key's answer arrives now.
    #expect(ledger.store(.refused, for: "tavily", startedAt: started) == nil)
    #expect(ledger.health(for: "tavily") == nil)
}

/// The other half of the same rule: a test started after the key settled is the one whose answer
/// counts, so the guard can't just be "drop everything".
@Test func aVerdictFromAfterTheKeyChangedIsKept() {
    var ledger = SearchHealthLedger()
    ledger.restore(SearchHealthLedger.Record(health: .refused, checkedAt: .distantPast), for: "tavily")
    ledger.forget("tavily")
    #expect(ledger.health(for: "tavily") == nil)

    let started = ledger.generation
    #expect(ledger.store(.working(results: 3, seconds: 0.4), for: "tavily", startedAt: started) != nil)
    #expect(ledger.health(for: "tavily") == .working(results: 3, seconds: 0.4))

    // And "Delete Everything" abandons a test in flight the same way.
    let secondTest = ledger.generation
    ledger.clear()
    #expect(ledger.store(.working(results: 9, seconds: 0.1), for: "tavily", startedAt: secondTest) == nil)
    #expect(ledger.health(for: "tavily") == nil)
}

/// Answers nothing and remembers every query, so a test can ask who was actually searched.
final class RecordingBackend: SearchBackend, @unchecked Sendable {
    let id: String
    private let lock = NSLock()
    private var seen: [String] = []
    init(id: String) { self.id = id }
    var queries: [String] { lock.withLock { seen } }
    func search(_ query: String) async throws -> [SearchHit] {
        lock.withLock { seen.append(query) }
        return []
    }
}

/// Issue #4 as it was filed: the people searched before the third refusal used to be marked
/// done with nothing from the web, because the swap to the free engine only helped whoever
/// started after it. Every one of them is searched on the fallback now.
@Test func thePeopleBeforeTheThirdRefusalAreSearchedOnTheFallbackToo() async throws {
    let store = try Store.inMemory()
    let people = (0..<5).map { Person(givenName: "P\($0)", familyName: "Test", organization: "Acme") }
    try store.upsertPeople(people, channels: [])
    let refused = FailingBackend(id: "tavily", error: SearchBackendError.unauthorized)
    let fallback = RecordingBackend(id: "duckduckgo")
    let scanner = Scanner(store: store, probes: [SearchProbe(backend: refused, mode: .quick)], client: FakeHTTP(), mode: .quick, concurrency: 1, searchFallback: fallback)
    var last: ScanProgress?
    for await p in await scanner.run(personIds: people.map(\.id)) { last = p }

    for index in 0..<5 {
        #expect(fallback.queries.contains { $0.contains("P\(index)") }, "P\(index) was never searched")
    }
    #expect(last?.finished == true)
    #expect(last?.keyRefusal == KeyRefusal(engineId: "tavily", outOfCredit: false, fallbackId: "duckduckgo"))
    #expect(try store.counts(kind: .scan)[.done] == 5)
}

/// Re-researching one person meets a refused key once — never three times — and that run must
/// still end by saying which key, rather than reporting a refresh that quietly skipped the web.
@Test func aOnePersonRunWithARefusedKeyStillSaysWhichKey() async throws {
    let store = try Store.inMemory()
    let sara = Person(givenName: "Sara", familyName: "Ahmed", organization: "Acme")
    try store.upsertPeople([sara], channels: [])
    let refused = FailingBackend(id: "exa", error: SearchBackendError.outOfCredit)
    let scanner = Scanner(store: store, probes: [SearchProbe(backend: refused, mode: .quick)], client: FakeHTTP(), mode: .quick, concurrency: 1, searchFallback: NamedBackend(id: "duckduckgo"))
    var last: ScanProgress?
    for await p in await scanner.run(personIds: [sara.id]) { last = p }

    let refusal = try #require(last?.keyRefusal)
    #expect(refusal == KeyRefusal(engineId: "exa", outOfCredit: true, fallbackId: "duckduckgo"))
    #expect(refusal.notice == "Exa says your key has no credit left. Searching DuckDuckGo instead.")
    #expect(last?.notice == refusal.notice)
}

/// With no engine to fall back to, a person whose search was refused was researched on
/// everything except the web. That is not done: it is failed, so the run after the key is
/// fixed researches them again instead of skipping them as finished.
@Test func withNowhereToFallBackARefusedPersonIsFailedNotDone() async throws {
    let store = try Store.inMemory()
    let people = (0..<2).map { Person(givenName: "P\($0)", familyName: "Test", organization: "Acme") }
    try store.upsertPeople(people, channels: [])
    let refused = FailingBackend(id: "tavily", error: SearchBackendError.unauthorized)
    let scanner = Scanner(store: store, probes: [SearchProbe(backend: refused, mode: .quick)], client: FakeHTTP(), mode: .quick, concurrency: 1)
    var last: ScanProgress?
    for await p in await scanner.run(personIds: people.map(\.id)) { last = p }

    #expect(try store.counts(kind: .scan)[.failed] == 2)
    #expect(try store.counts(kind: .scan)[.done] == nil)
    #expect(last?.keyRefusal == KeyRefusal(engineId: "tavily", outOfCredit: false, fallbackId: nil))
    #expect(last?.notice == "Tavily refused your key. The rest of this run skips the web.")
}

/// A key that answers after a refusal or two was a hiccup — a rate limit wearing a 403 — and a
/// run that ends on answers has nothing to own up to.
@Test func aKeyThatAnswersAgainLeavesNoRefusalBehind() async throws {
    let store = try Store.inMemory()
    let people = (0..<3).map { Person(givenName: "P\($0)", familyName: "Test", organization: "Acme") }
    try store.upsertPeople(people, channels: [])
    let flaky = FlakyBackend(id: "tavily", failures: 1)
    let scanner = Scanner(store: store, probes: [SearchProbe(backend: flaky, mode: .quick)], client: FakeHTTP(), mode: .quick, concurrency: 1, searchFallback: NamedBackend(id: "duckduckgo"))
    var last: ScanProgress?
    for await p in await scanner.run(personIds: people.map(\.id)) { last = p }
    #expect(last?.keyRefusal == nil)
    #expect(last?.notice == nil)
}

/// Refuses its first `failures` queries, then answers with nothing.
final class FlakyBackend: SearchBackend, @unchecked Sendable {
    let id: String
    private let lock = NSLock()
    private var remaining: Int
    init(id: String, failures: Int) { self.id = id; self.remaining = failures }
    func search(_ query: String) async throws -> [SearchHit] {
        let refuse = lock.withLock { () -> Bool in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if refuse { throw SearchBackendError.unauthorized }
        return []
    }
}
