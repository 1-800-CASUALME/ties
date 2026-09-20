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
    let (store, sara, _) = try await seed()
    await #expect(throws: AgentError.unauthorized) {
        _ = try await service(store, scope: .profiles).call("recently_active", arguments: [:])
    }
    let r = try await service(store, scope: .relationship).call("recently_active", arguments: ["days": 7])
    #expect(people(r).map { $0["id"] as? String } == [sara.id])
    #expect(people(r).first?["lastContact"] != nil)
    // Bob has never been talked to and Sara's last contact is an hour old: nothing within 0 days.
    let none = try await service(store).call("recently_active", arguments: ["days": 0])
    #expect(people(none).isEmpty)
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
    let groups = try await service(store).call("list_groups", arguments: [:])["groups"] as? [[String: Any]]
    #expect(groups?.count == 1)
    #expect(groups?.first?["name"] as? String == "Growth")
    #expect(groups?.first?["count"] as? Int == 2)
    let members = people(try await service(store).call("people_in_group", arguments: ["id": "g1"]))
    #expect(Set(members.compactMap { $0["id"] as? String }) == [sara.id, bob.id])
    #expect(members.first { $0["id"] as? String == bob.id }?["name"] as? String == "Bob Ray")
}

@Test func suggestForIsFindPeopleCappedAtFour() async throws {
    let (store, sara, _) = try await seed()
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
