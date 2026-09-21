import Testing
import Foundation
@testable import TiesCore

private func entry(_ tool: String, query: String = "", count: Int = 0, client: String = "Claude Code") -> AgentAuditEntry {
    AgentAuditEntry(at: Date(timeIntervalSince1970: 1_800_000_000), client: client, tool: tool, query: query, count: count)
}

// MARK: - The trail, read back

/// The promise of §5.5 as a test: the two tools whose `query` is a person id must not put that
/// id — or anything else about the person — into the sentence the user reads.
@Test func aTrailLineNamesNoPersonForTheTwoToolsThatCarryAnId() {
    let id = "9F3A7C21-0000-4000-8000-ABCDEF123456"
    #expect(entry("get_person", query: id, count: 1).sentence == "Claude Code read one profile")
    #expect(entry("add_note", query: id, count: 1).sentence == "Claude Code left a note on a person")
    for line in [entry("get_person", query: id, count: 1), entry("add_note", query: id, count: 1)] {
        #expect(!line.sentence.contains(id))
    }
}

/// The searches are the opposite case: the question *is* the record, and the user is owed it.
@Test func aSearchLineQuotesTheQuestionThatWasAsked() {
    #expect(entry("find_people", query: "who knows Stripe onboarding", count: 3).sentence
        == "Claude Code asked \u{201C}who knows Stripe onboarding\u{201D}")
    #expect(entry("suggest_for", query: "a designer for a payments app", count: 4).sentence
        == "Claude Code asked \u{201C}a designer for a payments app\u{201D}")
}

@Test func everyToolTheServerHasGetsItsOwnSentenceRatherThanTheFallback() {
    for tool in AgentTool.allCases {
        let sentence = entry(tool.rawValue, query: "30 days", count: 2).sentence
        #expect(!sentence.isEmpty)
        #expect(!sentence.contains("called \(tool.rawValue)"), "\(tool.rawValue) fell through to the unknown-tool line")
    }
}

/// A tool this build has never heard of still produces a line, and says which tool it was — the
/// trail is the user's record, and a call it cannot describe is still a call worth showing.
@Test func anUnknownToolIsNamedRatherThanHidden() {
    #expect(entry("teleport_person", count: 1).sentence == "Claude Code called teleport_person")
}

@Test func groupsAreCountedAsGroupsAndPeopleAsPeople() {
    #expect(entry("list_groups", count: 4).countPhrase == "4 groups")
    #expect(entry("list_groups", count: 1).countPhrase == "1 group")
    #expect(entry("find_people", count: 3).countPhrase == "3 people")
    #expect(entry("find_people", count: 1).countPhrase == "1 person")
    #expect(entry("add_note", count: 1).countPhrase == "saved")
}

/// The reason `AgentTool` exists. The pane's sentences are written per tool name, so a tool
/// renamed in `AgentService` and not here would degrade to "called <tool>" with nothing failing.
@Test func theToolNamesMatchWhatTheServerAdvertises() {
    let advertised = Set(AgentService.toolDefinitions.compactMap { $0["name"] as? String })
    #expect(advertised == Set(AgentTool.allCases.map(\.rawValue)))
}

// MARK: - The config an agent is handed

@Test func theConfigBlockNamesTheServerAndTheToken() throws {
    let json = try #require(AgentClientConfig.json(
        executable: URL(fileURLWithPath: "/Applications/Ties.app/Contents/MacOS/ties-mcp"),
        token: "tok-en_123"
    ))
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let ties = try #require(((parsed["mcpServers"] as? [String: Any])?["ties"]) as? [String: Any])
    #expect(ties["command"] as? String == "/Applications/Ties.app/Contents/MacOS/ties-mcp")
    #expect((ties["env"] as? [String: String])?["TIES_AGENT_TOKEN"] == "tok-en_123")
    // The path is what an agent has to spawn; an escaped slash in it is valid JSON and unreadable.
    #expect(json.contains("/Applications/Ties.app/Contents/MacOS/ties-mcp"))
}

/// The reason this is built rather than interpolated: a quote in either value would otherwise
/// produce a config file the agent cannot parse.
@Test func theConfigBlockSurvivesAQuoteInThePathOrTheToken() throws {
    let json = try #require(AgentClientConfig.json(
        executable: URL(fileURLWithPath: "/tmp/od\"d/ties-mcp"),
        token: "a\"b\\c"
    ))
    let parsed = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    let ties = try #require(((parsed["mcpServers"] as? [String: Any])?["ties"]) as? [String: Any])
    #expect(ties["command"] as? String == "/tmp/od\"d/ties-mcp")
    #expect((ties["env"] as? [String: String])?["TIES_AGENT_TOKEN"] == "a\"b\\c")
}

/// The variable name is a contract with `ties-mcp`, which reads exactly this one at startup.
@Test func theConfigUsesTheVariableTheServerReads() throws {
    let json = try #require(AgentClientConfig.json(executable: URL(fileURLWithPath: "/x/ties-mcp"), token: "t"))
    #expect(json.contains("TIES_AGENT_TOKEN"))
}

// MARK: - What the settings pane's revert rests on

/// Settings › Agents puts a control back when its write fails, so that no switch can claim a
/// protection `agent.json` does not hold. That is only possible because a write that cannot
/// happen says so rather than returning quietly — which is what this pins.
@Test func aSaveThatCannotHappenThrowsRatherThanPassing() throws {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
    // A directory standing exactly where the file should go: nothing can create a file there.
    let blocked = directory.appendingPathComponent("agent.json")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(throws: (any Error).self) {
        try AgentSettings(enabled: true, scope: .everything, token: "t").save(to: blocked)
    }
    // And nothing of the settings landed: the file the server reads is still not there.
    #expect(AgentSettings.load(from: blocked) == nil)
}
