import Foundation

/// The order the deck asks its questions in (triage design §6): by how much the answer is worth.
///
/// People with two candidates scoring close together come first — that is the ambiguity the user
/// is uniquely able to resolve and the scorer never will — and a person with one lone, weak
/// candidate comes last, because "is this them or nobody?" is the cheapest question in the pile.
/// Anybody the scorer already settled on is not in the deck at all.
///
/// Pure, over records, and with no view in it, so it lives here beside `CandidateScorer` with
/// tests rather than inside the SwiftUI layer that draws the cards.
public enum DeckOrder {
    /// The person ids worth putting in a deck, in the order to ask about them.
    ///
    /// Dropped: anybody with no candidate still pending, and anybody the scorer or the user has
    /// already settled on — an `accepted` candidate is the user's answer and an `auto` one is the
    /// scorer's, and asking again about a person who has one would let a yes to some other
    /// candidate quietly reject the pick that was already made.
    ///
    /// The ordering is total — margin, then the top score, then the name, then the id — so the
    /// same deck built twice asks in the same order rather than reshuffling itself between
    /// openings.
    public static func order(_ people: [Person], candidates: [String: [Candidate]]) -> [String] {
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
            guard !all.contains(where: { $0.status == .accepted || $0.status == .auto }) else { continue }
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
