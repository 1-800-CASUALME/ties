import SwiftUI
import TiesCore

/// How much of each person the middle of the window shows (§2). Presentational only: all three
/// draw the same people, profiles and candidates, so search and the smart lists work the same
/// way whichever is chosen.
enum Density: String, CaseIterable {
    /// One line per person, for scanning a thousand of them by name.
    case compact
    /// A responsive grid of cards, each carrying the whole profile at a glance.
    case gallery
    /// One person at a time, full width, scrolled like a timeline.
    case discover

    var title: String {
        switch self {
        case .compact: "Compact"
        case .gallery: "Gallery"
        case .discover: "Discover"
        }
    }

    var symbol: String {
        switch self {
        case .compact: "list.bullet"
        case .gallery: "square.grid.2x2"
        case .discover: "rectangle.portrait.on.rectangle.portrait"
        }
    }
}

/// The app proper, once setup is done: lists on the left, people in the middle, one person on
/// the right.
///
/// It owns the tables every column reads — people, their profiles, the best candidate found for
/// each, what the Mac knows about them, and their channels — because the sidebar filters on some
/// of them and every density in the middle shows the rest. Anything that changes a person calls
/// back into `load()` rather than editing these copies, so one read is the whole truth on screen.
struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Held as the raw string the way `UserDefaults` holds it: a value written by an older or
    /// newer build falls back to the list rather than failing to decode.
    @AppStorage("mainDensity") private var storedDensity = Density.compact.rawValue
    private var density: Density { Density(rawValue: storedDensity) ?? .compact }

    @State private var sidebar: SidebarItem? = .all
    @State private var selectedId: String?
    @State private var people: [Person] = []
    @State private var profiles: [String: Profile] = [:]
    @State private var best: [String: Candidate] = [:]
    /// What the Mac knows about each person locally, which is what Reconnect is ranked on.
    @State private var signals: [String: LocalSignals] = [:]
    /// The Reconnect list, worked out with the rest of the load rather than per body pass.
    @State private var reconnect: [Person] = []
    /// Every person's phone numbers and addresses, so the four actions on a card are a lookup
    /// rather than a query. A grid of a hundred cards must not make three queries per card (§7).
    @State private var channels: [String: [Channel]] = [:]
    /// The in-flight read, so anything that changes a person can replace it rather than race it.
    @State private var loadTask: Task<Void, Never>?
    @State private var adding = false
    @State private var errorMessage: String?

    /// Presentation mode (§5): the feed alone on the display, with the sidebar, the list, the
    /// search field and the toolbar out of the way. ⌃⌘F puts the window into it and takes it
    /// back out; Escape only takes it out.
    @State private var presenting = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(selection: $sidebar)
        } content: {
            PeopleListView(
                people: listed,
                profiles: profiles,
                best: best,
                channels: channels,
                signals: signals,
                reconnect: reconnect,
                density: density,
                selectedId: $selectedId,
                onAdd: { adding = true }
            )
            // A grid of 260-360pt cards needs more than a list of names does, so the column the
            // dashboard lives in stops being a sidebar-width list when it stops being one.
            .navigationSplitViewColumnWidth(
                min: density == .compact ? 280 : 560,
                ideal: density == .compact ? 340 : 900
            )
            .navigationTitle(title)
            .navigationSubtitle("\(listed.count) people")
            .toolbar { reviewAllToolbarItem }
        } detail: {
            if presenting {
                feed
            } else {
                detail
            }
        }
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) { embedderBanner }
        // A banner that pushes the window's contents up is movement, so with Reduce Motion on
        // it arrives without any, as everywhere else that animates on this setting.
        .animation(reduceMotion ? nil : .snappy, value: model.embedderDegraded)
        .toolbar {
            ToolbarItem {
                densityPicker
            }
        }
        .toolbar(presenting ? .hidden : .automatic, for: .windowToolbar)
        .onExitCommand { if presenting { togglePresentation() } }
        .onAppear(perform: load)
        .onChange(of: selectedId) { _, id in model.selectedPersonId = id }
        .onChange(of: model.newPersonRequest) { adding = true }
        .onChange(of: model.presentationRequest) { togglePresentation() }
        .sheet(isPresented: $adding) {
            PersonEditView(person: nil) { newPerson in
                load()
                selectedId = newPerson
            }
        }
        .overlay(alignment: .top) {
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.top, 8)
            }
        }
        .overlay { reviewAllDeck }
    }

    // MARK: - When the embeddings aren't there

    /// One line along the bottom of the window when the on-device model couldn't be loaded and
    /// `AppModel.warmEmbedder` fell back to the hash embedder.
    ///
    /// Said once, quietly, and not said at all on the Macs where it doesn't apply: search still
    /// works, so this is a change in what it can do rather than a failure to report. It goes out
    /// of the way in presentation mode along with the rest of the chrome.
    @ViewBuilder
    private var embedderBanner: some View {
        if model.embedderDegraded, !presenting {
            Label(
                "On-device embeddings aren't available on this Mac, so search is keyword-only for now.",
                systemImage: "magnifyingglass"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
            .transition(.opacity)
        }
    }

    // MARK: - Density and presentation

    /// Icons only: the three shapes are what the control is about, and three words would be a
    /// sentence where a segment will do. Every segment keeps its name for VoiceOver and the
    /// tooltip.
    private var densityPicker: some View {
        Picker("Density", selection: densitySelection) {
            ForEach(Density.allCases, id: \.self) { option in
                Image(systemName: option.symbol)
                    .help(option.title)
                    .accessibilityLabel(option.title)
                    .tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel("How people are shown")
        .accessibilityValue(density.title)
    }

    private var densitySelection: Binding<Density> {
        Binding(get: { density }, set: { storedDensity = $0.rawValue })
    }

    /// The feed, built from this window's own tables. Presentation mode has no search field to
    /// ask a question in, so it opens on Reconnect and what the scans have just written up.
    private var feed: some View {
        FeedView(
            people: listed,
            profiles: profiles,
            best: best,
            channels: channels,
            signals: signals,
            reconnect: reconnect,
            askResults: [],
            narrowedByQuery: false,
            selectedId: $selectedId
        )
    }

    /// In and out of presentation. The column visibility goes with it rather than being left to
    /// the user to put back: the way out of a mode has to be the same gesture as the way in.
    private func togglePresentation() {
        presenting.toggle()
        columnVisibility = presenting ? .detailOnly : .all
    }

    // MARK: - Columns

    @ViewBuilder
    private var detail: some View {
        if let person = selectedPerson {
            PersonDetailView(person: person, onChanged: load)
                // A different person is a different screen's worth of state — note, profile,
                // an in-flight refresh — not the same screen with new values in it.
                .id(person.id)
        } else if people.isEmpty {
            // Nobody in the database at all, which is what skipping setup leaves behind. The
            // way back into setup belongs here, where the emptiness is.
            ContentUnavailableView {
                Label("Nobody here yet", systemImage: "person.2")
            } description: {
                Text("Setup imports your contacts and researches the people you pick. You can also add someone by hand.")
            } actions: {
                Button("Set up Ties…", action: startSetup)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        } else {
            ContentUnavailableView("Select a person", systemImage: "person.crop.circle")
        }
    }

    /// Back into the wizard, from the beginning: there is nothing in the database for it to
    /// resume alongside.
    ///
    /// `.welcome` rather than `nil`, which is the same first screen but leaves the way out:
    /// there is an app behind this wizard to go back to, and `WizardWindow` takes a set
    /// resume step as its cue to offer Cancel.
    private func startSetup() {
        model.resumeWizardStep = .welcome
        model.hasCompletedSetup = false
    }

    private var selectedPerson: Person? {
        guard let selectedId else { return nil }
        return people.first { $0.id == selectedId }
    }

    private var title: String {
        switch sidebar ?? .all {
        case .all: "All"
        case .researched: "Researched"
        case .unsure: "Unsure"
        case .manual: "Manual"
        case .reconnect: "Reconnect"
        case .smartList(let id): smartList(id)?.name ?? "Smart list"
        }
    }

    private func smartList(_ id: String) -> SmartList? {
        model.smartLists.first { $0.id == id }
    }

    /// The people the chosen list is about. "Unsure" is the one worth spelling out: it means the
    /// research found someone but wasn't sure enough to settle on them, which is exactly the set
    /// the candidate picker exists for — not everyone who hasn't been researched at all.
    private var listed: [Person] {
        switch sidebar ?? .all {
        case .all:
            people
        case .researched:
            people.filter { profiles[$0.id] != nil }
        case .unsure:
            people.filter { best[$0.id]?.status == .pending }
        case .manual:
            people.filter { $0.source == .manual }
        case .reconnect:
            reconnect
        case .smartList(let id):
            members(of: id)
        }
    }

    /// The people in one smart list, in the order the provider grouped them. Ids it named that
    /// have since been deleted simply drop out.
    private func members(of id: String) -> [Person] {
        guard let list = smartList(id) else { return [] }
        let byId = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return list.personIds.compactMap { byId[$0] }
    }

    // MARK: - Loading

    /// The five tables this window draws, plus the Reconnect order, read in one pass off the
    /// main actor.
    ///
    /// `allPeople()` carries a thumbnail per row and `signalsByPerson()` decodes eight JSON
    /// arrays per row; at a few thousand contacts that is long enough to be felt if it happens
    /// where the window is drawn. Reconnect is worked out here as well rather than in a computed
    /// property, which SwiftUI would re-evaluate on every pass over the body.
    private struct Snapshot: Sendable {
        var people: [Person] = []
        var profiles: [String: Profile] = [:]
        var best: [String: Candidate] = [:]
        var signals: [String: LocalSignals] = [:]
        var channels: [String: [Channel]] = [:]
        var reconnect: [Person] = []
        var failure: String?

        init(store: Store) {
            do {
                people = try store.allPeople()
                profiles = try store.profilesByPerson()
                best = try store.bestCandidatesByPerson()
                signals = try store.signalsByPerson()
                // One query for everyone's numbers and addresses, grouped by person — the cards
                // act on them, and a card that fetched its own would turn a screen of a grid
                // into a hundred reads (§7).
                channels = try store.channelsByPerson(ids: people.map(\.id))
                reconnect = Self.reconnect(people: people, profiles: profiles, signals: signals)
            } catch {
                failure = error.localizedDescription
            }
        }

        /// People worth getting back to: someone the research wrote up, last talked to more than
        /// three months ago, strongest relationship first (§4.5). Somebody with no signals at
        /// all isn't here — nothing on this Mac says the two of you have ever talked, so nothing
        /// says you have stopped.
        private static func reconnect(
            people: [Person],
            profiles: [String: Profile],
            signals: [String: LocalSignals]
        ) -> [Person] {
            let cutoff = Date.now.addingTimeInterval(-90 * 24 * 60 * 60)
            return people
                .filter { person in
                    guard profiles[person.id] != nil, let last = signals[person.id]?.lastContact else { return false }
                    return last < cutoff
                }
                .sorted { lhs, rhs in
                    let left = signals[lhs.id]?.interactions ?? 0
                    let right = signals[rhs.id]?.interactions ?? 0
                    // Equal strength falls back to the name, so the list doesn't reshuffle
                    // itself between reloads.
                    return left == right ? lhs.displayName < rhs.displayName : left > right
                }
        }
    }

    /// Re-reads everything, in the background. A read already in flight is dropped: whatever
    /// asked for this one — an edit, a new person, a finished refresh — has moved the store on
    /// since it started.
    private func load() {
        loadTask?.cancel()
        let store = model.store
        loadTask = model.track {
            let snapshot = await Task.detached { Snapshot(store: store) }.value
            guard !Task.isCancelled else { return }
            people = snapshot.people
            profiles = snapshot.profiles
            best = snapshot.best
            signals = snapshot.signals
            channels = snapshot.channels
            reconnect = snapshot.reconnect
            errorMessage = snapshot.failure
            model.loadSmartLists()
            if let selectedId, !people.contains(where: { $0.id == selectedId }) {
                self.selectedId = nil
            }
        }
    }

    // MARK: - Review all

    /// The people the deck is asking about, in deck order. Non-nil while it is up.
    @State private var reviewDeckIds: [String]?

    /// The same deck setup uses, over the Unsure list (triage design §6): the whole pile of
    /// doubtful people a card at a time instead of one sheet opening per person. Only on that
    /// list, because it is the only one where every row is a question.
    @ToolbarContentBuilder
    private var reviewAllToolbarItem: some ToolbarContent {
        if sidebar == .unsure, !listed.isEmpty {
            ToolbarItem {
                Button(action: openReviewAll) {
                    Label("Review all", systemImage: "rectangle.stack")
                }
                .help("Go through them one card at a time")
            }
        }
    }

    @ViewBuilder
    private var reviewAllDeck: some View {
        if let reviewDeckIds {
            ZStack {
                Rectangle()
                    .fill(.regularMaterial)
                    .ignoresSafeArea()
                CardDeck(personIds: reviewDeckIds) {
                    self.reviewDeckIds = nil
                    load()
                }
            }
            .transition(.opacity)
        }
    }

    /// Orders the list into a deck. The candidates behind each row are a query per person, so
    /// they are read off the main actor even though the click that asked for them was a click.
    private func openReviewAll() {
        let ids = listed.map(\.id)
        let store = model.store
        model.track {
            let ordered = await Task.detached { () -> [String] in
                var found: [Person] = []
                var candidates: [String: [Candidate]] = [:]
                for id in ids {
                    guard let person = try? store.person(id: id) else { continue }
                    found.append(person)
                    candidates[id] = (try? store.candidates(personId: id)) ?? []
                }
                return DeckOrder.order(found, candidates: candidates)
            }.value
            // Nobody left with a question in them — the rows were settled between the last load
            // and this click. An overlay onto "Nothing to review" is worse than no overlay.
            guard !Task.isCancelled, !ordered.isEmpty else { return }
            withAnimation(.snappy) { reviewDeckIds = ordered }
        }
    }
}
