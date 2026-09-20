import AppKit
import SwiftUI
import TiesCore

/// Settings › Agents: the pane for the one feature where data leaves Ties on somebody else's
/// initiative, and therefore the one pane that is mostly about what it will not do (MCP design
/// §5).
///
/// Five things, in the order a person decides them: the switch, what an agent may see, whether
/// it may write a note, how to hand one the token, and what it has actually asked. Every
/// control writes `agent.json` the moment it is touched, and `ties-mcp` re-reads that file
/// before every call — so nothing here waits on a restart of the app or of the agent, and the
/// copy says so rather than leaving the user to hope.
struct AgentsSettingsView: View {
    @Environment(AppModel.self) private var model

    /// How often the trail re-reads itself while this pane is open, so a call made by an agent
    /// in another window appears here without anything being clicked.
    private static let refreshInterval = Duration.seconds(5)

    @State private var entries: [AgentAuditEntry] = []
    @State private var confirmingRevoke = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Let agents ask who you know", isOn: enabled)
                    .toggleStyle(.switch)
            } footer: {
                Text("Off, an agent that asks is told agents are off and nothing is read — not even to say who exists. Ties reads this switch again before every request, so turning it on, narrowing it, or turning it off reaches a conversation that is already running. Nothing to restart.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("They may see", selection: scope) {
                    ForEach(AgentScope.allCases, id: \.self) { level in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(Self.title(level))
                            Text(Self.caption(level))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(level)
                    }
                }
                .pickerStyle(.radioGroup)
            } footer: {
                Text("Ties applies the level in the server, so an agent cannot ask for more than you grant here. Message content never leaves. Agents get what Ties derived, never what it read.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Let an agent add a note to a person", isOn: allowNotes)
                    .toggleStyle(.switch)
            } footer: {
                Text("A note is the only thing an agent can write, and it arrives signed with the agent's name, in the person's own notes, where you will see it. The note is saved before its line in the trail below, so an agent that reports a failed note may have written it anyway — look at the person before asking twice.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Token") {
                    HStack(spacing: 8) {
                        Text(maskedToken)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Copy", action: copyToken)
                        Button("New Token…") { confirmingRevoke = true }
                    }
                }
                HStack(spacing: 10) {
                    Button("Copy Config", action: copyConfig)
                        .disabled(model.mcpExecutableURL == nil)
                    if let executable = model.mcpExecutableURL {
                        Text(executable.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    } else {
                        // Task 13 adds the target. Until it has run there is no command for an
                        // agent's config to name, so there is no config worth copying either.
                        Label("Build the server with `make mcp`, then reopen Settings.", systemImage: "hammer")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Connecting an agent")
            } footer: {
                Text("Copy Config puts the block an agent's config file wants — the server to run and this token in its environment — on the clipboard. One token per install: a new one is checked on the next call an agent makes, so whoever is still holding the old one stops working immediately.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                if entries.isEmpty {
                    Text("Nothing yet. Every call an agent makes lands here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    List {
                        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                            AuditRow(entry: entry)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .frame(height: 150)
                }
                HStack {
                    Spacer()
                    Button("Clear", role: .destructive, action: clear)
                        .disabled(entries.isEmpty)
                }
            } header: {
                Text("What agents have asked")
            } footer: {
                Text("The last hundred calls: who asked, which tool, what they asked and how many people came back — never which people they were.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Make a new token?", isPresented: $confirmingRevoke) {
            Button("New Token", role: .destructive, action: revoke)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The token every agent's config holds stops working immediately, on its very next call. Copy the config again wherever you pasted it.")
        }
        .task { await refreshWhileVisible() }
    }

    // MARK: - The scope, said in full

    private static func title(_ scope: AgentScope) -> String {
        switch scope {
        case .profiles: "Profiles only"
        case .relationship: "Profiles and relationship"
        case .everything: "Everything"
        }
    }

    /// What the level actually grants, in the words of design §5.2. All three are on screen at
    /// once rather than one caption for whichever is selected: the promise is that the scope is
    /// *visible*, and a person choosing between three levels is owed the other two.
    private static func caption(_ scope: AgentScope) -> String {
        switch scope {
        case .profiles: "Name, occupation, summary, companies, skills, sources."
        case .relationship: "…plus when you last talked and how often."
        case .everything: "…plus phone numbers, emails and your notes."
        }
    }

    // MARK: - Writing it down

    /// Each control writes the whole file as it is touched — there is no "done" on a settings
    /// pane, and the file is a hundred bytes — and says so when it couldn't. The answer is for
    /// the two callers that hand the token out: a token copied out of a file that was never
    /// written is one the server will never be shown.
    @discardableResult
    private func save() -> Bool {
        message = model.saveAgentSettings()
        return message == nil
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { model.agentSettings.enabled },
            set: {
                model.agentSettings.enabled = $0
                save()
            }
        )
    }

    private var scope: Binding<AgentScope> {
        Binding(
            get: { model.agentSettings.scope },
            set: {
                model.agentSettings.scope = $0
                save()
            }
        )
    }

    private var allowNotes: Binding<Bool> {
        Binding(
            get: { model.agentSettings.allowNotes },
            set: {
                model.agentSettings.allowNotes = $0
                save()
            }
        )
    }

    // MARK: - The token

    /// Dots and the last four characters. Enough to tell the token an agent's config holds from
    /// the one that replaced it, and not enough to be either.
    private var maskedToken: String {
        let token = model.agentSettings.token
        let dots = String(repeating: "•", count: 12)
        guard token.count > 4 else { return dots }
        return dots + token.suffix(4)
    }

    /// Saves before handing the token out. Until something saves, the token is one this launch
    /// made up and no file has: copying it without writing it would give an agent a token the
    /// server will never be shown.
    private func copyToken() {
        guard save() else { return }
        copy(model.agentSettings.token)
        message = "Token copied. It goes in the agent's environment as TIES_AGENT_TOKEN."
    }

    private func copyConfig() {
        guard let executable = model.mcpExecutableURL, let json = Self.config(executable, token: model.agentSettings.token) else {
            message = "There is no server in this copy of Ties to point an agent at yet."
            return
        }
        guard save() else { return }
        copy(json)
        message = model.agentSettings.enabled
            ? "Config copied. Paste it into your agent's config file."
            : "Config copied. Agents are still off — the switch above is what makes it answer."
    }

    private func revoke() {
        message = model.revokeAgentToken() ?? "New token. Copy the config again wherever you pasted the old one."
    }

    /// The block an agent's config file wants: `mcpServers` with a command to spawn and the
    /// token in its environment. `ties-mcp` talks over the pipe the client spawns it with, so
    /// there is no address in here to get wrong, and `TIES_AGENT_TOKEN` is the whole of what
    /// says the user meant to hand this network to that agent.
    ///
    /// Built through `JSONSerialization` rather than string interpolation so that a path or a
    /// token with a quote in it is still valid JSON when it is pasted.
    private static func config(_ executable: URL, token: String) -> String? {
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

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - The trail

    /// Re-reads the trail on arrival and every few seconds after. The file is appended to by a
    /// different process, so there is nothing to observe — and reading a hundred short lines is
    /// cheap enough to simply do again.
    private func refreshWhileVisible() async {
        while !Task.isCancelled {
            await reload()
            do {
                try await Task.sleep(for: Self.refreshInterval)
            } catch {
                return
            }
        }
    }

    /// Off the main actor: the file is as long as the user's agents have been busy, and
    /// decoding it is not work the window should stop for.
    private func reload() async {
        let audit = model.agentAudit
        let loaded = await Task.detached { (try? audit.recent(limit: 100)) ?? [] }.value
        guard loaded != entries else { return }
        withAnimation(.snappy) { entries = loaded }
    }

    private func clear() {
        do {
            try model.agentAudit.clear()
            withAnimation(.snappy) { entries = [] }
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - One line of the trail

/// One call, as the pane says it: *Claude Code asked "who knows Stripe onboarding" — 3 people,
/// 14:22* (design §5.5).
///
/// **Why two of the tools name no one.** The trail's `query` field holds whatever the call was
/// about, which for `get_person` and `add_note` is a person id. §5.5 records the tool, the query
/// and the count and *never the people*, so this pane does not resolve those ids to names: the
/// pane is the only place a name could come back, and putting it here would undo in the reading
/// exactly what the file went to the trouble of not writing. Showing the raw id instead would
/// keep the letter of that and say nothing a person can read. So those two lines say what
/// happened and leave the person out — and the note itself, signed and sitting in that person's
/// notes, is where the user sees which one it was.
private struct AuditRow: View {
    let entry: AgentAuditEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(sentence)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("\(count), \(time)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .padding(.vertical, 1)
    }

    private var sentence: String {
        switch entry.tool {
        case "find_people", "suggest_for":
            "\(entry.client) asked \u{201C}\(entry.query)\u{201D}"
        case "get_person":
            "\(entry.client) read one profile"
        case "list_groups":
            "\(entry.client) listed your groups"
        case "people_in_group":
            "\(entry.client) asked who is in a group"
        case "recently_active":
            "\(entry.client) asked who you have spoken to in \(entry.query)"
        case "add_note":
            "\(entry.client) left a note on a person"
        default:
            "\(entry.client) called \(entry.tool)"
        }
    }

    /// What came back, counted in whatever the answer was made of — `list_groups` returns
    /// groups, and a line reading "0 people" for four of them would be wrong twice over.
    private var count: String {
        switch entry.tool {
        case "list_groups":
            "\(entry.count) \(entry.count == 1 ? "group" : "groups")"
        case "add_note":
            "saved"
        default:
            "\(entry.count) \(entry.count == 1 ? "person" : "people")"
        }
    }

    /// The time for anything today, the date as well for anything older: a hundred lines can
    /// reach back weeks, and four identical "14:22"s from four different days say nothing.
    private var time: String {
        Calendar.current.isDateInToday(entry.at)
            ? entry.at.formatted(date: .omitted, time: .shortened)
            : entry.at.formatted(date: .abbreviated, time: .shortened)
    }
}
