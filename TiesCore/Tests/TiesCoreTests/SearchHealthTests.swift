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
