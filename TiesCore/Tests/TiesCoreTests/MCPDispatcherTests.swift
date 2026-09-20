import Testing
import Foundation
@testable import TiesCore

private func seededService(enabled: Bool = true, audit: AgentAudit? = nil) async throws -> (AgentService, Person) {
    let store = try Store.inMemory(); let e = HashEmbedder()
    let sara = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([sara], channels: [])
    let facts = ProfileFacts(occupation: "Growth lead", canHelpWith: ["growth"])
    try store.upsertProfile(Profile(personId: sara.id, facts: facts, confidence: 1, providerId: "x", embedding: try await e.embed(facts.searchableText), embedderId: e.id))
    let settings = AgentSettings(enabled: enabled, scope: .relationship, token: "t")
    return (AgentService(store: store, embedder: e, settings: settings, audit: audit, client: "agent"), sara)
}

private func request(_ id: Any?, _ method: String, _ params: [String: Any] = [:]) throws -> String {
    var object: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
    if let id { object["id"] = id }
    return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func decode(_ line: String?) throws -> [String: Any] {
    let line = try #require(line)
    #expect(!line.contains("\n"))   // one reply per line, or the transport breaks
    return try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
}

@Test func initializeAnswersWithProtocolAndServer() async throws {
    let (service, _) = try await seededService()
    let d = MCPDispatcher(service: service, refusal: nil)
    let reply = try decode(await d.handle(try request(1, "initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": "Claude Code", "version": "1"]])))
    #expect(reply["jsonrpc"] as? String == "2.0")
    #expect(reply["id"] as? Int == 1)
    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["protocolVersion"] as? String == "2025-06-18")
    #expect((result["capabilities"] as? [String: Any])?["tools"] is [String: Any])
    let server = result["serverInfo"] as? [String: Any]
    #expect(server?["name"] as? String == "ties")
    #expect((server?["version"] as? String)?.isEmpty == false)
    // The initialized notification has no id and gets no reply.
    #expect(await d.handle(try request(nil, "notifications/initialized")) == nil)
    // `ping` answers with an empty result object, and a string id comes back a string id.
    let pong = try decode(await d.handle(try request("p", "ping")))
    #expect((pong["result"] as? [String: Any])?.isEmpty == true)
    #expect(pong["id"] as? String == "p")
}

@Test func toolsListHasSevenTools() async throws {
    let (service, _) = try await seededService()
    let reply = try decode(await MCPDispatcher(service: service, refusal: nil).handle(try request(2, "tools/list")))
    let tools = (reply["result"] as? [String: Any])?["tools"] as? [[String: Any]]
    #expect(tools?.count == 7)
}

@Test func toolsCallReturnsTextContent() async throws {
    let (service, sara) = try await seededService()
    let d = MCPDispatcher(service: service, refusal: nil)
    let reply = try decode(await d.handle(try request(3, "tools/call", ["name": "find_people", "arguments": ["query": "growth"]])))
    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == false)
    let content = try #require((result["content"] as? [[String: Any]])?.first)
    #expect(content["type"] as? String == "text")
    let text = try #require(content["text"] as? String)
    let payload = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect((payload["people"] as? [[String: Any]])?.first?["id"] as? String == sara.id)
}

@Test func toolErrorsAreResultsNotProtocolErrors() async throws {
    let (service, _) = try await seededService()
    let d = MCPDispatcher(service: service, refusal: nil)
    let unknown = try decode(await d.handle(try request(4, "tools/call", ["name": "nope", "arguments": [:]])))
    let result = try #require(unknown["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == true)
    #expect(((result["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("nope") == true)
    let missing = try decode(await d.handle(try request(5, "tools/call", ["arguments": [:]])))
    #expect((missing["error"] as? [String: Any])?["code"] as? Int == -32602)
}

@Test func unknownMethodIsMinus32601() async throws {
    let (service, _) = try await seededService()
    let d = MCPDispatcher(service: service, refusal: nil)
    let reply = try decode(await d.handle(try request(6, "resources/list")))
    #expect((reply["error"] as? [String: Any])?["code"] as? Int == -32601)
    #expect(reply["id"] as? Int == 6)
    // A notification for an unknown method is still a notification: no reply.
    #expect(await d.handle(try request(nil, "notifications/whatever")) == nil)
}

@Test func garbageIsAParseError() async throws {
    let (service, _) = try await seededService()
    let d = MCPDispatcher(service: service, refusal: nil)
    #expect((try decode(await d.handle("{not json"))["error"] as? [String: Any])?["code"] as? Int == -32700)
    #expect((try decode(await d.handle("[1,2]"))["error"] as? [String: Any])?["code"] as? Int == -32600)
    #expect(await d.handle("") == nil)
}

@Test func refusedServerStillInitializesButRefusesEveryCall() async throws {
    let d = MCPDispatcher(service: nil, refusal: "Ties agents are off. Turn them on in Ties › Settings › Agents.")
    let hello = try decode(await d.handle(try request(1, "initialize")))
    #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-06-18")
    let listed = try decode(await d.handle(try request(2, "tools/list")))
    #expect(((listed["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 7)
    let reply = try decode(await d.handle(try request(3, "tools/call", ["name": "find_people", "arguments": ["query": "growth"]])))
    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == true)
    #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "Ties agents are off. Turn them on in Ties › Settings › Agents.")
}

/// The other refusal `main.swift` builds: a token that is not this install's. The decision
/// itself is `AgentSettings.accepts(token:)` (tested in `AgentServiceTests`); what matters here
/// is that a client still gets a conversation, and a sentence, rather than a dead pipe.
@Test func aBadTokenRefusesEveryCallButStillSpeaks() async throws {
    let d = MCPDispatcher(service: nil, refusal: "Bad token.")
    #expect(try decode(await d.handle(try request(1, "initialize")))["result"] != nil)
    let reply = try decode(await d.handle(try request(2, "tools/call", ["name": "get_person", "arguments": ["id": "x"]])))
    let result = try #require(reply["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == true)
    #expect((result["content"] as? [[String: Any]])?.first?["text"] as? String == "Bad token.")
}

@Test func disabledSettingsAreAnErrorResult() async throws {
    let (service, _) = try await seededService(enabled: false)
    let reply = try decode(await MCPDispatcher(service: service, refusal: nil).handle(try request(1, "tools/call", ["name": "list_groups", "arguments": [:]])))
    #expect((reply["result"] as? [String: Any])?["isError"] as? Bool == true)
}

@Test func clientNameFromInitializeReachesTheAudit() async throws {
    let audit = AgentAudit(url: tmp().appendingPathComponent("agent-audit.jsonl"))
    let (service, _) = try await seededService(audit: audit)
    let d = MCPDispatcher(service: service, refusal: nil)
    _ = await d.handle(try request(1, "initialize", ["clientInfo": ["name": "Claude Code"]]))
    _ = await d.handle(try request(2, "tools/call", ["name": "list_groups", "arguments": [:]]))
    #expect(try audit.recent().first?.client == "Claude Code")
}
