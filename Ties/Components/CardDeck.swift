import SwiftUI
import TiesCore

/// The order the deck asks its questions in (triage design §6): by how much the answer is worth.
///
/// People with two candidates scoring close together come first — that is the ambiguity the user
/// is uniquely able to resolve and the scorer never will — and a person with one lone, weak
/// candidate comes last, because "is this them or nobody?" is the cheapest question in the pile.
/// Anybody the scorer already settled on is not in the deck at all.
enum DeckOrder {
    /// The person ids worth putting in a deck, in the order to ask about them.
    ///
    /// People with no candidate still pending, and people with one already accepted, are dropped:
    /// there is no question left to ask about either. The ordering is total — margin, then the
    /// top score, then the name, then the id — so the same deck built twice asks in the same
    /// order rather than reshuffling itself between openings.
    static func order(_ people: [Person], candidates: [String: [Candidate]]) -> [String] {
        struct Entry {
            var person: Person
            /// The gap between the best two pending candidates. `nil` when there is only one,
            /// which is what sends that person to the back.
            var margin: Double?
            var top: Double
        }

        var entries: [Entry] = []
        for person in people {
            let all = candidates[person.id] ?? []
            guard !all.contains(where: { $0.status == .accepted }) else { continue }
            let pending = all.filter { $0.status == .pending }.sorted { $0.score > $1.score }
            guard let best = pending.first else { continue }
            let margin = pending.count >= 2 ? best.score - pending[1].score : nil
            entries.append(Entry(person: person, margin: margin, top: best.score))
        }

        return entries.sorted { lhs, rhs in
            switch (lhs.margin, rhs.margin) {
            case (nil, .some): return false
            case (.some, nil): return true
            case let (left?, right?) where left != right: return left < right
            default: break
            }
            // Same kind of question, so the stronger candidate first: a yes is quicker to give
            // than a no, and a lone weak candidate is the very last thing worth asking about.
            if lhs.top != rhs.top { return lhs.top > rhs.top }
            let byName = lhs.person.displayName.localizedStandardCompare(rhs.person.displayName)
            if byName != .orderedSame { return byName == .orderedAscending }
            return lhs.person.id < rhs.person.id
        }
        .map(\.person.id)
    }
}

