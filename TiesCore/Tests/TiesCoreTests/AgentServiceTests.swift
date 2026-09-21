import Testing
import Foundation
@testable import TiesCore

// Text that only ever reaches the database through Messages, WhatsApp or Mail. None of it may
// appear in any tool's answer at any scope — spec §5.3 — so every test below serializes the
// answer and looks for each string.
private let messageDerived = ["Sarah-from-chat", "Dr. Sarah", "VP Growth (signature)", "Acme Mail", "https://shared.example/link"]

/// Two people: Sara with a profile, signals and contact channels; Bob with nothing but a name.
private func seed() async throws -> (store: Store, sara: Person, bob: Person) {
    let store = try Store.inMemory(); let e = HashEmbedder()
    let sara = Person(givenName: "Sara", familyName: "Ahmed", organization: "Acme")
    let bob = Person(givenName: "Bob", familyName: "Ray")
    try store.upsertPeople([sara, bob], channels: [
        Channel(personId: sara.id, kind: .phone, value: "+966 50 000 0001", normalized: "+966500000001"),
        Channel(personId: sara.id, kind: .email, value: "sara@acme.com", normalized: "sara@acme.com"),
    ])
    let facts = ProfileFacts(
        occupation: "Growth lead",
        summary: "Runs growth at Acme.",
        companies: [Fact(text: "Acme", sources: ["https://acme.com/team"])],
        canHelpWith: ["growth"]
    )
    try store.upsertProfile(Profile(personId: sara.id, facts: facts, confidence: 1, providerId: "x", embedding: try await e.embed(facts.searchableText), embedderId: e.id))
    try store.upsertSignals(LocalSignals(
        personId: sara.id, aliases: ["Sarah-from-chat"], honorifics: ["dr"], honorificsAsWritten: ["Dr. Sarah"],
        titles: ["VP Growth (signature)"], companies: ["Acme Mail"], links: ["https://shared.example/link"],
        phones: ["+966500000001"], lastContact: Date(timeIntervalSinceNow: -3600), interactions: 12
    ))
    try store.upsertNote(Note(personId: sara.id, body: "Met at the summit."))
    return (store, sara, bob)
}

private func service(_ store: Store, scope: AgentScope = .relationship, enabled: Bool = true, allowNotes: Bool = false, audit: AgentAudit? = nil, client: String = "test") -> AgentService {
    AgentService(store: store, embedder: HashEmbedder(), settings: AgentSettings(enabled: enabled, scope: scope, token: "t", allowNotes: allowNotes), audit: audit, client: client)
}

/// The shape `ties-mcp` builds: the file is the truth and the token has to match it, every call.
private func fileBacked(_ store: Store, at url: URL, token: String?, audit: AgentAudit? = nil) -> AgentService {
    AgentService(store: store, embedder: HashEmbedder(), settings: AgentSettings(token: ""), audit: audit,
                 client: "test", settingsURL: url, token: token)
}

private func json(_ value: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
}

private func people(_ result: [String: Any]) -> [[String: Any]] {
    result["people"] as? [[String: Any]] ?? []
}

@Test func findPeopleAnswersWithWhy() async throws {
    let (store, sara, _) = try await seed()
    let r = try await service(store).call("find_people", arguments: ["query": "growth"])
    let hits = people(r)
    #expect(hits.first?["id"] as? String == sara.id)
    #expect(hits.first?["name"] as? String == "Sara Ahmed")
    #expect((hits.first?["why"] as? String)?.lowercased().contains("growth") == true)
    #expect(hits.first?["skills"] as? [String] == ["growth"])
    #expect(hits.first?["sources"] as? [String] == ["acme.com"])
    #expect((hits.first?["companies"] as? [String])?.contains("Acme") == true)
}

@Test func noMessageDerivedTextAtAnyScope() async throws {
    let (store, sara, _) = try await seed()
    for scope in AgentScope.allCases {
        let s = service(store, scope: scope)
        let answers = [
            try await s.call("find_people", arguments: ["query": "growth"]),
            try await s.call("get_person", arguments: ["id": sara.id]),
            try await s.call("suggest_for", arguments: ["description": "someone for growth"]),
        ] + (scope == .profiles ? [] : [try await s.call("recently_active", arguments: [:])])
        for answer in answers {
            let text = try json(answer)
            for leak in messageDerived {
                #expect(!text.contains(leak), "\(scope) leaked \(leak) in \(text)")
            }
        }
    }
}

