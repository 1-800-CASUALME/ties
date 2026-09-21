import SwiftUI
import TiesCore

/// Fourth screen of setup: pick which of the imported contacts are worth researching.
///
/// Not one alphabetical list of everybody any more (triage design §4). The address book arrives
/// sorted into four tiers by how strong a tie this Mac says there is — Close and Known ticked,
/// Silent and Thin collapsed and off — with the line between them under the user's own stepper,
/// and with the duplicate cards for one human being folded into a single row (§5).
///
/// The screen exists because research costs seconds per person and, with Lookup configured,
/// money per person. So the button counts what it will do and the line under it says what that
/// will cost: hiding the price is what makes people press Select All.
struct SelectView: View {
    @Environment(AppModel.self) private var model
    @Environment(WizardState.self) private var state

    @State private var people: [Person] = []
    @State private var channels: [String: [Channel]] = [:]
    @State private var signals: [String: LocalSignals] = [:]
    /// Every group, keyed by each of its members, so a row can ask what it belongs to.
    @State private var groups: [String: PersonGroup] = [:]
    /// The rows as they are drawn: tiered, sorted, filtered, duplicates folded away.
    @State private var sections: [TierSection] = []
    /// Whether a Lookup provider is set up, and so whether the estimate has lookups to bill.
    ///
    /// Read once with everything else and held, because asking is not a flag read:
    /// `LookupSettings.isConfigured()` builds an HTTP client and goes to the Keychain, and the
    /// estimate is recomputed on every pass over `body` — which is every keystroke in the search
    /// field. A Keychain round trip does not belong on a render path.
    @State private var lookupConfigured = false
    @State private var query = ""
    @State private var expanded: [Tier: Bool] = Dictionary(
        uniqueKeysWithValues: Tier.allCases.map { ($0, $0.selectedByDefault) }
    )
    /// The group whose popover is open, if any.
    @State private var openGroupId: String?
    /// Whether the tiers' default ticks have been applied. Once per visit, and only over an
    /// empty selection: coming back from Research must find the selection the user left.
    @State private var appliedDefaults = false
    /// The in-flight read, so a split or a confirm can replace it rather than race it.
    @State private var loadTask: Task<Void, Never>?
    @State private var errorMessage: String?

    /// One drawn row: a person, the tier they landed in, and — when their card is one of
    /// several for the same human being — the group they stand for. The other members are not
    /// rows of their own; they are behind the chip.
    private struct Row: Identifiable {
        var person: Person
        var tier: Tier
        var signals: LocalSignals?
        var group: PersonGroup?
        /// The group's other members, for the popover. Empty for an ordinary row.
        var others: [Person]
        var id: String { person.id }
    }

    private struct TierSection: Identifiable {
        var tier: Tier
        var rows: [Row]
        var id: Tier { tier }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .padding(.bottom, 8)
            }

            list