/// One card at a time, filling the screen, answered with the two halves of the keyboard: **left
/// is not them, right is them** (triage design §6).
///
/// It is a presentation of the store calls `CandidatePickerSheet` already makes — every answer is
/// written through `Store.setCandidateStatus` the moment it is given — so the deck can be walked
/// away from half way and nothing is lost. `⌘Z` undoes the last ten, which is what makes a deck
/// trustworthy: a swipe that went the wrong way is the one thing that makes people stop using one.
struct CardDeck: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// People in deck order (the caller sorts, with `DeckOrder`: close margins first, lone weak
    /// candidates last). Every answer writes through `Store.setCandidateStatus` immediately;
    /// `onFinish` fires when the deck is empty or dismissed.
    init(personIds: [String], onFinish: @escaping () -> Void) {
        self.personIds = personIds
        self.onFinish = onFinish
    }

    private let personIds: [String]
    private let onFinish: () -> Void

    /// How many answers can be taken back. Ten is the design's number: far enough to cover the
    /// run of cards somebody answered too fast, short enough that the stack is not a history.
    private static let undoLimit = 10

    /// One answer, with everything needed to put the store and the deck back as they were.
    ///
    /// The statuses are every one of the person's candidates, not only the one that was answered:
    /// accepting rewrites every sibling to `rejected`, so undoing an accept has to restore each
    /// of them to what it actually was — `auto` for the one the scorer had picked, `pending` for
    /// the rest — rather than leaving them all rejected.
    private struct Answer {
        var personId: String
        var candidateId: String
        var previousStatuses: [String: Candidate.Status]
        /// The deck as it stood, so an undo after a skip comes back to the right card.
        var queue: [String]
        var answered: Int
    }

    @State private var people: [String: Person] = [:]
    /// Every candidate per person, best score first, with the statuses kept in step with the
    /// store as answers are written.
    @State private var candidates: [String: [Candidate]] = [:]
    @State private var evidence: [String: [Evidence]] = [:]
    @State private var judgements: [String: Judgement] = [:]
    /// The people still to ask about; the one being asked about is the first of them.
    @State private var queue: [String] = []
    @State private var answered = 0
    @State private var total = 0
    @State private var undoStack: [Answer] = []
    @State private var loaded = false
    /// The in-flight read, so leaving the deck stops waiting on it.
    @State private var loadTask: Task<Void, Never>?
    @State private var errorMessage: String?
    /// The card's own width, for deciding which half of it was clicked.
    @State private var cardWidth: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            top

            if let personId = queue.first, let person = people[personId] {
                card(person: person, candidate: currentCandidate)
                    .id(personId + (currentCandidate?.id ?? ""))
                    .transition(swap)
            } else {
                done
            }

            bottom
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(phases: .down, action: key)
        .onAppear {
            load()
            focused = true
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    /// The card swap. Reduce Motion turns the push into a cross-fade: the point of the animation
    /// is that one card replaced another, and an opacity change says that without moving anything
    /// across the screen.
    private var swap: AnyTransition {
        reduceMotion ? .opacity : .push(from: .trailing)
    }

    // MARK: - Chrome

    /// How far through the deck this is, and the way out of it.
    private var top: some View {
        HStack {
            if total > 0 {
                // `answered + 1` is the card being looked at, and it stops at the last one so a
                // finished deck reads "48 of 48" rather than counting past the end.
                Text("\(min(answered + 1, total)) of \(total)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Card \(min(answered + 1, total)) of \(total)")
            }

            Spacer()

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()

            Button(action: onFinish) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.borderless)
            .imageScale(.large)
            .accessibilityLabel("Close the deck")
            .help("Close (Escape)")
        }
    }

    /// The three answers as buttons as well as keys. The keyboard is the fast way through a deck,
    /// but an answer that can only be given by pressing an arrow is an answer some people cannot
    /// give at all.
    private var bottom: some View {
        HStack(spacing: 12) {
            Group {
                Button {
                    answer(.reject)
                } label: {
                    Label("Not them", systemImage: "arrow.left")
                }
                .help("Not them (←)")

                Button {
                    answer(.skip)
                } label: {
                    Label("Skip", systemImage: "arrow.down")
                }
                // There is no end to send the last card to.
                .disabled(queue.count < 2)
                .help("Ask me again at the end (Space)")

                Button {
                    answer(.accept)
                } label: {
                    Label("That's them", systemImage: "arrow.right")
                }
                .buttonStyle(.borderedProminent)
                .help("That's them (→)")
            }
            .disabled(queue.isEmpty)

            Spacer()

            Button {
                undo()
            } label: {
                Label("Undo", systemImage: "arrow.uturn.backward")
            }
            .disabled(undoStack.isEmpty)
            .help("Undo the last answer (⌘Z)")
        }
        .controlSize(.large)
        .padding(.top, 16)
    }

    /// Nothing left to ask about, or nothing read yet.
    ///
    /// A finished deck stays up rather than closing itself, because the last answer is exactly
    /// the one somebody wants back: dismissing on the final card would take ⌘Z away at the
    /// moment it is most likely to be reached for.
    @ViewBuilder
    private var done: some View {
        if loaded {
            ContentUnavailableView {
                Label(total == 0 ? "Nothing to review" : "All done", systemImage: "checkmark.circle")
            } description: {
                Text(total == 0 ? "Nobody here needs a decision." : "Every card has an answer. ⌘Z takes the last one back.")
            } actions: {
                Button("Done", action: onFinish)
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxHeight: .infinity)
        } else {
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - The card

    /// Who is being asked about on the left, the identity the research turned up on the right.
    /// Clicking the left half is "not them", the right half "that's them" — the same answer the
    /// arrow keys give, in the same direction.
    private func card(person: Person, candidate: Candidate?) -> some View {
        HStack(alignment: .top, spacing: 28) {
            personSide(person)
            Divider()
            candidateSide(person: person, candidate: candidate)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
        .onTapGesture(coordinateSpace: .local) { point in
            guard cardWidth > 0 else { return }
            answer(point.x < cardWidth / 2 ? .reject : .accept)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "That's them") { answer(.accept) }
        .accessibilityAction(named: "Not them") { answer(.reject) }
        .accessibilityAction(named: "Skip") { answer(.skip) }
    }

    /// The person on the card: the one being asked about, drawn big enough to recognise.
    private func personSide(_ person: Person) -> some View {
        VStack(spacing: 10) {
            AvatarView(data: person.thumbnail, name: person.displayName, size: 96)
            Text(person.displayName)
                .font(.title3.weight(.medium))
                .multilineTextAlignment(.center)
            if let organization = person.organization, !organization.isEmpty {
                Text(organization)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Text("Is this them?")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(width: 200)
    }

    /// The identity to judge: picture, name, what they do, where, how sure the research is, the
    /// evidence behind it — conflicts first — and the provider's opinion if it had one.
    @ViewBuilder
    private func candidateSide(person: Person, candidate: Candidate?) -> some View {
        if let candidate {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    remoteAvatar(candidate, fallbackName: person.displayName)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(candidate.displayName ?? person.displayName)
                            .font(.title2.weight(.semibold))
                            .lineLimit(2)
                        if let headline = candidate.headline, !headline.isEmpty {
                            Text(headline)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                        if !place(candidate).isEmpty {
                            Text(place(candidate))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    ConfidencePill(score: candidate.score, status: candidate.status)
                    if let judgement = judgements[person.id], judgement.candidateId == candidate.id {
                        SparkleChip(reason: judgement.reason)
                    }
                    Spacer(minLength: 0)
                }

                let items = evidence[candidate.id] ?? []
                if !items.isEmpty {
                    // Four is what fits and what matters: the chips are sorted conflicts first,
                    // so the reasons this might be the wrong person are never the ones cut.
                    HStack(spacing: 6) {
                        ForEach(items.prefix(4)) { item in
                            EvidenceChip(evidence: item)
                        }
                    }
                }

                if let url = URL(string: candidate.primaryURL) {
                    Link(destination: url) {
                        Label("Open profile", systemImage: "arrow.up.right.square")
                    }
                    .help(candidate.primaryURL)
                }

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // Every candidate for this person has been turned down: the card is the question
            // "and nobody?", which the next key press answers either way.
            ContentUnavailableView(
                "Nothing left for \(person.displayName)",
                systemImage: "person.crop.circle.badge.questionmark",
                description: Text("Every match found for them has been turned down.")
            )
            .frame(maxWidth: .infinity)
        }
    }

    /// The remote picture, falling back to the same initials placeholder the contact list draws
    /// while it loads — or for good if it never does.
    @ViewBuilder
    private func remoteAvatar(_ candidate: Candidate, fallbackName: String) -> some View {
        let placeholder = AvatarView(data: nil, name: candidate.displayName ?? fallbackName, size: 88)
        if let url = candidate.avatarURL.flatMap({ URL(string: $0) }) {
            AsyncImage(url: url) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                placeholder
            }
            .frame(width: 88, height: 88)
            .clipShape(.circle)
            .accessibilityHidden(true)
        } else {
            placeholder
        }
    }

    /// Company and location on one line, whichever of them the candidate actually has.
    private func place(_ candidate: Candidate) -> String {
        [candidate.company, candidate.location]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: - Answering

    private enum Move {
        case accept, reject, skip
    }

    /// The pending candidate on show: always the best-scoring one still undecided, so turning one
    /// down brings up the next by itself.
    private var currentCandidate: Candidate? {
        guard let personId = queue.first else { return nil }
        return (candidates[personId] ?? []).first { $0.status == .pending }
    }

    /// Handles a key. The keyboard is the deck: left is not them, right is them, down or space
    /// puts the card back at the end, ⌘Z takes an answer back, Escape leaves.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers.contains(.command) {
            // ⇧⌘Z is redo everywhere else on this Mac; there is no redo here, so it is left alone
            // rather than quietly meaning undo again.
            guard press.characters.lowercased() == "z", !press.modifiers.contains(.shift) else { return .ignored }
            undo()
            return .handled
        }
        switch press.key {
        case .leftArrow:
            answer(.reject)
        case .rightArrow:
            answer(.accept)
        case .downArrow, .space:
            answer(.skip)
        case .escape:
            onFinish()
        default:
            return .ignored
        }
        return .handled
    }

    /// One answer, written to the store as it is given.
    ///
    /// A skip writes nothing — it is not an answer, it is asking to be asked later — so it is not
    /// on the undo stack either; pressing space again brings the card back around.
    private func answer(_ move: Move) {
        // A button click moves focus to the button, and the arrows would stop working from there.
        focused = true
        guard let personId = queue.first else { return }

        guard move != .skip else {
            guard queue.count > 1 else { return }
            withAnimation(.snappy) {
                queue.append(queue.removeFirst())
            }
            return
        }

        guard let candidate = currentCandidate else {
            // Nothing left to decide about this person; the card is only asking to move on.
            withAnimation(.snappy) { advance() }
            return
        }

        let siblings = candidates[personId] ?? []
        let previous = Dictionary(siblings.map { ($0.id, $0.status) }, uniquingKeysWith: { first, _ in first })
        let status: Candidate.Status = move == .accept ? .accepted : .rejected
        do {
            try model.store.setCandidateStatus(id: candidate.id, status: status)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        push(Answer(
            personId: personId,
            candidateId: candidate.id,
            previousStatuses: previous,
            queue: queue,
            answered: answered
        ))

        withAnimation(.snappy) {
            // The same rewrite the store just made: accepting rejects every sibling.
            candidates[personId] = siblings.map { sibling in
                var sibling = sibling
                if sibling.id == candidate.id {
                    sibling.status = status
                } else if status == .accepted {
                    sibling.status = .rejected
                }
                return sibling
            }
            // A rejection that leaves a plausible identity behind stays on this person; one that
            // does not lets them fall through to "none of these", exactly as the sheet's button
            // would have.
            if status == .accepted || currentCandidate == nil {
                advance()
            }
        }
    }

    /// Drops the person at the front of the deck and counts them answered.
    private func advance() {
        guard !queue.isEmpty else { return }
        queue.removeFirst()
        answered += 1
    }

    private func push(_ answer: Answer) {
        if undoStack.count >= CardDeck.undoLimit { undoStack.removeFirst() }
        undoStack.append(answer)
    }

    /// Takes the last answer back, in the store as well as on screen.
    ///
    /// Every one of the person's candidates is restored, because accepting rewrote all of them.
    /// The ones that were accepted go back first: `setCandidateStatus` rejects the siblings of an
    /// accepted candidate, so restoring an accept before the rest would undo the restore of the
    /// rest.
    private func undo() {
        focused = true
        guard let answer = undoStack.popLast() else { return }
        let ordered = answer.previousStatuses.sorted { lhs, rhs in
            (lhs.value == .accepted ? 0 : 1) < (rhs.value == .accepted ? 0 : 1)
        }
        do {
            for (id, status) in ordered {
                try model.store.setCandidateStatus(id: id, status: status)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        withAnimation(.snappy) {
            candidates[answer.personId] = (candidates[answer.personId] ?? []).map { candidate in
                var candidate = candidate
                if let status = answer.previousStatuses[candidate.id] { candidate.status = status }
                return candidate
            }
            queue = answer.queue
            answered = answer.answered
        }
    }

    // MARK: - Loading

    /// Everything the deck will draw, read in one pass off the main actor.
    ///
    /// Candidates, their evidence and the provider's verdicts are a handful of queries per
    /// person; read one card at a time they would be a pause between every answer, which is the
    /// one thing a deck cannot have.
    private struct Snapshot: Sendable {
        var people: [String: Person] = [:]
        var candidates: [String: [Candidate]] = [:]
        var evidence: [String: [Evidence]] = [:]
        var judgements: [String: Judgement] = [:]
        /// The ids that still have a question in them, in the order they were asked for.
        var queue: [String] = []
        var failure: String?

        init(store: Store, personIds: [String]) {
            do {
                judgements = try store.judgementsByPerson()
                for personId in personIds {
                    guard let person = try store.person(id: personId) else { continue }
                    let found = try store.candidates(personId: personId).sorted { $0.score > $1.score }
                    guard found.contains(where: { $0.status == .pending }) else { continue }
                    people[personId] = person
                    candidates[personId] = found
                    for candidate in found {
                        evidence[candidate.id] = try store.evidence(candidateId: candidate.id)
                            .sorted(by: Self.strongestFirst)
                    }
                    queue.append(personId)
                }
            } catch {
                failure = error.localizedDescription
            }
        }

        /// Conflicts first — a reason this might be the wrong person is the thing worth seeing,
        /// and a card only has room for four chips — then the heaviest evidence for the match.
        /// The ordering `CandidatePickerSheet` already gets right, kept identical here so the
        /// deck and the sheet never disagree about one candidate.
        private static func strongestFirst(_ lhs: Evidence, _ rhs: Evidence) -> Bool {
            if (lhs.kind == .conflict) != (rhs.kind == .conflict) {
                return lhs.kind == .conflict
            }
            return lhs.weight > rhs.weight
        }
    }

    private func load() {
        guard !loaded, loadTask == nil else { return }
        let store = model.store
        let ids = personIds
        loadTask = model.track {
            let snapshot = await Task.detached { Snapshot(store: store, personIds: ids) }.value
            guard !Task.isCancelled else { return }
            people = snapshot.people
            candidates = snapshot.candidates
            evidence = snapshot.evidence
            judgements = snapshot.judgements
            queue = snapshot.queue
            total = snapshot.queue.count
            errorMessage = snapshot.failure
            loaded = true
            loadTask = nil
        }
    }
}
