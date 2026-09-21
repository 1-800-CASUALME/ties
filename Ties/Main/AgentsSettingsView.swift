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
///
/// The rule every control obeys: **it never claims a protection the file does not hold.** The
/// controls read the value in memory and the server reads the file, so a write that fails puts
/// the value back and says so beside the control that failed — otherwise a switch could read
/// "off" while `agent.json` still said `enabled: true` and the server went on answering.
struct AgentsSettingsView: View {
    @Environment(AppModel.self) private var model

    /// How often the trail looks to see whether it has grown. A beat, not a read — see
    /// `followTheTrail()`.
    private static let beat = Duration.seconds(5)

    @State private var entries: [AgentAuditEntry] = []
    /// The size and modification date the trail had when it was last read, so a beat that finds
    /// them unchanged costs one `stat` instead of a whole file.
    @State private var lastSeen: AgentTrailStamp?
    /// `Bundle.url(forAuxiliaryExecutable:)` goes to the filesystem, so it is resolved once on
    /// appear rather than on every pass through `body`.
    @State private var serverURL: URL?
    @State private var confirmingRevoke = false
    /// The last write that failed, and which control it belongs to.
    @State private var failure: SaveFailure?
    /// Something that went right and is worth a line — a token copied, a token replaced.
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("Let agents ask who you know", isOn: enabled)
                    .toggleStyle(.switch)
                warning(.theSwitch)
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
                warning(.scope)
            } footer: {
                Text("Ties applies the level in the server, so an agent cannot ask for more than you grant here. Message content never leaves. Agents get what Ties derived, never what it read.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Let an agent add a note to a person", isOn: allowNotes)
                    .toggleStyle(.switch)
                warning(.notes)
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
                            .accessibilityLabel("Token, hidden")
                            .accessibilityValue(tokenTail)
                        Spacer(minLength: 0)
                        Button("Copy", action: copyToken)
                        Button("New Token…") { confirmingRevoke = true }
                    }
                }
                HStack(spacing: 10) {
                    Button("Copy Config", action: copyConfig)
                        .disabled(serverURL == nil)
                    if let serverURL {
                        Text(serverURL.path)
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
                warning(.token)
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
                    Text("Nothing answered yet. A call Ties refused — agents off, a token it no longer accepts, a tool past the scope — leaves no line, so an empty list means nothing has been answered, not that nothing has asked.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    List(rows) { row in
                        AuditRow(entry: row.entry)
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
                warning(.trail)
            } header: {
                Text("What agents have asked")
            } footer: {
                Text("The last hundred answered calls: who asked, which tool, what they asked and how many people came back. A refused call is not written down at all — the line comes after the answer — so this is a record of what agents got, never of what they tried. Where a call was about one person, these lines name the tool and not the person.")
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
        .task {
            serverURL = model.mcpExecutableURL
            await followTheTrail()
        }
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

    /// Which control a failure belongs to, so the warning appears beside the thing that did not
    /// take rather than as a caption two sections below it. Clear is in here for the same reason
    /// the four settings controls are: it is the last thing on this pane that can fail, and a
    /// failed Clear reported anywhere else reads like a Clear that worked.
    private enum AgentControl {
        case theSwitch, scope, notes, token, trail
    }

    /// Something that did not happen, and the control it did not happen to. The whole sentence
    /// is carried rather than assembled at the far end, because the four controls above fail by
    /// not saving `agent.json` and Clear fails by not removing a different file — one lead
    /// sentence for both would have to be vague enough to be true of either, and a warning that
    /// names the wrong file is barely better than no warning.
    private struct SaveFailure: Equatable {
        let control: AgentControl
        let text: String
    }

    /// The one sentence for a settings write that did not land, so the four controls that share
    /// that failure share its wording too.
    private static func couldNotSave(_ reason: String) -> String {
        "This didn't take. Ties couldn't save agent.json, so agents still work exactly as they did. \(reason)"
    }

    /// Sets one field, writes the file, and puts the field back when the write fails.
    ///
    /// The order is the point. Each control reads the value in memory while the server reads
    /// `agent.json`, so a value left changed after a failed write is a control claiming a
    /// protection the file does not hold: a switch reading "off" while the file still says
    /// `enabled: true` and `AgentService` goes on answering, a scope reading "profiles only"
    /// while the file still grants notes and phone numbers. Putting the value back keeps the
    /// control and the file saying the same thing, and the warning beside it says what happened.
    private func set<Value>(_ field: WritableKeyPath<AgentSettings, Value>, to value: Value, control: AgentControl) {
        let previous = model.agentSettings[keyPath: field]
        model.agentSettings[keyPath: field] = value
        if let reason = model.saveAgentSettings() {
            model.agentSettings[keyPath: field] = previous
            message = nil
            withAnimation(.snappy) { failure = SaveFailure(control: control, text: Self.couldNotSave(reason)) }
        } else {
            withAnimation(.snappy) { failure = nil }
        }
    }

    /// What a control says when the thing it does did not happen: that nothing changed, and why
    /// — beside the control, in a warning treatment, because the only thing worse than a privacy
    /// setting that will not save is one that will not save quietly.
    @ViewBuilder
    private func warning(_ control: AgentControl) -> some View {
        if let failure, failure.control == control {
            Label {
                Text(failure.text)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            .font(.callout)
            .foregroundStyle(.red)
            .transition(.opacity)
        }
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { model.agentSettings.enabled },
            set: { set(\.enabled, to: $0, control: .theSwitch) }
        )
    }

    private var scope: Binding<AgentScope> {
        Binding(
            get: { model.agentSettings.scope },
            set: { set(\.scope, to: $0, control: .scope) }
        )
    }

    private var allowNotes: Binding<Bool> {
        Binding(
            get: { model.agentSettings.allowNotes },
            set: { set(\.allowNotes, to: $0, control: .notes) }
        )
    }

    // MARK: - The token

    /// Dots and the last four characters. Enough to tell the token an agent's config holds from
    /// the one that replaced it, and not enough to be either.
    private var maskedToken: String {
        let dots = String(repeating: "•", count: 12)
        guard model.agentSettings.token.count > 4 else { return dots }
        return dots + model.agentSettings.token.suffix(4)
    }

    /// What VoiceOver reads instead of twelve bullets.
    private var tokenTail: String {
        let token = model.agentSettings.token
        return token.count > 4 ? "Hidden, ending \(token.suffix(4))" : "Not set yet"
    }

    /// Writes the settings as they stand, so the token about to be handed out is one the file
    /// has. Until something saves, the token is one this launch made up and no file holds:
    /// copying it would give an agent a token the server is never shown.
    private func pinToken() -> Bool {
        if let reason = model.saveAgentSettings() {
            message = nil
            withAnimation(.snappy) { failure = SaveFailure(control: .token, text: Self.couldNotSave(reason)) }
            return false
        }
        withAnimation(.snappy) { failure = nil }
        return true
    }

    private func copyToken() {
        guard pinToken() else { return }
        copy(model.agentSettings.token)
        message = "Token copied. It goes in the agent's environment as TIES_AGENT_TOKEN."
    }

    private func copyConfig() {
        // The button is disabled without a server, so the only way through here is a block that
        // would not serialize — and a copy that did not happen has to say so beside the button
        // rather than as a line that reads like the copy went fine.
        guard let serverURL,
              let json = AgentClientConfig.json(executable: serverURL, token: model.agentSettings.token) else {
            message = nil
            withAnimation(.snappy) {
                failure = SaveFailure(
                    control: .token,
                    text: "Nothing was copied. Ties couldn't build the config block for this token."
                )
            }
            return
        }
        guard pinToken() else { return }
        copy(json)
        message = model.agentSettings.enabled
            ? "Config copied. Paste it into your agent's config file."
            : "Config copied. Agents are still off — the switch above is what makes it answer."
    }

    /// `AppModel` puts the old token back when the file could not be written, so a failure here
    /// is a revocation that did not happen and has to read as one.
    private func revoke() {
        if let reason = model.revokeAgentToken() {
            message = nil
            withAnimation(.snappy) { failure = SaveFailure(control: .token, text: Self.couldNotSave(reason)) }
        } else {
            withAnimation(.snappy) { failure = nil }
            message = "New token. Copy the config again wherever you pasted the old one."
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - The trail

    /// One line of the trail, with an identity that survives a refresh.
    ///
    /// Keying `ForEach` by position would give every row a new identity the moment a call lands,
    /// because the newest line goes on the front and shifts the rest — so one new call
    /// cross-fades the whole list instead of inserting a row. The key is the line's own contents
    /// instead, which are what the file holds and do not move. Two byte-identical lines are
    /// possible (the trail's timestamps are whole seconds), so a counter distinguishes them; a
    /// third identical line renumbers the other two, which costs one cross-fade in a case that
    /// costs nothing.
    private struct TrailRow: Identifiable {
        let id: String
        let entry: AgentAuditEntry
    }

    /// Built once per pass through `body`, which is why the two emptiness questions above are
    /// put to `entries` instead: asking `rows` would rebuild the dictionary and every key to
    /// learn something the entries already know.
    private var rows: [TrailRow] {
        var seen: [String: Int] = [:]
        return entries.map { entry in
            let key = "\(entry.at.timeIntervalSince1970)|\(entry.client)|\(entry.tool)|\(entry.query)|\(entry.count)"
            let repeats = seen[key, default: 0]
            seen[key] = repeats + 1
            return TrailRow(id: repeats == 0 ? key : "\(key)|\(repeats)", entry: entry)
        }
    }

    /// Follows the trail for as long as this view is alive — which is longer than it is on
    /// screen, because a `TabView` keeps the tabs the user has already visited, so this goes on
    /// beating behind the Lookup tab.
    ///
    /// That is affordable only because a beat is a `stat`. `AgentAudit.recent` reads the whole
    /// append-only file and keeps the last hundred lines, so the read costs as much as the trail
    /// is long — and doing that every five seconds forever, for a tab nobody is looking at, is
    /// the kind of thing that turns up later as a mystery. The file is only ever appended to or
    /// removed, so `AgentTrailStamp` — its size, its modification time, or nothing at all when
    /// it is gone — is enough to know both that there is nothing to re-read and that a Clear
    /// happened in another window. That stamp has to be a live one, and `AgentTrailStamp` says
    /// at length why the obvious way to take it is not.
    private func followTheTrail() async {
        while !Task.isCancelled {
            await reloadIfChanged()
            do {
                try await Task.sleep(for: Self.beat)
            } catch {
                return
            }
        }
    }

    private func reloadIfChanged() async {
        let audit = model.agentAudit
        let stamp = AgentTrailStamp.current(for: audit.url)
        guard stamp != lastSeen else { return }
        lastSeen = stamp
        // Off the main actor: the file is as long as the user's agents have been busy, and
        // decoding it is not work the window should stop for.
        let loaded = await Task.detached { (try? audit.recent(limit: 100)) ?? [] }.value
        // Clear runs on this actor too, but it can be drained while the read above is still off
        // it — and then these are the lines the user just deleted. The stamp we set before
        // awaiting is the proof nothing intervened: Clear sets `lastSeen` to nil, so a mismatch
        // here means this answer is about a file that no longer says what it said.
        guard lastSeen == stamp else { return }
        guard loaded != entries else { return }
        withAnimation(.snappy) { entries = loaded }
    }

    private func clear() {
        do {
            try model.agentAudit.clear()
            lastSeen = nil
            withAnimation(.snappy) {
                entries = []
                failure = nil
            }
        } catch {
            message = nil
            withAnimation(.snappy) {
                failure = SaveFailure(
                    control: .trail,
                    text: "This didn't take. Ties couldn't remove the trail file, so every line above is still on disk. \(error.localizedDescription)"
                )
            }
        }
    }
}

// MARK: - One line of the trail

/// One call, as the pane says it: *Claude Code asked "who knows Stripe onboarding" — 3 people,
/// 14:22* (design §5.5). The sentence and the count come from `TiesCore`, where they are tested
/// against the server's own list of tools; what is left here is the layout and the clock.
private struct AuditRow: View {
    let entry: AgentAuditEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.sentence)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("\(entry.countPhrase), \(time)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
        .padding(.vertical, 1)
    }

    /// The time for anything today, the date as well for anything older: a hundred lines can
    /// reach back weeks, and four identical "14:22"s from four different days say nothing.
    private var time: String {
        Calendar.current.isDateInToday(entry.at)
            ? entry.at.formatted(date: .omitted, time: .shortened)
            : entry.at.formatted(date: .abbreviated, time: .shortened)
    }
}
