import SwiftUI
import TiesCore

/// The gallery: the same people the compact list shows, as cards carrying the whole profile.
///
/// It is handed exactly what the list is handed — people, profiles, best candidates, and now the
/// channels and signals the cards act on — so search, smart lists and the ask flow keep working
/// across both densities without a second code path (§2).
///
/// The columns come from `GridItem(.adaptive(...))` rather than a measured width: three across at
/// around 1000pt and five at 1800, worked out by the grid itself, which is what makes full screen
/// mean more people rather than more whitespace (§5).
struct GalleryView: View {
    let people: [Person]
    let profiles: [String: Profile]
    let best: [String: Candidate]
    let channels: [String: [Channel]]
    let signals: [String: LocalSignals]
    @Binding var selectedId: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 16)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(people) { person in
                    card(person)
                }
            }
            .padding(16)
        }
        // Cards that survive a filter move, cards that don't fade — and with Reduce Motion on,
        // the grid simply reads differently the next frame (§6).
        .animation(reduceMotion ? nil : .snappy, value: people.map(\.id))
    }

    private func card(_ person: Person) -> some View {
        let selected = selectedId == person.id
        return PersonCard(
            person: person,
            profile: profiles[person.id],
            best: best[person.id],
            channels: channels[person.id] ?? [],
            signals: signals[person.id],
            size: .card,
            justExtracted: FeedOrder.isRecent(profiles[person.id])
        )
        .overlay {
            RoundedRectangle(cornerRadius: PersonCard.cornerRadius)
                .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 2)
        }
        // The whole tile selects, not just the words on it — but the buttons on the card keep
        // their own clicks, because a tap gesture yields to a button underneath the pointer.
        .contentShape(RoundedRectangle(cornerRadius: PersonCard.cornerRadius))
        .onTapGesture { selectedId = person.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(person.displayName)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityAction(named: "Show \(person.displayName)") { selectedId = person.id }
    }
}