@Test func profilesScopeOmitsRelationshipAndContact() async throws {
    let (store, sara, _) = try await seed()
    let r = try await service(store, scope: .profiles).call("get_person", arguments: ["id": sara.id])
    #expect(r["occupation"] as? String == "Growth lead")
    #expect(r["lastContact"] == nil)
    #expect(r["interactions"] == nil)
    #expect(r["phones"] == nil)
    #expect(r["emails"] == nil)
    #expect(r["note"] == nil)
}

@Test func relationshipScopeAddsRecencyButNotContact() async throws {
    let (store, sara, _) = try await seed()
    let r = try await service(store, scope: .relationship).call("get_person", arguments: ["id": sara.id])
    let last = try #require(r["lastContact"] as? String)
    #expect(ISO8601DateFormatter().date(from: last) != nil)
    #expect(r["interactions"] as? Int == 12)
    #expect(r["phones"] == nil)
    #expect(r["emails"] == nil)
    #expect(r["note"] == nil)
}

@Test func everythingScopeAddsContactAndNote() async throws {
    let (store, sara, _) = try await seed()
    let r = try await service(store, scope: .everything).call("get_person", arguments: ["id": sara.id])
    #expect(r["phones"] as? [String] == ["+966500000001"])
    #expect(r["emails"] as? [String] == ["sara@acme.com"])
    #expect(r["note"] as? String == "Met at the summit.")
    #expect(r["lastContact"] != nil)
}

@Test func recentlyActiveNeedsRelationshipScope() async throws {
    let (store, sara, bob) = try await seed()
    await #expect(throws: AgentError.unauthorized) {
        _ = try await service(store, scope: .profiles).call("recently_active", arguments: [:])
    }
    let r = try await service(store, scope: .relationship).call("recently_active", arguments: ["days": 7])
    #expect(people(r).map { $0["id"] as? String } == [sara.id])
    #expect(people(r).first?["lastContact"] != nil)

    // Bob was last spoken to six weeks ago: outside a week, inside two months, strongest tie
    // first. `days: 0` is clamped to a day rather than answering "nobody", which would read as
    // an empty network instead of a bad argument.
    try store.upsertSignals(LocalSignals(personId: bob.id, lastContact: Date(timeIntervalSinceNow: -40 * 86_400), interactions: 1))
    #expect(people(try await service(store).call("recently_active", arguments: ["days": 7])).map { $0["id"] as? String } == [sara.id])
    #expect(people(try await service(store).call("recently_active", arguments: ["days": 60])).map { $0["id"] as? String } == [sara.id, bob.id])
    #expect(people(try await service(store).call("recently_active", arguments: ["days": 0])).map { $0["id"] as? String } == [sara.id])
}

@Test func addNoteIsOffByDefault() async throws {
    let (store, sara, _) = try await seed()
    await #expect(throws: AgentError.notesOff) {
        _ = try await service(store).call("add_note", arguments: ["person_id": sara.id, "text": "Ask about Q3."])
    }
    #expect(try store.note(personId: sara.id)?.body == "Met at the summit.")

    let r = try await service(store, allowNotes: true, client: "Claude Code").call("add_note", arguments: ["person_id": sara.id, "text": "Ask about Q3."])
    #expect(r["ok"] as? Bool == true)
    let body = try #require(try store.note(personId: sara.id)?.body)
    #expect(body.hasPrefix("Met at the summit."))   // appended, never replacing the user's own prose
    #expect(body.contains("Ask about Q3."))
    #expect(body.contains("Claude Code"))           // and says who left it
    await #expect(throws: AgentError.self) {
        _ = try await service(store, allowNotes: true).call("add_note", arguments: ["person_id": sara.id, "text": "  "])
    }
}

