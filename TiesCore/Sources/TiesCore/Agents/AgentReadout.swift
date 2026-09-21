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
