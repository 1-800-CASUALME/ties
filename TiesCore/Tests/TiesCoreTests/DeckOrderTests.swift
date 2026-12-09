import Testing
import Foundation
@testable import TiesCore

private func person(_ given: String, _ family: String = "Ahmed") -> Person {
    Person(givenName: given, familyName: family)
}

private func candidate(_ p: Person, _ score: Double, _ status: Candidate.Status = .pending) -> Candidate {
    Candidate(personId: p.id, score: score, status: status, primaryURL: "https://example.com/\(score)")
}

// The whole point of the deck's order: the person the user is uniquely able to help with — two
// candidates the scorer could not choose between — is asked about before the person whose answer
// the scorer nearly has.
@Test func closeMarginsComeFirst() {
    let tight = person("Tight")
    let wide = person("Wide")
    let order = DeckOrder.order(
        [wide, tight],
        candidates: [
            wide.id: [candidate(wide, 4.0), candidate(wide, 1.0)],
            tight.id: [candidate(tight, 3.0), candidate(tight, 2.9)],
        ]
    )
    #expect(order == [tight.id, wide.id])
}

// A lone candidate is the cheapest question in the pile — "them, or nobody?" — so it waits, and
// the weakest of those waits longest.
@Test func loneCandidatesGoLastWeakestOfAll() {
    let ambiguous = person("Ambiguous")
    let strongLone = person("Strong")
    let weakLone = person("Weak")
    let order = DeckOrder.order(
        [weakLone, strongLone, ambiguous],
        candidates: [
            ambiguous.id: [candidate(ambiguous, 2.0), candidate(ambiguous, 1.0)],
            strongLone.id: [candidate(strongLone, 4.5)],
            weakLone.id: [candidate(weakLone, 0.5)],
        ]
    )
    #expect(order == [ambiguous.id, strongLone.id, weakLone.id])
}

// Settled is settled, whoever settled it: an accepted candidate is the user's answer and an auto
// one is the scorer's. Asking again would let a yes to some other candidate quietly reject the
// pick that was already made.
@Test func peopleWhoAreAlreadySettledAreNotInTheDeck() {
    let chosen = person("Chosen")
    let auto = person("Auto")
    let nothingPending = person("Rejected")
    let open = person("Open")
    let order = DeckOrder.order(
        [chosen, auto, nothingPending, open],
        candidates: [
            // A pending sibling beside the settled pick is exactly the trap: it would otherwise
            // look like an open question.
            chosen.id: [candidate(chosen, 4.0, .accepted), candidate(chosen, 3.0)],
            auto.id: [candidate(auto, 4.0, .auto), candidate(auto, 3.0)],
            nothingPending.id: [candidate(nothingPending, 1.0, .rejected)],
            open.id: [candidate(open, 2.0)],
        ]
    )
    #expect(order == [open.id])
}

@Test func aPersonWithNoCandidatesAtAllIsNotInTheDeck() {
    let nobody = person("Nobody")
    #expect(DeckOrder.order([nobody], candidates: [:]).isEmpty)
}

// The deck is reopened — after a pass of answers, from the main window, from Review — and an
// order that reshuffled between openings would make the counter meaningless. Equal margins fall
// back to the top score, then the name, then the id, which is total.
@Test func theOrderIsTotalAndStable() {
    let zed = person("Zed", "Zed")
    let ada = person("Ada", "Ada")
    let byName = [
        zed.id: [candidate(zed, 2.0), candidate(zed, 1.0)],
        ada.id: [candidate(ada, 2.0), candidate(ada, 1.0)],
    ]
    #expect(DeckOrder.order([zed, ada], candidates: byName) == [ada.id, zed.id])
    // The same answer whichever way the people arrived.
    #expect(DeckOrder.order([ada, zed], candidates: byName) == [ada.id, zed.id])

    // Same margin, different top score: the stronger candidate is the quicker yes.
    let strong = person("Strong", "Same")
    let weak = person("Weak", "Same")
    let byScore = [
        strong.id: [candidate(strong, 4.0), candidate(strong, 3.0)],
        weak.id: [candidate(weak, 2.0), candidate(weak, 1.0)],
    ]
    #expect(DeckOrder.order([weak, strong], candidates: byScore) == [strong.id, weak.id])
}

// The shape that put a number on a button with nothing behind it: the scorer auto-matched one
// candidate and two more are still pending, so every "is there an open question here?" test that
// only looks past `accepted` — the judge's, and Review's own until this round — says yes. The deck
// says no, which is why Review now counts the deck's answer rather than its own.
@Test func anAutoMatchWithTwoPendingSiblingsIsStillNotInTheDeck() {
    let settled = person("Settled")
    let open = person("Open")
    let order = DeckOrder.order(
        [settled, open],
        candidates: [
            settled.id: [
                candidate(settled, 4.0, .auto),
                candidate(settled, 3.0),
                candidate(settled, 2.5),
            ],
            open.id: [candidate(open, 3.0), candidate(open, 2.5)],
        ]
    )
    #expect(order == [open.id])
}
