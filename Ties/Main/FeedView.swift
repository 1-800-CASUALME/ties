import SwiftUI
import TiesCore

/// Discover: one person at a time, full width, scrolled like a timeline (§4).
///
/// It is not the gallery in a different width. A grid answers "show me everyone"; this answers
/// "who should I be thinking about", so its order is a mix of the question in the search field,
/// the people you haven't talked to in months, the ones a scan has just written up, and the ones
/// whose match is still unresolved. Everything it shows is still drawn from the same tables the
/// list gets, narrowed by the same search field.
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
    @Binding var selectedId: String?

    var body: some View {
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
                        PersonCard(
                            person: person,
                            profile: profiles[person.id],
                            best: best[person.id],
                            channels: channels[person.id] ?? [],
                            signals: signals[person.id],
                            size: .full,
                            justExtracted: FeedOrder.isRecent(profiles[person.id])
                        )
                        .contentShape(RoundedRectangle(cornerRadius: PersonCard.cornerRadius))
                        .onTapGesture { selectedId = person.id }
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(person.displayName)
                        .accessibilityAction(named: "Show \(person.displayName)") { selectedId = person.id }
                    }
                }
                .padding(20)
            }
            // The system's own scroll physics, snapping card to card, and nothing that moves
            // when the user isn't moving it — which is also what Reduce Motion leaves it as (§6).
            .scrollTargetBehavior(.paging)
        }
    }

    /// Who to think about, in the order §4 asks for: whoever answers the question currently in
    /// the search field, then the people worth reconnecting with, then whoever a scan has just
    /// written up, then whoever's match is still waiting on a decision. Each person appears once,
    /// at the highest reason they qualified for.
    private var order: [Person] {
        let byId = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        var ordered: [Person] = []

        // Ids from outside this list — a Reconnect entry the search field has since narrowed
        // away, an answer about somebody in another smart list — simply don't appear.
        func add(_ ids: [String]) {
            for id in ids {
                guard let person = byId[id], seen.insert(id).inserted else { continue }
                ordered.append(person)
            }
        }

        add(askResults)
        add(reconnect.map(\.id))
        add(justExtracted.map(\.id))
        add(people.filter { best[$0.id]?.status == .pending }.map(\.id))
        return ordered
    }

    /// People a scan has written up in the last day, newest first — so a scan that finishes has
    /// somewhere to be seen.
    private var justExtracted: [Person] {
        people
            .compactMap { person in profiles[person.id].map { (person: person, at: $0.extractedAt) } }
            .filter { FeedOrder.isRecent($0.at) }
            .sorted { $0.at > $1.at }
            .map(\.person)
    }
}

/// What "just extracted" means, in one place: the feed orders by it and the gallery puts the
/// sparkle on it, and the two must agree about which cards are new (§6).
enum FeedOrder {
    private static let window: TimeInterval = 24 * 60 * 60

    static func isRecent(_ date: Date) -> Bool {
        date > Date.now.addingTimeInterval(-window)
    }

    static func isRecent(_ profile: Profile?) -> Bool {
        profile.map { isRecent($0.extractedAt) } ?? false
    }
}
