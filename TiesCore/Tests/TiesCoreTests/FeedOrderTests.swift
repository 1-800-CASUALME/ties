import Foundation
import Testing
@testable import TiesCore

private let now = Date(timeIntervalSince1970: 1_700_000_000)
private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 60 * 60) }

@Test func theFourBandsComeOutInPriorityOrder() {
    let order = FeedOrder.ids(
        pool: ["ask", "reconnect", "fresh", "pending", "nobody"],
        askResults: ["ask"],
        reconnect: ["reconnect"],
        extractedAt: ["fresh": hoursAgo(1)],
        pending: ["pending"],
        now: now
    )
    #expect(order == ["ask", "reconnect", "fresh", "pending"])
}

@Test func aPersonInTwoBandsAppearsOnceAtTheHigherOne() {
    // Someone the question ranked who is also overdue and newly written up: one card, at the top.
    let order = FeedOrder.ids(
        pool: ["a", "b"],
        askResults: ["b"],
        reconnect: ["a", "b"],
        extractedAt: ["b": hoursAgo(2)],
        pending: ["b"],
        now: now
    )
    #expect(order == ["b", "a"])
}

@Test func idsOutsideThePoolAreDropped() {
    // A Reconnect entry the search field has since narrowed away, or an answer about somebody in
    // another smart list, is not somebody this feed is allowed to show.
    let order = FeedOrder.ids(
        pool: ["here"],
        askResults: ["gone"],
        reconnect: ["gone"],
        extractedAt: ["gone": hoursAgo(1)],
        pending: ["gone"],
        now: now
    )
    #expect(order.isEmpty)
}

@Test func justExtractedIsNewestFirstAndOnlyTheLastDay() {
    let order = FeedOrder.ids(
        pool: ["old", "yesterday", "anHourAgo", "never"],
        extractedAt: [
            "old": hoursAgo(72),
            "yesterday": hoursAgo(23),
            "anHourAgo": hoursAgo(1),
        ],
        now: now
    )
    #expect(order == ["anHourAgo", "yesterday"])
    #expect(FeedOrder.isRecent(hoursAgo(23), now: now))
    #expect(!FeedOrder.isRecent(hoursAgo(25), now: now))
}

@Test func aPersonWithNoProfileIsNotNewlyExtracted() {
    let fresh = Profile(
        personId: "sara",
        facts: .empty,
        confidence: 1,
        providerId: "test",
        extractedAt: hoursAgo(1)
    )
    #expect(FeedOrder.isRecent(fresh, now: now))
    #expect(!FeedOrder.isRecent(Profile?.none, now: now))
}

/// The bug this function was extracted for: typing a name in Discover used to empty the feed.
/// Somebody researched, recently talked to and with a settled match is in none of the four bands,
/// so the whole pool has to come last once the field has narrowed it — otherwise the app answers
/// a person you just found by name with "research someone and they show up here".
@Test func aNarrowedPoolIsShownEvenWhenNobodyIsInABand() {
    let matches = ["sara", "ahmed"]

    let filtering = FeedOrder.ids(pool: matches, narrowedByQuery: true, now: now)
    #expect(filtering == ["sara", "ahmed"])

    let notFiltering = FeedOrder.ids(pool: matches, narrowedByQuery: false, now: now)
    #expect(notFiltering.isEmpty)
}

@Test func aNarrowedPoolKeepsTheBandsAheadOfTheRest() {
    // Narrowing widens who is shown; it does not flatten the order among them.
    let order = FeedOrder.ids(
        pool: ["plain", "overdue", "unsure"],
        reconnect: ["overdue"],
        pending: ["unsure"],
        narrowedByQuery: true,
        now: now
    )
    #expect(order == ["overdue", "unsure", "plain"])
}

@Test func anEmptyPoolOrdersToNothing() {
    #expect(FeedOrder.ids(pool: [], askResults: ["a"], reconnect: ["b"], now: now).isEmpty)
    #expect(FeedOrder.ids(pool: [], narrowedByQuery: true, now: now).isEmpty)
}

@Test func theAnswersOwnRankingIsKept() {
    // Reciprocal rank fusion already put these in order; the feed must not re-sort them.
    let order = FeedOrder.ids(
        pool: ["c", "b", "a"],
        askResults: ["a", "b", "c"],
        now: now
    )
    #expect(order == ["a", "b", "c"])
}