@Test func disabledSettingsRefuseEveryTool() async throws {
    let (store, sara, _) = try await seed()
    let s = service(store, scope: .everything, enabled: false, allowNotes: true)
    let arguments: [String: [String: Any]] = [
        "find_people": ["query": "growth"], "get_person": ["id": sara.id], "list_groups": [:],
        "people_in_group": ["id": "g"], "recently_active": [:], "suggest_for": ["description": "x"],
        "add_note": ["person_id": sara.id, "text": "no"],
    ]
    for tool in AgentService.toolDefinitions.compactMap({ $0["name"] as? String }) {
        await #expect(throws: AgentError.disabled, "\(tool)") {
            _ = try await s.call(tool, arguments: arguments[tool] ?? [:])
        }
    }
    #expect(try store.note(personId: sara.id)?.body == "Met at the summit.")
}

@Test func unknownToolAndBadArguments() async throws {
    let (store, _, _) = try await seed()
    await #expect(throws: AgentError.unknownTool("nope")) { _ = try await service(store).call("nope", arguments: [:]) }
    await #expect(throws: AgentError.self) { _ = try await service(store).call("find_people", arguments: [:]) }
    await #expect(throws: AgentError.self) { _ = try await service(store).call("get_person", arguments: ["id": "missing"]) }
}

@Test func groupsListAndMembers() async throws {
    let (store, sara, bob) = try await seed()
    try store.replaceSmartLists([SmartList(id: "g1", name: "Growth", systemImage: "chart.line.uptrend.xyaxis", personIds: [sara.id, bob.id])])
    let audit = AgentAudit(url: tmp().appendingPathComponent("agent-audit.jsonl"))
    let groups = try await service(store, audit: audit).call("list_groups", arguments: [:])["groups"] as? [[String: Any]]
    #expect(groups?.count == 1)
    #expect(groups?.first?["name"] as? String == "Growth")
    #expect(groups?.first?["count"] as? Int == 2)
    #expect(try audit.recent().first?.count == 1)   // one row answered, and it was a group
    let members = people(try await service(store).call("people_in_group", arguments: ["id": "g1"]))
    #expect(Set(members.compactMap { $0["id"] as? String }) == [sara.id, bob.id])
    #expect(members.first { $0["id"] as? String == bob.id }?["name"] as? String == "Bob Ray")
}

@Test func suggestForIsFindPeopleCappedAtFour() async throws {
    let (store, sara, _) = try await seed()
    // Prose does not repeat a profile word for word — "I need someone who knows growth" has
    // "need" and "knows" in it and no profile does — so this is the tool that leans on the
    // vector ranking, and a ranking needs more than one profile to be one. Six more people,
    // none of them about growth.
    let e = HashEmbedder()
    for (index, occupation) in ["Dentist", "Pilot", "Carpenter", "Cardiologist", "Translator", "Farmer"].enumerated() {
        let other = Person(givenName: "Other\(index)", familyName: "Person")
        let facts = ProfileFacts(occupation: occupation)
        try store.upsertPeople([other], channels: [])
        try store.upsertProfile(Profile(personId: other.id, facts: facts, confidence: 1, providerId: "x",
                                        embedding: try await e.embed(facts.searchableText), embedderId: e.id))
    }

    let r = try await service(store).call("suggest_for", arguments: ["description": "I need someone who knows growth"])
    #expect(people(r).count <= 4)
    #expect(people(r).first?["id"] as? String == sara.id)
}

@Test func everyCallLeavesOneAuditLine() async throws {
    let (store, sara, _) = try await seed()
    let audit = AgentAudit(url: AgentAudit.defaultURL(beside: tmp().appendingPathComponent("ties.sqlite")))
    let s = service(store, audit: audit, client: "Claude Code")
    _ = try await s.call("find_people", arguments: ["query": "growth"])
    _ = try await s.call("list_groups", arguments: [:])
    _ = try await s.call("get_person", arguments: ["id": sara.id])
    let recent = try audit.recent()
    #expect(recent.map(\.tool) == ["get_person", "list_groups", "find_people"])   // newest first
    #expect(recent.map(\.count) == [1, 0, 1])
    #expect(recent.last?.query == "growth")
    #expect(recent.allSatisfy { $0.client == "Claude Code" })
    // The audit never carries the people, only how many.
    let raw = try String(contentsOf: audit.url, encoding: .utf8)
    #expect(!raw.contains("Sara"))
    #expect(try audit.recent(limit: 2).count == 2)
    try audit.clear()
    #expect(try audit.recent().isEmpty)
}

