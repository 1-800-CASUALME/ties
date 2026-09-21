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

// MARK: - Following a trail another process is writing

/// The stamp the settings pane beats on has to be *live*, and the obvious way to write it is not.
///
/// The pane holds one `AgentAudit`, made once at launch, and stats `audit.url` every five
/// seconds — the same `URL` value every beat. `URL.resourceValues(forKeys:)` caches what it reads
/// on that URL's backing storage, so an implementation built on it answers with the first size
/// and date it ever saw for as long as the app runs: the trail is read once and then looks frozen
/// with the window open and an agent working. This test is that shape on purpose — a long-lived
/// value holding the URL, appends through it, a stamp between each — so an implementation that
/// caches fails it. One that builds a fresh `URL` per call would pass it while the pane still
/// froze, which is why the URL here is never rebuilt.
@Test func aTrailThatGrowsLooksDifferentEveryTimeItIsStamped() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // Held once, the way `AppModel` holds it, and never rebuilt.
    let audit = AgentAudit(url: AgentAudit.defaultURL(beside: directory.appendingPathComponent("ties.sqlite")))

    #expect(AgentTrailStamp.current(for: audit.url) == nil, "a trail with no file yet has no stamp")

    var stamps: [AgentTrailStamp] = []
    for beat in 0 ..< 3 {
        try audit.append(entry("find_people", query: "beat \(beat)", count: beat))
        stamps.append(try #require(AgentTrailStamp.current(for: audit.url)))
    }
    #expect(stamps[1] != stamps[0], "the second line was invisible: the stamp is cached, not live")
    #expect(stamps[2] != stamps[1], "the third line was invisible: the stamp is cached, not live")
    #expect(try audit.recent().count == 3, "and the lines really were on disk to be seen")
}

/// The other half of the same guard. A trail that is cleared — from this pane, from a second
/// window, or by `deleteEverything()` — stamps as nothing again, so an open pane finds out
/// instead of going on showing lines from a file that no longer exists.
@Test func aClearedTrailStampsAsNothingAgain() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let audit = AgentAudit(url: AgentAudit.defaultURL(beside: directory.appendingPathComponent("ties.sqlite")))

    try audit.append(entry("find_people", query: "who knows Stripe onboarding", count: 3))
    #expect(AgentTrailStamp.current(for: audit.url) != nil)

    try audit.clear()
    #expect(AgentTrailStamp.current(for: audit.url) == nil, "the cleared trail still stamps as a file")

    // And a trail that comes back is seen coming back.
    try audit.append(entry("list_groups", count: 2))
    #expect(AgentTrailStamp.current(for: audit.url) != nil)
}