            footer
        }
        .padding(.top, 24)
        .animation(.snappy, value: sections.map(\.tier))
        .onAppear { load(proposing: true) }
        .onDisappear { loadTask?.cancel() }
        .onChange(of: state.thresholds) { rebuild() }
        .onChange(of: query) { rebuild() }
    }

    // MARK: - Above the list

    /// The search field, the two controls that move the tiers, and — while nothing has read the
    /// chat stores — one line saying what the tiers were worked out from.
    private var controls: some View {
        @Bindable var state = state

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search", text: $query)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 20) {
                Stepper(
                    "Talked in the last \(state.thresholds.closeDays) days",
                    value: $state.thresholds.closeDays,
                    in: 7...365,
                    step: 7
                )
                .help("Anyone you have talked to since then counts as Close")

                Toggle("Include people I've never talked to", isOn: includeSilent)
                    .toggleStyle(.switch)
                    .help("Ticks everyone in Silent")

                Spacer(minLength: 0)
            }
            .font(.callout)

            if untiered {
                Text("Your chats haven't been read, so these tiers come from the contact cards alone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    /// Whether nothing on this Mac has said who the user talks to — no triage pass this run, and
    /// no signals left by an earlier one. Close is then empty by definition and Silent is nearly
    /// everybody, which is worth one line of explanation rather than looking like a wrong answer.
    private var untiered: Bool {
        !state.triaged && signals.isEmpty
    }

    // MARK: - The list

    private var list: some View {
        List {
            // A tier nobody is in is not a section: four headers over an empty list, three of
            // them permanently empty, is the wall this screen replaced.
            ForEach(sections) { section in
                DisclosureGroup(isExpanded: expansion(section.tier)) {
                    ForEach(section.rows) { row in
                        rowView(row)
                    }
                } label: {
                    header(section)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
    }

    /// A section's own line: the tick that takes the whole tier, its name, and how many people
    /// are under it.
    private func header(_ section: TierSection) -> some View {
        HStack(spacing: 8) {
            Toggle(section.tier.title, isOn: tierSelection(section.tier))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel("Select everyone in \(section.tier.title)")
            Label(section.tier.title, systemImage: section.tier.systemImage)
                .font(.headline)
            Text("\(section.rows.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 10) {
            Toggle(row.person.displayName, isOn: selection(row.person.id))
                .toggleStyle(.checkbox)
                .labelsHidden()
            AvatarView(data: row.person.thumbnail, name: row.person.displayName, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.person.displayName)
                    .font(.body)
                if let organization = row.person.organization, !organization.isEmpty {
                    Text(organization)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let group = row.group {
                groupChip(row, group: group)
            }
        }
        .frame(height: 44)
        // So the empty space right of the name is part of the row, not a gap between targets.
        .contentShape(Rectangle())
        .onTapGesture { selection(row.person.id).wrappedValue.toggle() }
    }

    // MARK: - Duplicates

    /// The chip that says this row stands for more than one card, and opens the proposal.
    private func groupChip(_ row: Row, group: PersonGroup) -> some View {
        Button {
            openGroupId = group.id
        } label: {
            Text("\(group.memberIds.count) cards")
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.quaternary))
        }
        .buttonStyle(.plain)
        .help("\(group.memberIds.count) contact cards look like the same person")
        .accessibilityLabel("\(group.memberIds.count) cards for this person")
        .popover(isPresented: groupPopover(group.id)) { groupProposal(row, group: group) }
    }

    /// What is behind the chip: the cards themselves, with the channels they carry, and the two
    /// answers.
    ///
    /// It deliberately does not name the reason the cards were joined. A stored group can be a
    /// component cut out of a larger proposal, and a cut component keeps the whole proposal's
    /// reason — so a pair joined on a name and an employer can end up labelled "shared phone
    /// number", on the very screen whose job is to let somebody refuse a wrong merge. The
    /// channels listed below cannot overclaim: they are the evidence itself, and the user can
    /// see for themselves whether the two numbers match.
    private func groupProposal(_ row: Row, group: PersonGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(group.memberIds.count) cards, one person?")
                .font(.headline)
            Text("Research runs once over everything these cards know, and the profile is written to the first of them. Your address book is never changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach([row.person] + row.others, id: \.id) { member in
                HStack(alignment: .top, spacing: 8) {
                    AvatarView(data: member.thumbnail, name: member.displayName, size: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(member.displayName)
                            .font(.callout)
                        if let detail = memberDetail(member) {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            HStack {
                Button("Keep together") { confirm(group) }
                Spacer()
                Button("Split") { split(row, group: group) }
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }

    /// One card's employer and the channels it carries, which is what makes a join believable or
    /// obviously wrong.
    private func memberDetail(_ member: Person) -> String? {
        var parts: [String] = []
        if let organization = member.organization, !organization.isEmpty {
            parts.append(organization)
        }
        parts.append(contentsOf: (channels[member.id] ?? []).filter { $0.kind != .url }.map(\.value))
        let detail = parts.joined(separator: " · ")
        return detail.isEmpty ? nil : detail
    }

    private func confirm(_ group: PersonGroup) {
        openGroupId = nil
        do {
            try model.store.confirmGroup(id: group.id)
            load(proposing: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func split(_ row: Row, group: PersonGroup) {
        openGroupId = nil
        do {
            try model.store.splitGroup(id: group.id)
            // The cards that were standing behind this row are rows of their own now, and they
            // inherit the answer the row carried: saying two cards are two people is not saying
            // one of them should go unresearched.
            if state.selectedIds.contains(row.person.id) {
                state.selectedIds.formUnion(group.memberIds)
            }
            load(proposing: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Footer

    /// The one action, and what it will cost. The estimate sits under the button rather than
    /// beside it because it is about the button: this is the screen where the price is the point.
    private var footer: some View {
        VStack(spacing: 4) {
            PrimaryButton("Research \(state.selectedIds.count)") { state.next() }
                .disabled(state.selectedIds.isEmpty)

            if !state.selectedIds.isEmpty {
                Text(estimate.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
        .padding(.vertical, 16)
        .animation(.snappy, value: state.selectedIds.count)
    }

    /// What researching the selection will take, at the mode and the lane count the scanner will
    /// actually run with. One lookup per person when a Lookup provider is set up, none when it
    /// is not — an unconfigured service bills nothing.
    private var estimate: ResearchEstimate {
        ResearchEstimate.estimate(
            people: state.selectedIds.count,
            mode: model.scanMode,
            concurrency: model.scanConcurrency,
            lookupsPerPerson: lookupConfigured ? 1 : 0
        )
    }

    // MARK: - Selection

    private func selection(_ id: String) -> Binding<Bool> {
        Binding(
            get: { state.selectedIds.contains(id) },
            set: { isOn in
                if isOn {
                    state.selectedIds.insert(id)
                } else {
                    state.selectedIds.remove(id)
                }
            }
        )
    }

    /// A tier's tick: on when every row *shown* under it is picked, and it picks or drops exactly
    /// those rows. Shown rather than "everyone in the tier" so that the tick always agrees with
    /// what is on screen while a search is narrowing it.
    private func tierSelection(_ tier: Tier) -> Binding<Bool> {
        Binding(
            get: {
                let ids = rowIds(in: tier)
                return !ids.isEmpty && ids.allSatisfy { state.selectedIds.contains($0) }
            },
            set: { isOn in
                let ids = rowIds(in: tier)
                if isOn {
                    state.selectedIds.formUnion(ids)
                } else {
                    state.selectedIds.subtract(ids)
                }
                // Remembered on the wizard rather than only derived, so leaving Select and
                // coming back does not quietly drop a tier the user asked for.
                if tier == .silent { state.includeSilent = isOn }
            }
        )
    }

    /// The switch above the list, which is a stored answer rather than a derived one.
    ///
    /// Reading it off the selection the way a tier's checkbox does gets two things wrong: a
    /// Silent tier with nobody in it could never be switched on at all, and ticking the last
    /// Silent row by hand would flip a setting the wizard carries between screens without anybody
    /// having asked for it. So this reads `state.includeSilent` and writes the rows; the Silent
    /// checkbox writes `state.includeSilent` back, so using either control keeps both in step.
    private var includeSilent: Binding<Bool> {
        Binding(
            get: { state.includeSilent },
            set: { isOn in
                state.includeSilent = isOn
                let ids = rowIds(in: .silent)
                if isOn {
                    state.selectedIds.formUnion(ids)
                } else {
                    state.selectedIds.subtract(ids)
                }
            }
        )
    }

    private func rowIds(in tier: Tier) -> [String] {
        sections.first { $0.tier == tier }?.rows.map(\.id) ?? []
    }

    private func expansion(_ tier: Tier) -> Binding<Bool> {
        Binding(
            get: { expanded[tier] ?? tier.selectedByDefault },
            set: { expanded[tier] = $0 }
        )
    }

    private func groupPopover(_ id: String) -> Binding<Bool> {
        Binding(
            get: { openGroupId == id },
            set: { isOpen in openGroupId = isOpen ? id : nil }
        )
    }

    // MARK: - Loading

    /// Everything this screen draws, read in one pass off the main actor.
    ///
    /// The people carry a thumbnail each, the signals decode eight JSON arrays per row, and the
    /// grouping is a union-find over the whole address book. Run where the window is drawn that
    /// is a stall on every arrival; run here it is a background pass landing in one assignment.
    private struct Snapshot: Sendable {
        var people: [Person] = []
        var channels: [String: [Channel]] = [:]
        var signals: [String: LocalSignals] = [:]
        var groups: [String: PersonGroup] = [:]
        /// Asked here, with the rest of the reading, because it is a Keychain call.
        var lookupConfigured = false
        var failure: String?

        /// `proposing` re-runs the duplicate finder and replaces the standing proposals. Once
        /// per visit: the proposals are what the user's Keep together and Split answers are
        /// given against, and re-running the finder after every answer would be re-asking the
        /// question they just answered.
        init(store: Store, proposing: Bool) {
            lookupConfigured = LookupSettings.isConfigured()
            do {
                people = try store.allPeople()
                channels = try store.channelsByPerson(ids: people.map(\.id))
                signals = try store.signalsByPerson()
                if proposing {
                    let flat = people.flatMap { channels[$0.id] ?? [] }
                    try store.replaceProposedGroups(PersonGrouper.group(people: people, channels: flat))
                }
                groups = try store.groupsByPerson()
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func load(proposing: Bool) {
        loadTask?.cancel()
        let store = model.store
        loadTask = model.track {
            let snapshot = await Task.detached { Snapshot(store: store, proposing: proposing) }.value
            guard !Task.isCancelled else { return }
            people = snapshot.people
            channels = snapshot.channels
            signals = snapshot.signals
            groups = snapshot.groups
            lookupConfigured = snapshot.lookupConfigured
            errorMessage = snapshot.failure
            rebuild()
        }
    }

    // MARK: - Tiering

    /// Turns what was read into the rows on screen: duplicates folded into their primary, each
    /// row tiered, each tier sorted strongest tie first, and the search applied across all four.
    ///
    /// Pure and in memory — no query touches the database — because it runs on every keystroke
    /// and on every step of the stepper.
    private func rebuild() {
        let now = Date.now
        let peopleById = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var rowsByTier: [Tier: [Row]] = [:]

        for person in people {
            let group = groups[person.id]
            // A group is one row: only its primary is drawn, and the rest live behind the chip.
            if let group, group.primaryId != person.id { continue }

            let memberIds = group?.memberIds ?? [person.id]
            // Tiered against everything the group knows, because that is what research will run
            // against: a duplicate card holding the email is the reason the join was worth making.
            let memberChannels = memberIds.flatMap { channels[$0] ?? [] }
            let memberSignals = memberIds.compactMap { signals[$0] }.max(by: Self.weakerSignals)
            let tier = Tiering.tier(
                person: person,
                channels: memberChannels,
                signals: memberSignals,
                thresholds: state.thresholds,
                now: now
            )
            let others = memberIds.dropFirst().compactMap { peopleById[$0] }
            let row = Row(person: person, tier: tier, signals: memberSignals, group: group, others: Array(others))
            guard matches(row) else { continue }
            rowsByTier[tier, default: []].append(row)
        }

        sections = Tier.allCases.compactMap { tier in
            guard var rows = rowsByTier[tier], !rows.isEmpty else { return nil }
            rows.sort { Tiering.strengthFirst(($0.person, $0.signals), ($1.person, $1.signals)) }
            return TierSection(tier: tier, rows: rows)
        }

        applyDefaultsIfNeeded()
    }

    /// The first arrival ticks the tiers that ship ticked, plus Silent if the user asked for it
    /// on an earlier visit. Only over an empty selection, and only once: every later rebuild — a
    /// keystroke, a step of the stepper — has to leave the user's own answer alone.
    private func applyDefaultsIfNeeded() {
        guard !appliedDefaults, !people.isEmpty else { return }
        appliedDefaults = true
        guard state.selectedIds.isEmpty else { return }
        state.selectedIds = Set(
            sections
                .filter { $0.tier.selectedByDefault || (state.includeSilent && $0.tier == .silent) }
                .flatMap { $0.rows.map(\.id) }
        )
    }

    /// Which of two members' signals is the weaker tie, so `max(by:)` gives the stronger. A group
    /// is one human being: the card that was messaged is the one that says when they were.
    private static func weakerSignals(_ lhs: LocalSignals, _ rhs: LocalSignals) -> Bool {
        if lhs.interactions != rhs.interactions { return lhs.interactions < rhs.interactions }
        return (lhs.lastContact ?? .distantPast) < (rhs.lastContact ?? .distantPast)
    }

    // MARK: - Search

    /// Whether a row survives the search field, which searches across all four tiers — somebody
    /// looking for one name should not have to know which tier they landed in.
    ///
    /// The same test `Store.people(matchingNameOrDigits:)` applies, run over what has already
    /// been read rather than as a fresh query per keystroke, and widened to a group's other
    /// members: searching for the card that is hidden behind a chip has to find the row that
    /// stands for it.
    private func matches(_ row: Row) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        let members = [row.person] + row.others

        let digits = trimmed.filter(\.isNumber)
        let stripped = trimmed.filter { !$0.isWhitespace && $0 != "+" && $0 != "-" && $0 != "(" && $0 != ")" }
        if !digits.isEmpty, digits.count == stripped.count {
            return members.contains { member in
                (channels[member.id] ?? []).contains { $0.kind == .phone && $0.normalized.contains(digits) }
            }
        }

        return members.contains { member in
            member.displayName.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                || (member.organization ?? "").range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