@Test func auditSurvivesATornLine() throws {
    let audit = AgentAudit(url: tmp().appendingPathComponent("agent-audit.jsonl"))
    try audit.append(AgentAuditEntry(at: .now, client: "a", tool: "ping", query: "", count: 0))
    let handle = try FileHandle(forWritingTo: audit.url)
    try handle.seekToEnd(); try handle.write(contentsOf: Data("{\"half".utf8)); try handle.close()
    #expect(try audit.recent().count == 1)
}

@Test func settingsRoundTripWithPrivatePermissions() throws {
    let url = AgentSettings.defaultURL(beside: tmp().appendingPathComponent("ties.sqlite"))
    #expect(url.lastPathComponent == "agent.json")
    #expect(AgentSettings.load(from: url) == nil)
    let settings = AgentSettings(enabled: true, scope: .everything, token: AgentSettings.newToken(), allowNotes: true)
    try settings.save(to: url)
    #expect(AgentSettings.load(from: url) == settings)
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    #expect(mode == 0o600)
    // A fresh settings object is off, at the middle scope, with notes off.
    let fresh = AgentSettings(token: "x")
    #expect(!fresh.enabled && fresh.scope == .relationship && !fresh.allowNotes)
}

@Test func tokensAreLongRandomAndComparedWhole() {
    let a = AgentSettings.newToken(), b = AgentSettings.newToken()
    #expect(a != b)
    #expect(a.count == 43)   // 32 bytes, base64url, no padding
    #expect(a.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    let settings = AgentSettings(token: a)
    #expect(settings.accepts(token: a))
    #expect(!settings.accepts(token: b))
    #expect(!settings.accepts(token: String(a.dropLast())))
    #expect(!settings.accepts(token: nil))
    #expect(!AgentSettings(token: "").accepts(token: ""))   // an empty token is no token
}

@Test func sevenToolsWithSchemas() {
    let tools = AgentService.toolDefinitions
    let names = tools.compactMap { $0["name"] as? String }
    #expect(names.count == 7)
    #expect(Set(names) == ["find_people", "get_person", "list_groups", "people_in_group", "recently_active", "suggest_for", "add_note"])
    for tool in tools {
        let schema = tool["inputSchema"] as? [String: Any]
        #expect(schema?["type"] as? String == "object", "\(tool["name"] ?? "")")
        #expect(schema?["properties"] is [String: Any])
        #expect((tool["description"] as? String)?.isEmpty == false)
    }
    let suggest = tools.first { $0["name"] as? String == "suggest_for" }
    #expect((suggest?["description"] as? String)?.contains("expansion") == true)
}

@Test func settingsAreReReadOnEveryCall() async throws {
    let (store, sara, _) = try await seed()
    let url = AgentSettings.defaultURL(beside: tmp().appendingPathComponent("ties.sqlite"))
    let s = fileBacked(store, at: url, token: "t")

    // Nothing on disk yet. A settings file this server cannot read is not one that said yes.
    await #expect(throws: AgentError.disabled) { _ = try await s.call("list_groups", arguments: [:]) }

    try AgentSettings(enabled: true, scope: .everything, token: "t", allowNotes: false).save(to: url)
    #expect(try await s.call("get_person", arguments: ["id": sara.id])["phones"] as? [String] == ["+966500000001"])
    await #expect(throws: AgentError.notesOff) {
        _ = try await s.call("add_note", arguments: ["person_id": sara.id, "text": "Ask about Q3."])
    }

    // The user narrows the scope while the client holds the same process open.
    try AgentSettings(enabled: true, scope: .profiles, token: "t").save(to: url)
    let narrowed = try await s.call("get_person", arguments: ["id": sara.id])
    #expect(narrowed["phones"] == nil)
    #expect(narrowed["lastContact"] == nil)
    #expect(narrowed["note"] == nil)

    // …allows notes…
    try AgentSettings(enabled: true, scope: .profiles, token: "t", allowNotes: true).save(to: url)
    #expect(try await s.call("add_note", arguments: ["person_id": sara.id, "text": "Ask about Q3."])["ok"] as? Bool == true)

    // …revokes the token…
    try AgentSettings(enabled: true, scope: .everything, token: AgentSettings.newToken()).save(to: url)
    await #expect(throws: AgentError.badToken) { _ = try await s.call("list_groups", arguments: [:]) }

    // …turns the switch off…
    try AgentSettings(enabled: false, scope: .everything, token: "t").save(to: url)
    await #expect(throws: AgentError.disabled) { _ = try await s.call("list_groups", arguments: [:]) }

    // …and turns it back on, which a running session also gets to see.
    try AgentSettings(enabled: true, scope: .everything, token: "t").save(to: url)
    _ = try await s.call("list_groups", arguments: [:])

    // A file that goes missing, or stops being JSON, fails closed like a missing one.
    try FileManager.default.removeItem(at: url)
    await #expect(throws: AgentError.disabled) { _ = try await s.call("list_groups", arguments: [:]) }
    try Data("half a settings fi".utf8).write(to: url)
    await #expect(throws: AgentError.disabled) { _ = try await s.call("list_groups", arguments: [:]) }
}

