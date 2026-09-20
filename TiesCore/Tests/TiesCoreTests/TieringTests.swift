import Testing
import Foundation
@testable import TiesCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private func person(_ org: String? = nil) -> Person { Person(givenName: "Sara", familyName: "Ahmed", organization: org) }
private func phone(_ p: Person) -> Channel { Channel(personId: p.id, kind: .phone, value: "+966500000001", normalized: "+966500000001") }
private func email(_ p: Person) -> Channel { Channel(personId: p.id, kind: .email, value: "s@x.com", normalized: "s@x.com") }
private func signals(_ p: Person, daysAgo: Double?, interactions: Int) -> LocalSignals {
    LocalSignals(personId: p.id, lastContact: daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }, interactions: interactions, sources: ["messages"])
}

@Test func thinIsANameAndNothingToGoOn() {
    let p = person()
    #expect(Tiering.tier(person: p, channels: [], signals: nil, now: now) == .thin)
}
@Test func closeIsRecentOrFrequent() {
    let p = person()
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 30, interactions: 1), now: now) == .close)
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 400, interactions: 12), now: now) == .close)
}
@Test func knownIsAnyContactEverOrARichCard() {
    let p = person("Acme")
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 400, interactions: 2), now: now) == .known)
    #expect(Tiering.tier(person: p, channels: [email(p)], signals: nil, now: now) == .known)
}
@Test func silentIsARealCardNobodyHasTalkedTo() {
    let p = person()
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: nil, interactions: 0), now: now) == .silent)
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: nil, now: now) == .silent)
}
@Test func thresholdsMove() {
    let p = person(); var t = TierThresholds(); t.closeDays = 10
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 30, interactions: 1), thresholds: t, now: now) == .known)
}
// The thresholds are a line, and a line has two sides: both are pinned so that moving the stepper
// to "talked in the last 90 days" cannot quietly mean 89 or 91.
@Test func theCloseThresholdsAreInclusive() {
    let p = person()
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 90, interactions: 1), now: now) == .close)
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 91, interactions: 1), now: now) == .known)
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 400, interactions: 10), now: now) == .close)
    #expect(Tiering.tier(person: p, channels: [phone(p)], signals: signals(p, daysAgo: 400, interactions: 9), now: now) == .known)
}
@Test func estimateReadsLikeASentence() {
    #expect(ResearchEstimate.estimate(people: 214, mode: .quick, concurrency: 2, lookupsPerPerson: 1).summary == "about 18 minutes, 214 lookups")
    #expect(ResearchEstimate.estimate(people: 4, mode: .quick, concurrency: 2, lookupsPerPerson: 0).summary == "about 20 seconds")
}

// The tiers are drawn strongest first and the list inside one is ordered the same way, so both
// orderings are part of the contract rather than an implementation detail of the view.
@Test func tiersAreOrderedStrongestFirst() {
    #expect(Tier.allCases == [.close, .known, .silent, .thin])
    #expect(Tier.close < Tier.thin)
    #expect(Tier.allCases.filter(\.selectedByDefault) == [.close, .known])
}
@Test func strengthFirstPutsTheStrongestTieOnTop() {
    // The names run backwards against the signals on purpose: alphabetical order is the last
    // tiebreak here, not the first, and a sort that reached for it early would come out reversed.
    let chatty = Person(givenName: "Dana", familyName: "Zed")
    let recent = Person(givenName: "Cara", familyName: "Zed")
    let stale = Person(givenName: "Bina", familyName: "Zed")
    let silent = Person(givenName: "Amal", familyName: "Zed")
    let rows: [(Person, LocalSignals?)] = [
        (silent, nil),
        (stale, LocalSignals(personId: stale.id, lastContact: now.addingTimeInterval(-400 * 86_400), interactions: 3)),
        (recent, LocalSignals(personId: recent.id, lastContact: now, interactions: 3)),
        (chatty, LocalSignals(personId: chatty.id, lastContact: now.addingTimeInterval(-400 * 86_400), interactions: 40)),
    ]
    #expect(rows.sorted(by: Tiering.strengthFirst).map { $0.0.id } == [chatty.id, recent.id, stale.id, silent.id])
    // Two people equally far away fall back to the name, so a redrawn list holds still.
    let tied: [(Person, LocalSignals?)] = [(Person(givenName: "Zara", familyName: "Aaa"), nil), (Person(givenName: "Ahmed", familyName: "Zed"), nil)]
    #expect(tied.sorted(by: Tiering.strengthFirst).map { $0.0.displayName } == ["Ahmed Zed", "Zara Aaa"])
    // A strict weak ordering: nothing precedes itself, and two rows that tie on every signal
    // still order the same way whichever side each is handed in on.
    let tie = (recent, rows[2].1)
    #expect(!Tiering.strengthFirst(tie, tie))
    #expect(Tiering.strengthFirst(rows[2], tie) == false && Tiering.strengthFirst(tie, rows[2]) == false)
}
@Test func estimateScalesWithModeAndConcurrency() {
    // Thorough is 35 s a person against quick's 10, and concurrency divides the wall clock.
    #expect(ResearchEstimate.estimate(people: 10, mode: .thorough, concurrency: 1, lookupsPerPerson: 0).seconds == 350)
    #expect(ResearchEstimate.estimate(people: 10, mode: .thorough, concurrency: 5, lookupsPerPerson: 0).seconds == 70)
    #expect(ResearchEstimate.estimate(people: 10, mode: .quick, concurrency: 1, lookupsPerPerson: 2).lookups == 20)
    #expect(ResearchEstimate.estimate(people: 1000, mode: .thorough, concurrency: 4, lookupsPerPerson: 0).summary == "about 2.4 hours")
    #expect(ResearchEstimate.estimate(people: 1440, mode: .thorough, concurrency: 7, lookupsPerPerson: 0).summary == "about 2 hours")
}
