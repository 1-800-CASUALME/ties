import SwiftUI
import TiesCore

/// Discover: one person at a time, full width, scrolled like a timeline (§4).
///
/// It is not the gallery in a different width. A grid answers "show me everyone"; this answers
/// "who should I be thinking about", so its order is a mix of the question in the search field,
/// the people you haven't talked to in months, the ones a scan has just written up, and the ones
/// whose match is still unresolved. Everything it shows is still drawn from the same tables the
/// list gets, narrowed by the same search field.
///
/// The order itself is `FeedOrder`, in `TiesCore`, over ids and a clock it is handed — the one
/// piece of judgement on this screen, and so the one piece worth testing rather than looking at.
/// This view only turns the ids it gets back into people.
struct FeedView: View {
    let people: [Person]
    let profiles: [String: Profile]
    let best: [String: Candidate]
    let channels: [String: [Channel]]
    let signals: [String: LocalSignals]
    /// The Reconnect order the window has already worked out, rather than a second copy of the
    /// rule that produces it.
    let reconnect: [Person]
    /// The ids the search field's question ranked, best first. Empty when nothing was asked.
    let askResults: [String]
    /// Whether `people` is what survived a typed filter rather than the whole list — which is
    /// what tells the order that having matched the field is itself a reason to be shown.
    let narrowedByQuery: Bool
    @Binding var selectedId: String?

    var body: some View {
        // Worked out once for the pass: the order builds a dictionary of every person, and
        // `body` runs on every scroll, hover and keystroke.
        let order = order
        if order.isEmpty {
            ContentUnavailableView {
                Label("Nothing to catch up on", systemImage: "sparkles.rectangle.stack")
            } description: {
                Text("Research someone and they show up here.")
            }
        } else {
            ScrollView(.vertical) {
                LazyVStack(spacing: 24) {
                    ForEach(order) { person in
                        card(person)
                    }
                }
                .scrollTargetLayout()
            }
            // Card to card, not viewport to viewport: a `.full` card is as tall as the person it
            // is about, so `.paging` — which snaps by the screenful — would drift out of step
            // with the cards within a screen or two, which is the drift §4 exists to avoid.
            .contentMargins(20, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
        }
    }

    private func card(_ person: Person) -> some View {
        PersonCard(
            person: person,
            profile: profiles[person.id],
            best: best[person.id],
            channels: channels[person.id] ?? [],
            signals: signals[person.id],
            size: .full,
            justExtracted: profiles[person.id].map { FeedOrder.isRecent($0.extractedAt) } ?? false
        )
        .contentShape(RoundedRectangle(cornerRadius: PersonCard.cornerRadius))
        .onTapGesture { selectedId = person.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(person.displayName)
        .accessibilityAction(named: "Show \(person.displayName)") { selectedId = person.id }
    }

    /// The ids `FeedOrder` settled on, as people again.
    private var order: [Person] {
        let byId = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = FeedOrder.ids(
            pool: people.map(\.id),
            askResults: askResults,
            reconnect: reconnect.map(\.id),
            extractedAt: profiles.mapValues(\.extractedAt),
            pending: people.filter { best[$0.id]?.status == .pending }.map(\.id),
            narrowedByQuery: narrowedByQuery
        )
        return ids.compactMap { byId[$0] }
    }
}