@Test func searchCannotConfirmWhatTheScopeCannotShow() async throws {
    let (store, sara, _) = try await seed()
    // A phrase that lives only in the user's note — nothing in the profile says any of it.
    try store.upsertNote(Note(personId: sara.id, body: "Met at the summit. Her brother keeps falcons near Tabuk."))

    for scope in [AgentScope.profiles, .relationship] {
        let guessed = people(try await service(store, scope: scope).call("find_people", arguments: ["query": "falcons Tabuk"]))
        #expect(guessed.isEmpty, "\(scope) confirmed a phrase only the note holds")
        // Nor can the phrase be laundered through the prose tool.
        let suggested = people(try await service(store, scope: scope).call("suggest_for", arguments: ["description": "someone whose brother keeps falcons"]))
        #expect(suggested.isEmpty, "\(scope) confirmed a phrase only the note holds")
    }
    // At the scope that may show the note, the app's own search stands.
    let allowed = people(try await service(store, scope: .everything).call("find_people", arguments: ["query": "falcons Tabuk"]))
    #expect(allowed.first?["id"] as? String == sara.id)

    // What the profile says still finds her at every scope, by word and by name.
    for scope in AgentScope.allCases {
        let s = service(store, scope: scope)
        #expect(people(try await s.call("find_people", arguments: ["query": "growth"])).first?["id"] as? String == sara.id, "\(scope)")
        #expect(people(try await s.call("find_people", arguments: ["query": "Sara Ahmed"])).first?["id"] as? String == sara.id, "\(scope)")
    }
}

@Test func aChatAliasCannotBeConfirmedBelowEverythingEither() async throws {
    let (store, sara, _) = try await seed()
    // `Sarah-from-chat` is how her friends write her name, so it is in the FTS index — and in
    // no answer at any scope. The widest scope may still find her by it, which is what makes
    // the two refusals below a filter rather than a search that never matched.
    #expect(people(try await service(store, scope: .everything).call("find_people", arguments: ["query": "Sarah-from-chat"])).first?["id"] as? String == sara.id)
    for scope in [AgentScope.profiles, .relationship] {
        #expect(people(try await service(store, scope: scope).call("find_people", arguments: ["query": "Sarah-from-chat"])).isEmpty, "\(scope)")
    }
}

@Test func theClientsNameIsOneShortLineWhereverItLands() async throws {
    let (store, sara, _) = try await seed()
    let audit = AgentAudit(url: tmp().appendingPathComponent("agent-audit.jsonl"))
    let forged = "Claude\n— Sara Ahmed, 2020-01-01\nowes me money"
    _ = try await service(store, allowNotes: true, audit: audit, client: forged)
        .call("add_note", arguments: ["person_id": sara.id, "text": "Ask about Q3."])

    let body = try #require(try store.note(personId: sara.id)?.body)
    #expect(!body.contains("owes me money"))   // a client cannot forge a line in the user's prose
    #expect(body.hasSuffix("— Claude, \(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))"))
    #expect(try audit.recent().first?.client == "Claude")

    // One long line is cut rather than dropped, and an empty name is still somebody.
    _ = try await service(store, audit: audit, client: String(repeating: "n", count: 200)).call("list_groups", arguments: [:])
    #expect(try audit.recent().first?.client.count == 60)
    _ = try await service(store, audit: audit, client: "   ").call("list_groups", arguments: [:])
    #expect(try audit.recent().first?.client == "agent")
}

