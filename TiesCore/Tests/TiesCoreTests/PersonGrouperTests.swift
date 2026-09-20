import Testing
import Foundation
@testable import TiesCore

@Test func joinsOnPhoneEmailOrNameWithOrganization() {
    let a = Person(givenName: "Sara", familyName: "Ahmed", organization: "Acme")
    let b = Person(givenName: "Sara", familyName: "Ahmed", organization: "ACME Ltd")
    let c = Person(givenName: "Sara", familyName: "Ahmed")                    // name alone: never
    let d = Person(givenName: "Omar", familyName: "K"), e = Person(givenName: "O", familyName: "Khan")
    let channels = [
        Channel(personId: d.id, kind: .phone, value: "x", normalized: "+966501"),
        Channel(personId: e.id, kind: .phone, value: "y", normalized: "+966501"),
        Channel(personId: e.id, kind: .email, value: "e", normalized: "o@k.com"),
        Channel(personId: c.id, kind: .email, value: "e", normalized: "o@k.com"),
    ]
    let groups = PersonGrouper.group(people: [a, b, c, d, e], channels: channels)
    let sets = Set(groups.map { Set($0.memberIds) })
    #expect(sets == [Set([a.id, b.id]), Set([c.id, d.id, e.id])])   // chain: d–e by phone, e–c by email
    #expect(groups.first { $0.memberIds.contains(a.id) }?.joinedBy == .nameAndOrganization)
    #expect(groups.first { $0.memberIds.contains(e.id) }?.primaryId == e.id)   // most channels
    // A partition, not a cover: a row proposed for two joins at once would be researched twice
    // and drawn twice, and nothing downstream of here checks.
    let members = groups.flatMap(\.memberIds)
    #expect(members.count == Set(members).count)
}

@Test func organizationNormalizationIgnoresSuffixesAndCase() {
    #expect(PersonGrouper.normalizedOrganization("Acme Ltd.") == PersonGrouper.normalizedOrganization("ACME"))
    #expect(PersonGrouper.normalizedOrganization("شركة النور") == PersonGrouper.normalizedOrganization("النور"))
    #expect(PersonGrouper.normalizedOrganization("") == nil)
}

// A wrong merge costs more than a missed one, so the two cases most likely to produce one are
// pinned: a shared name with no employer on either card, and a person with nothing in common
// with anybody.
@Test func nameAloneAndLonersNeverGroup() {
    let a = Person(givenName: "Mohammed", familyName: "Ali")
    let b = Person(givenName: "Mohammed", familyName: "Ali")
    let c = Person(givenName: "Mohammed", familyName: "Ali", organization: "Acme")
    let loner = Person(givenName: "Nadia", familyName: "Said", organization: "Other")
    #expect(PersonGrouper.group(people: [a, b, c, loner], channels: []).isEmpty)
}

// One card joins by employer and another by number: both joins are the same human being, so the
// two chains have to come back as one group rather than as two overlapping proposals.
@Test func aPersonBridgingTwoJoinsLandsInOneGroup() {
    let a = Person(givenName: "Nabil", familyName: "Farah", organization: "Acme")
    let b = Person(givenName: "Nabil", familyName: "Farah", organization: "Acme Inc.")
    let c = Person(givenName: "N", familyName: "F")
    let groups = PersonGrouper.group(people: [a, b, c], channels: [
        Channel(personId: b.id, kind: .phone, value: "p", normalized: "+966502"),
        Channel(personId: c.id, kind: .phone, value: "p", normalized: "+966502"),
    ])
    #expect(groups.count == 1)
    #expect(Set(groups[0].memberIds) == Set([a.id, b.id, c.id]))
    #expect(groups[0].joinedBy == .phone)   // the first reason found, and the strongest
    let members = groups.flatMap(\.memberIds)
    #expect(members.count == Set(members).count)
}

@Test func aSplitGroupStaysSplit() throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed"), b = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a, b], channels: [
        Channel(personId: a.id, kind: .phone, value: "+966500000001", normalized: "+966500000001"),
        Channel(personId: b.id, kind: .phone, value: "+966500000001", normalized: "+966500000001"),
    ])
    try store.replaceProposedGroups([PersonGroup(id: "g1", memberIds: [a.id, b.id], joinedBy: .phone)])
    try store.splitGroup(id: "g1")
    #expect(try store.splitPairs() == [[a.id, b.id].sorted()])
    // The same join, proposed again by the next pass: the user already said no.
    try store.replaceProposedGroups([PersonGroup(memberIds: [a.id, b.id], joinedBy: .phone)])
    #expect(try store.groups().isEmpty)
}

// A confirmed group that loses a member to a delete leaves one row behind that is no longer a
// group: `groups()` does not return it, so no screen can reach it to split it. If the store read
// that row as the user's answer, the survivor would be barred from every future proposal with no
// way back.
@Test func aRemnantOfADeletedGroupDoesNotBarItsSurvivor() throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed"), b = Person(givenName: "Sara", familyName: "Ahmed")
    let c = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a, b, c], channels: [])
    try store.replaceProposedGroups([PersonGroup(id: "g1", memberIds: [a.id, b.id], joinedBy: .phone)])
    try store.confirmGroup(id: "g1")
    try store.deletePerson(id: b.id)
    #expect(try store.groups().isEmpty)

    try store.replaceProposedGroups([PersonGroup(memberIds: [a.id, c.id], joinedBy: .email)])
    #expect(try store.groups().map { Set($0.memberIds) } == [Set([a.id, c.id])])
}
