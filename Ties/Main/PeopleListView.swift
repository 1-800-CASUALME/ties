import SwiftUI
import TiesCore

/// The middle column, and the one search field the whole app has.
///
/// The same field does two jobs. Typing narrows the contact list as you go — name, company, or
/// phone digits — which is what a search box in a contacts app is expected to do. Pressing
/// Return, or opening with `?`, turns the same text into a "who do I know that can help with
/// this" question and replaces the list with ranked answers. Clearing the field (or pressing
/// Escape, which clears it) puts the contact list back.
///
/// The density lives here rather than a column further out, for the same reason: the list, the
/// gallery and the feed are three ways of drawing one set of people, and the field that narrows
/// them — and the question that ranks them — has to be the same one whichever is on screen (§2).
struct PeopleListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let people: [Person]
    let profiles: [String: Profile]
    let best: [String: Candidate]
    /// Everyone's numbers and addresses, read once by the window: what the four actions on a
    /// card and on a row act on.
    let channels: [String: [Channel]]
    /// What this Mac knows about each person, which is where the last-contact stamps come from.
    let signals: [String: LocalSignals]
    /// The Reconnect order the window already worked out, which the feed opens with.
    let reconnect: [Person]
    let density: Density
    @Binding var selectedId: String?
    let onAdd: () -> Void

    @State private var query = ""
    /// The people the gallery and the feed draw. `ContactListView` narrows the compact list
    /// itself, because it owns the query; the other two densities are handed their people, so
    /// the same narrowing happens here for them — through the same store call, so a phone
    /// number typed into the field finds the same person whichever density is on screen.
    @State private var narrowed: [Person] = []
    /// Set by Return, cleared by editing or clearing the field. Together with a leading `?` it
    /// is what puts the column into ask mode.
    @State private var submitted = false
    @State private var results: [SearchResult] = []
    @State private var searching = false
    /// The in-flight `ask`, held so each new query can cancel the last rather than racing it.
    @State private var askTask: Task<Void, Never>?
    /// Bumped by every query. A run that comes back to find the number has moved on is a run
    /// nobody is waiting for any more, and must not touch the results or the spinner —
    /// cancellation alone doesn't cover it, because a run that has already finished its `ask`
    /// can't be cancelled out of writing what it found.
    @State private var askGeneration = 0
    /// The provider's expansion of the current question (§7.3): the words a matching profile
    /// would actually use. Shown as chips under the field, and removable — a term the user
    /// takes off is a term the next search doesn't look for.
    @State private var expansion: [String] = []
    /// The exact question `expansion` was produced for, so pressing Return on text that has
    /// just been expanded doesn't ask the provider the same thing twice.
    @State private var expandedQuery: String?
    @State private var errorMessage: String?

    private enum Mode {
        case filter, ask
    }

    private var mode: Mode {
        query.hasPrefix("?") || submitted ? .ask : .filter
    }

    var body: some View {
        Group {
            switch density {
            case .compact:
                switch mode {
                case .filter: filterList
                case .ask: askList
                }
            case .gallery:
                // An answer is a ranking, with a reason per person and a bar saying how far
                // ahead the top one is — none of which a grid of cards has anywhere to put. So
                // asking looks the same in both list densities, and the gallery comes back when
                // the field is cleared.
                switch mode {
                case .filter: gallery
                case .ask: askList
                }
            case .discover:
                feed
            }
        }
        // An answer arriving used to move one list; it now moves the gallery and the feed as
        // well, so it honours Reduce Motion like everything else the dashboard animates (§6).
        .animation(reduceMotion ? nil : .snappy, value: results)
        .searchable(text: $query, placement: .toolbar, prompt: "Search or ask…")
        .onSubmit(of: .search) { runAsk(debounced: false) }
        .onChange(of: query) { _, text in queryChanged(text) }
        .onChange(of: people.map(\.id), initial: true) { narrow() }
        .onChange(of: density) { narrow() }
        .safeAreaInset(edge: .top) { expansionChips }
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    // MARK: - Expansion chips

    /// The expansion terms under the search field. Taking one off searches again without it —
    /// with the terms that are left, and without asking the provider a second time: the user
    /// has just told us what they think of its answer.
    @ViewBuilder
    private var expansionChips: some View {
        if mode == .ask, !expansion.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Words the AI added to your question")
                    ForEach(expansion, id: \.self) { term in
                        chip(term)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .background(.bar)
            .animation(.snappy, value: expansion)
        }
    }

    private func chip(_ term: String) -> some View {
        HStack(spacing: 4) {
            Text(term)
                .lineLimit(1)
            Button {
                remove(term)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .help("Search without \(term)")
            .accessibilityLabel("Remove \(term)")
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
    }

    private func remove(_ term: String) {
        expansion.removeAll { $0 == term }
        runAsk(debounced: false, expand: false)
    }

    // MARK: - Filter mode

    private var filterList: some View {
        ContactListView(
            people: people,
            query: $query,
            activeId: $selectedId,
            subtitle: subtitle
        ) { person in
            RowTrailing(
                person: person,
                channels: channels[person.id] ?? [],
                candidate: best[person.id],
                lastContact: signals[person.id]?.lastContact
            )
        }
    }

    private var gallery: some View {
        GalleryView(
            people: narrowed,
            profiles: profiles,
            best: best,
            channels: channels,
            signals: signals,
            selectedId: $selectedId
        )
    }

    private var feed: some View {
        FeedView(
            people: narrowed,
            profiles: profiles,
            best: best,
            channels: channels,
            signals: signals,
            reconnect: reconnect,
            askResults: results.map(\.personId),
            narrowedByQuery: filtering,
            selectedId: $selectedId
        )
    }

    /// Whether the field holds plain filter text. It is what makes `narrowed` a narrowing rather
    /// than a copy of everyone, and what tells the feed that having matched the field is itself a
    /// reason to show someone — otherwise a typed name empties a feed whose four bands the person
    /// happens not to be in.
    private var filtering: Bool {
        mode == .filter && !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Works out the people the gallery and the feed show: everyone when the field is empty,
    /// otherwise the store's own matches — it is the only thing that can match phone digits —
    /// narrowed to `people` and kept in the order they were given in. The same one query per
    /// keystroke `ContactListView` makes, and only when a density that needs it is on screen.
    ///
    /// A question (a leading `?`, or Return) is not a filter: the feed ranks by the answer
    /// instead, and narrowing to the words of the question first would throw most of it away.
    private func narrow() {
        guard density != .compact else { return }
        guard filtering else {
            narrowed = people
            return
        }
        let text = query.trimmingCharacters(in: .whitespaces)
        let matches = (try? model.store.people(matchingNameOrDigits: text)) ?? []
        let ids = Set(matches.map(\.id))
        narrowed = people.filter { ids.contains($0.id) }
    }

    /// What the research thinks this person does, falling back to whatever Contacts said.
    private func subtitle(_ person: Person) -> String? {
        let occupation = profiles[person.id]?.facts.occupation
        if let occupation, !occupation.isEmpty { return occupation }
        return person.jobTitle ?? person.organization
    }

    // MARK: - Ask mode

    @ViewBuilder
    private var askList: some View {
        if let errorMessage {
            ContentUnavailableView {
                Label("Search failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            }
        } else if results.isEmpty && !searching {
            ContentUnavailableView.search
        } else {
            List(selection: $selectedId) {
                ForEach(results, id: \.personId) { result in
                    askRow(result)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    private func askRow(_ result: SearchResult) -> some View {
        let person = people.first { $0.id == result.personId }

        return HStack(spacing: 10) {
            AvatarView(data: person?.thumbnail, name: person?.displayName ?? "?", size: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(person?.displayName ?? result.personId)
                    .font(.body)
                if !result.why.isEmpty {
                    Text(highlighted(result.why))
                        .font(.caption)
                        .lineLimit(2)
                }
                ProgressView(value: share(of: result.score))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .frame(height: 2)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// A result's score as a fraction of the best one in this answer. Reciprocal rank fusion
    /// produces small absolute numbers (around 1/60 per list a person appears in) that mean
    /// nothing on their own, so the bar compares within the answer rather than to any scale.
    private func share(of score: Double) -> Double {
        guard let top = results.map(\.score).max(), top > 0 else { return 0 }
        return min(max(score / top, 0), 1)
    }

    /// The `why` line with the words the user actually searched for picked out, so it is
    /// obvious at a glance which part of the profile earned the match.
    private func highlighted(_ why: String) -> AttributedString {
        var attributed = AttributedString(why)
        for token in tokens {
            var cursor = attributed.startIndex
            while cursor < attributed.endIndex,
                  let range = attributed[cursor..<attributed.endIndex].range(of: token, options: .caseInsensitive) {
                attributed[range].font = .caption.bold()
                attributed[range].foregroundColor = .accentColor
                cursor = range.upperBound
            }
        }
        return attributed
    }

    /// Words from the query worth highlighting: the short connective ones match everywhere and
    /// would turn the whole line blue.
    private var tokens: [String] {
        var text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("?") { text.removeFirst() }
        return text
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            .filter { $0.count >= 3 && !Self.stopWords.contains($0.lowercased()) }
    }

    private static let stopWords: Set<String> = [
        "who", "can", "help", "with", "the", "and", "for", "that", "someone", "know", "does",
    ]

    // MARK: - Running the query

    private func queryChanged(_ text: String) {
        if text.hasPrefix("?") {
            narrow()
            runAsk(debounced: true)
            return
        }
        // Back to filtering: drop the answer and the run that was producing it.
        askTask?.cancel()
        askTask = nil
        askGeneration += 1
        searching = false
        submitted = false
        results = []
        expansion = []
        expandedQuery = nil
        errorMessage = nil
        narrow()
    }

    /// Answers the current query. Typing past a `?` waits out a pause first — every keystroke
    /// would otherwise start a fused keyword-and-embedding search over the whole store, and the
    /// answer to half a word is worth nothing. Return means the user has finished typing and
    /// runs immediately.
    ///
    /// `expand` is false for the one case that must not ask the provider again: a chip the user
    /// removed. Everything else is a new question, and gets a new expansion.
    private func runAsk(debounced: Bool, expand: Bool = true) {
        askTask?.cancel()
        askGeneration += 1
        let generation = askGeneration

        var trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("?") { trimmed.removeFirst() }
        let text = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            askTask = nil
            searching = false
            results = []
            expansion = []
            expandedQuery = nil
            errorMessage = nil
            return
        }

        submitted = true
        searching = true
        errorMessage = nil
        // Return turns a filter into a question without the text changing, so the feed's people
        // have to widen back out to everyone before the answer reorders them.
        narrow()
        let search = model.search
        // Return on text that has already been expanded — which is what pressing it after
        // typing past a `?` does — searches again rather than paying for the same expansion a
        // second time.
        let alreadyExpanded = text == expandedQuery
        let expander = (expand && !alreadyExpanded) ? try? model.makeExpander() : nil
        // The old chips stay up until the new ones arrive: clearing them here made the strip
        // flash empty on every keystroke of a question that is still being typed.
        if expander == nil, expand, !alreadyExpanded {
            expansion = []
            expandedQuery = nil
        }
        askTask = model.track {
            if debounced {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, generation == askGeneration else { return }
            }
            // The expander races its own two-second clock inside `TiesCore` and returns no
            // terms rather than throwing, so a slow or missing provider costs the answer
            // nothing but those two seconds.
            if let expander {
                let terms = (try? await expander.expand(text)) ?? []
                guard !Task.isCancelled, generation == askGeneration else { return }
                expansion = terms
                expandedQuery = text
            }
            do {
                let hits = try await search.ask(text, limit: 50, terms: expansion)
                guard !Task.isCancelled, generation == askGeneration else { return }
                results = hits
                errorMessage = nil
            } catch {
                guard !Task.isCancelled, generation == askGeneration else { return }
                results = []
                errorMessage = error.localizedDescription
            }
            // Only the newest run owns the spinner; an older one turning it off would hide a
            // search that is still going.
            if generation == askGeneration { searching = false }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Button(action: onAdd) {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("New Person")
            .accessibilityLabel("New Person")

            Spacer()

            if searching {
                ProgressView()
                    .controlSize(.small)
            } else if mode == .ask, !results.isEmpty {
                Text("\(results.count) matches")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

/// The right-hand end of a compact row: how sure the match was, when you last talked, and — with
/// the pointer on the row — the same four actions the cards carry (§3).
///
/// The actions take the stamp's place rather than sitting next to it, because the compact column
/// is a list of names and there is only so much room on the right of one. Both sit in the same
/// stack, so the row doesn't reflow as the pointer crosses it; they cross-fade, and with Reduce
/// Motion on they simply swap.
private struct RowTrailing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let person: Person
    let channels: [Channel]
    let candidate: Candidate?
    let lastContact: Date?

    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .trailing) {
            HStack(spacing: 8) {
                if let candidate {
                    ConfidencePill(score: candidate.score, status: candidate.status)
                }
                RelativeStamp(date: lastContact)
            }
            .opacity(hovering ? 0 : 1)

            CardActions(person: person, channels: channels)
                .controlSize(.small)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .snappy(duration: 0.12), value: hovering)
        .onHover { hovering = $0 }
    }
}