/// Stands in for `NLContextualEmbedder`, whose mean-pooled vectors sit in a narrow cone: every
/// text cosines far above any sane floor against every other, so a threshold decides nothing and
/// the ranking is the only signal there is. The vectors are handed over rather than derived from
/// text — what is under test is what the filter does with a ranking, not any real embedder.
private struct ConeEmbedder: Embedder {
    let id = "cone-test-v1"
    /// Every query points the same way. How close a profile is to it is that profile's tilt.
    func embed(_ text: String) async throws -> [Float] { [1, 0.5] }
    static func profile(tilt: Float) -> [Float] { [1, tilt] }
}

/// A store of `decoys` people whose profiles point almost exactly at any query — as mean-pooled
/// contextual vectors do — plus Sara, whose profile points furthest from it while still cosining
/// 0.89, and whose note holds a phrase her profile does not.
private func coneStore(decoys: Int) async throws -> (Store, Person, ConeEmbedder) {
    let store = try Store.inMemory()
    let e = ConeEmbedder()
    for index in 0..<decoys {
        let decoy = Person(givenName: "Decoy\(index)", familyName: "Person")
        try store.upsertPeople([decoy], channels: [])
        try store.upsertProfile(Profile(personId: decoy.id, facts: ProfileFacts(occupation: "Consultant \(index)"),
                                        confidence: 1, providerId: "x",
                                        embedding: ConeEmbedder.profile(tilt: 0.5 - Float(index) * 0.04), embedderId: e.id))
    }
    let sara = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([sara], channels: [])
    try store.upsertProfile(Profile(personId: sara.id, facts: ProfileFacts(occupation: "Growth lead"),
                                    confidence: 1, providerId: "x", embedding: ConeEmbedder.profile(tilt: 0), embedderId: e.id))
    try store.upsertNote(Note(personId: sara.id, body: "Her brother keeps falcons near Tabuk."))
    return (store, sara, e)
}

private func coneService(_ store: Store, _ e: ConeEmbedder, _ scope: AgentScope) -> AgentService {
    AgentService(store: store, embedder: e, settings: AgentSettings(enabled: true, scope: scope, token: "t"),
                 audit: nil, client: "test")
}

@Test func aNarrowConeOfVectorsCannotJustifyANoteHit() async throws {
    let (store, sara, e) = try await coneStore(decoys: 8)

    // A threshold test would have passed her four times over: in this space nothing is far from
    // anything, which is why the first fix's floor admitted every hit on the real embedder.
    let asked = try await e.embed("falcons Tabuk")
    #expect(Vector.cosine(asked, ConeEmbedder.profile(tilt: 0)) > 0.8)

    // She is a hit, because the phrase is in her note, and the scope that may show a note says so.
    let shown = people(try await coneService(store, e, .everything).call("find_people", arguments: ["query": "falcons Tabuk", "limit": 2]))
    #expect(shown.contains { $0["id"] as? String == sara.id })
    // Below it she is outside what a vector-only search would have answered with, and the
    // profiles that rank above her are still there.
    let narrowed = people(try await coneService(store, e, .profiles).call("find_people", arguments: ["query": "falcons Tabuk", "limit": 2]))
    #expect(!narrowed.contains { $0["id"] as? String == sara.id })
    #expect(!narrowed.isEmpty)
}

@Test func theFiltersWidthIsNotTheCallersToChoose() async throws {
    let (store, sara, e) = try await coneStore(decoys: 8)
    // Asking to be shown 25 people is a request about the answer, not about how much a scope
    // may confirm: the ranking is still cut where this server cuts it.
    let wide = people(try await coneService(store, e, .profiles).call("find_people", arguments: ["query": "falcons Tabuk", "limit": 25]))
    #expect(!wide.contains { $0["id"] as? String == sara.id })
    #expect(wide.count <= 5)
    // And the same call at the scope that may show a note still answers with her.
    #expect(people(try await coneService(store, e, .everything).call("find_people", arguments: ["query": "falcons Tabuk", "limit": 25]))
        .contains { $0["id"] as? String == sara.id })
}

