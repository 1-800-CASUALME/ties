import Foundation

/// The seven tools an agent can call, by the names `AgentService` answers to.
///
/// These names used to be written out a second time in the settings pane, which is how a
/// renamed tool stops being explained without anything failing: the server answers to the new
/// name, the pane goes on matching the old one, and every line about it quietly falls back to
/// "called <tool>". This is the one list, and `AgentReadoutTests` pins it to the `tools/list`
/// payload the server actually advertises, so a rename breaks a test instead of a sentence.
public enum AgentTool: String, CaseIterable, Sendable {
    case findPeople = "find_people"
    case getPerson = "get_person"
    case listGroups = "list_groups"
    case peopleInGroup = "people_in_group"
    case recentlyActive = "recently_active"
    case suggestFor = "suggest_for"
    case addNote = "add_note"
}

/// How one audit line reads in Settings › Agents — *Claude Code asked "who knows Stripe
/// onboarding" — 3 people, 14:22* (MCP design §5.5).
///
/// Here rather than in the view because it is a pure function of an entry and the one place
/// the trail is turned back into English: a sentence that mis-describes a call is a privacy
/// claim that is wrong, and that is worth a test rather than an eye.
public extension AgentAuditEntry {
    /// What the agent did, in a sentence.
    ///
    /// **Why two of these name no one.** `query` holds whatever the call was about, which for
    /// `get_person` and `add_note` is a person id. §5.5 records the tool, the query and the
    /// count and *never the people*, so neither sentence resolves that id to a name: the
    /// settings pane is the only place a name could come back, and putting it there would undo
    /// in the reading exactly what the file went to the trouble of not writing. Printing the
    /// raw id instead would keep the letter of that and say nothing a person can read. So both
    /// say what happened and leave the person out — and the note itself, signed and sitting in
    /// that person's notes, is where the user sees which one it was.
    var sentence: String {
        guard let known = AgentTool(rawValue: tool) else {
            // A tool this build has never heard of: say its name rather than invent a sentence.
            return "\(client) called \(tool)"
        }
        switch known {
        case .findPeople, .suggestFor:
            return "\(client) asked \u{201C}\(query)\u{201D}"
        case .getPerson:
            return "\(client) read one profile"
        case .listGroups:
            return "\(client) listed your groups"
        case .peopleInGroup:
            return "\(client) asked who is in a group"
        case .recentlyActive:
            return "\(client) asked who you have spoken to in \(query)"
        case .addNote:
            return "\(client) left a note on a person"
        }
    }

    /// What came back, counted in whatever the answer was made of: `list_groups` returns groups,
    /// and a line reading "0 people" for four of them would be wrong twice over. `add_note`
    /// returns nothing to count — the line exists because the note was written.
    var countPhrase: String {
        switch AgentTool(rawValue: tool) {
        case .listGroups:
            return "\(count) \(count == 1 ? "group" : "groups")"
        case .addNote:
            return "saved"
        default:
            return "\(count) \(count == 1 ? "person" : "people")"
        }
    }
}

/// The block an agent's config file wants, as Settings › Agents copies it: `mcpServers` with a
/// command to spawn and the token in its environment.
///
/// `ties-mcp` talks over the pipe the client spawns it with, so there is no address in here to
/// get wrong, and `TIES_AGENT_TOKEN` — the variable `ties-mcp` reads at startup — is the whole
/// of what says the user meant to hand this network to that agent.
public enum AgentClientConfig {
    /// The JSON to paste, or `nil` if it could not be serialized.
    ///
    /// Built through `JSONSerialization` rather than string interpolation so that a path or a
    /// token with a quote in it is still valid JSON when it lands in the user's config file.
    public static func json(executable: URL, token: String) -> String? {
        let block: [String: Any] = [
            "mcpServers": [
                "ties": [
                    "command": executable.path,
                    "env": ["TIES_AGENT_TOKEN": token],
                ],
            ],
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: block,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// What the trail file looks like on disk at this instant: how long it is, and when it last
/// changed.
///
/// Settings › Agents follows a file another process appends to, on a five-second beat, and
/// re-reading a hundred lines every beat to find nothing new is work nobody asked for. Two
/// stamps compared are what buy that: the read happens on the beats where the trail actually
/// moved, and the rest cost one syscall.
///
/// **Why `stat(2)` and not `URL.resourceValues(forKeys:)`.** `resourceValues` caches what it
/// reads on the `URL`'s backing storage, and the URL the pane stats is the one `AgentAudit` was
/// built with at launch — every copy of that struct shares the cache. The second call therefore
/// hands back the first call's size and date, forever: the pane would read the trail once and
/// then look frozen for as long as the window stayed open, which is exactly the falsehood this
/// pane exists not to tell. `stat(2)` has nothing between it and the filesystem, so every call
/// is a fresh answer, and it carries the modification time to the nanosecond, so two appends
/// inside one second are still two different stamps.
///
/// Size alone would very nearly do — `AgentAudit.append` only ever opens `O_APPEND` and
/// `clear()` unlinks, so no write can leave the length where it was — and the modification time
/// is here for the case that is not a write at all: a file replaced under the pane.
public struct AgentTrailStamp: Equatable, Sendable {
    /// The file's length in bytes.
    public let size: Int
    /// When it last changed, to whatever precision the filesystem keeps.
    public let modified: Date

    /// The file as it is right now, or `nil` when there is no file — which is both a trail
    /// nothing has written yet and one that was just cleared, and a reader wants to hear about
    /// the second of those as much as about a new line.
    public static func current(for url: URL) -> AgentTrailStamp? {
        var info = stat()
        guard url.path.withCString({ stat($0, &info) }) == 0 else { return nil }
        let changed = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return AgentTrailStamp(size: Int(info.st_size), modified: Date(timeIntervalSince1970: changed))
    }
}