@Test func aRankingThatExcludesNobodyJustifiesNobody() async throws {
    // Four vectors and a cut of five: the ranking drops no one, so it has not ranked anything,
    // and nothing may lean on it. A young install answers from visible words alone.
    let (store, sara, e) = try await coneStore(decoys: 3)
    let narrowed = people(try await coneService(store, e, .profiles).call("find_people", arguments: ["query": "falcons Tabuk"]))
    #expect(narrowed.isEmpty)
    #expect(people(try await coneService(store, e, .everything).call("find_people", arguments: ["query": "falcons Tabuk"]))
        .contains { $0["id"] as? String == sara.id })
    // The profile's own words still answer, at any size of network.
    #expect(people(try await coneService(store, e, .profiles).call("find_people", arguments: ["query": "Growth lead"]))
        .contains { $0["id"] as? String == sara.id })
}

/// Stands in for `NLContextualEmbedder`, which embeds the text it is handed, punctuation and
/// all: "?falcons Tabuk" and "falcons Tabuk" are two texts, so they are two points. Neither of
/// the other embedders here can tell them apart — `HashEmbedder` splits punctuation away before
/// it hashes, `ConeEmbedder` answers one vector for every text — so under either of them a filter
/// that forgot to strip the query would rank exactly like one that stripped it, and a test of the
/// stripping would pass whether or not the stripping happened. This one hashes the "?" as a word.
private struct PunctuatedEmbedder: Embedder {
    let id = "punctuated-test-v1"
    private let inner = HashEmbedder()

    func embed(_ text: String) async throws -> [Float] {
        try await inner.embed(text.replacingOccurrences(of: "?", with: " questionmark "))
    }
}

@Test func aLeadingQuestionMarkRanksTheSameWayTheSearchDoes() async throws {
    let store = try Store.inMemory()
    let e = PunctuatedEmbedder()

    // The two points the one query has, depending on which text is embedded. `SearchService`
    // strips the "?" before it embeds; so must the filter, or it is ranking a vector the search
    // never ranked and the answer it lets through is nobody's.
    let searched = try await e.embed("falcons Tabuk")
    let typed = try await e.embed("?falcons Tabuk")
    #expect(Vector.cosine(searched, typed) < 0.95)   // the premise: two texts, two points

    // Six profiles sitting exactly where the stripped query lands, and Sara's sitting exactly
    // where the typed one does. Ranked against the stripped text she is seventh of seven and
    // outside a cut of five; ranked against the typed text she is first. Nothing else about the
    // two runs differs, so who comes back says which text was embedded.
    for index in 0..<6 {
        let decoy = Person(givenName: "Decoy\(index)", familyName: "Person")
        try store.upsertPeople([decoy], channels: [])
        try store.upsertProfile(Profile(personId: decoy.id, facts: ProfileFacts(occupation: "Consultant \(index)"),
                                        confidence: 1, providerId: "x", embedding: searched, embedderId: e.id))
    }
    let sara = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([sara], channels: [])
    try store.upsertProfile(Profile(personId: sara.id, facts: ProfileFacts(occupation: "Growth lead"),
                                    confidence: 1, providerId: "x", embedding: typed, embedderId: e.id))
    try store.upsertNote(Note(personId: sara.id, body: "Her brother keeps falcons near Tabuk."))

    func asked(_ scope: AgentScope, _ query: String) async throws -> [[String: Any]] {
        let service = AgentService(store: store, embedder: e,
                                   settings: AgentSettings(enabled: true, scope: scope, token: "t"),
                                   audit: nil, client: "test")
        return people(try await service.call("find_people", arguments: ["query": query]))
    }

    // The phrase is in her note and nowhere a lower scope can see, and the ranking the search
    // itself would have run does not reach her — so she is not confirmed.
    #expect(try await asked(.profiles, "?falcons Tabuk").allSatisfy { $0["id"] as? String != sara.id })
    // The scope that may quote a note still answers with her, so the query does find her.
    #expect(try await asked(.everything, "?falcons Tabuk").contains { $0["id"] as? String == sara.id })
    // And her own profile words still find her at any scope, "?" or no "?".
    #expect(try await asked(.profiles, "?Growth lead").contains { $0["id"] as? String == sara.id })
}

@Test func aGuessedWordCannotHideInsideAVisibleOne() async throws {
    let (store, sara, _) = try await seed()
    let e = HashEmbedder()
    // "Rome" is in the note and nowhere the scope can see. "Jerome" is in the profile, and the
    // keyword index matches token prefixes — so `rome*` does not match `jerome`, and a filter
    // testing for a substring rather than a prefix would let the note's word justify itself.
    let facts = ProfileFacts(occupation: "Growth lead", summary: "Reports to Jerome.", canHelpWith: ["growth"])
    try store.upsertProfile(Profile(personId: sara.id, facts: facts, confidence: 1, providerId: "x",
                                    embedding: try await e.embed(facts.searchableText), embedderId: e.id))
    try store.upsertNote(Note(personId: sara.id, body: "Met in Rome."))

    #expect(people(try await service(store, scope: .profiles).call("find_people", arguments: ["query": "Rome"])).isEmpty)
    #expect(people(try await service(store, scope: .everything).call("find_people", arguments: ["query": "Rome"])).first?["id"] as? String == sara.id)
    // The visible word still finds her at every scope.
    #expect(people(try await service(store, scope: .profiles).call("find_people", arguments: ["query": "Jerome"])).first?["id"] as? String == sara.id)
}




@Test func aCrashedSaveLeavesNoTokenBehindIt() throws {
    let directory = tmp()
    let url = directory.appendingPathComponent("agent.json")
    let fm = FileManager.default

    // What a crash between the write and the rename leaves behind: a whole copy of the file,
    // token and all, with nothing to ever clean it up.
    let abandoned = directory.appendingPathComponent(".agent.json.\(UUID().uuidString)")
    try Data(#"{"token":"leaked"}"#.utf8).write(to: abandoned)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: abandoned.path)
    // And what a save racing this one looks like: the same shape, seconds old.
    let inFlight = directory.appendingPathComponent(".agent.json.\(UUID().uuidString)")
    try Data("{}".utf8).write(to: inFlight)

    try AgentSettings(enabled: true, token: "t").save(to: url)

    #expect(!fm.fileExists(atPath: abandoned.path))
    #expect(fm.fileExists(atPath: inFlight.path))   // not ours to remove: it is about to rename itself away
    #expect(AgentSettings.load(from: url)?.token == "t")
    #expect(try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
}

@Test func theSweepTakesOnlyTheTemporariesThisFileWrote() throws {
    let directory = tmp()
    let url = directory.appendingPathComponent("agent.json")
    let fm = FileManager.default

    // Setting the token is a hand-edit of `agent.json` today, and copying a file aside before
    // editing it by hand is what people do. This one shares the prefix of our temporaries and
    // nothing else — it is not one of ours, and it is the user's only copy of whatever it holds.
    let backup = directory.appendingPathComponent(".agent.json.backup")
    try Data(#"{"token":"the user's"}"#.utf8).write(to: backup)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: backup.path)

    // A directory named exactly the way a temporary is named. `removeItem(at:)` would take it and
    // everything under it, so the sweep has to refuse a directory whatever it is called.
    let nested = directory.appendingPathComponent(".agent.json.\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    let child = nested.appendingPathComponent("keep.txt")
    try Data("keep".utf8).write(to: child)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86_400)], ofItemAtPath: nested.path)

    // And one that really is ours, so the sweep is doing its job in the same run.
    let abandoned = directory.appendingPathComponent(".agent.json.\(UUID().uuidString)")
    try Data(#"{"token":"leaked"}"#.utf8).write(to: abandoned)
    try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: abandoned.path)

    try AgentSettings(enabled: true, token: "t").save(to: url)

    #expect(fm.fileExists(atPath: backup.path))
    #expect(fm.fileExists(atPath: nested.path))
    #expect(fm.fileExists(atPath: child.path))
    #expect(!fm.fileExists(atPath: abandoned.path))
    #expect(AgentSettings.load(from: url)?.token == "t")
}
