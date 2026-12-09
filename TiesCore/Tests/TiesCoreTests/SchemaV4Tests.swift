import Testing
import Foundation
@testable import TiesCore

@Test func profileKeepsItsEmbedderId() throws {
    let store = try Store.inMemory()
    let p = Person(givenName: "Sara", familyName: "Ahmed"); try store.upsertPeople([p], channels: [])
    try store.upsertProfile(Profile(personId: p.id, facts: .empty, confidence: 1, providerId: "x", embedding: [1, 0], embedderId: "hash-64"))
    #expect(try store.profile(personId: p.id)?.embedderId == "hash-64")
    #expect(try store.allEmbeddings(embedderId: "hash-64").count == 1)
    #expect(try store.allEmbeddings(embedderId: "nlcontextual-en-v1").isEmpty)
    #expect(try store.allEmbeddings(embedderId: nil).count == 1)
    #expect(try store.embedderIds() == ["hash-64": 1])
}

@Test func semanticSearchSkipsVectorsFromAnotherEmbedder() async throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "A", familyName: "One"), b = Person(givenName: "B", familyName: "Two")
    try store.upsertPeople([a, b], channels: [])
    let hash = HashEmbedder()
    let facts = ProfileFacts(occupation: "plumber", canHelpWith: ["pipes"])
    try store.upsertProfile(Profile(personId: a.id, facts: facts, confidence: 1, providerId: "x", embedding: try await hash.embed("plumber pipes"), embedderId: hash.id))
    // b's vector claims a different space with the same dimension: it must be ignored, not compared.
    try store.upsertProfile(Profile(personId: b.id, facts: ProfileFacts(occupation: "baker"), confidence: 1, providerId: "x", embedding: try await hash.embed("plumber pipes"), embedderId: "other"))
    let service = SearchService(store: store, embedder: hash)
    let hits = try await service.ask("pipes")
    #expect(hits.first?.personId == a.id)
    #expect(try service.semanticCoverage() == (usable: 1, total: 2))
}

@Test func groupsProposeConfirmSplit() throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed"), b = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a, b], channels: [
        Channel(personId: a.id, kind: .phone, value: "+966500000001", normalized: "+966500000001"),
        Channel(personId: b.id, kind: .email, value: "s@x.com", normalized: "s@x.com"),
    ])
    let g = PersonGroup(id: "g1", memberIds: [a.id, b.id], joinedBy: .phone, confirmed: false)
    try store.replaceProposedGroups([g])
    #expect(try store.groups() == [g])
    #expect(try store.groupsByPerson()[b.id]?.id == "g1")
    #expect(try store.researchChannels(personId: a.id).map(\.normalized).sorted() == ["+966500000001", "s@x.com"])
    try store.confirmGroup(id: "g1")
    // A confirmed group survives the next proposal pass; a proposed one is replaced.
    try store.replaceProposedGroups([])
    #expect(try store.groups().first?.confirmed == true)
    try store.splitGroup(id: "g1")
    #expect(try store.groups().isEmpty)
    #expect(try store.researchChannels(personId: a.id).count == 1)
}

@Test func deletingAPersonDropsTheirGroupRow() throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "A", familyName: "X"), b = Person(givenName: "B", familyName: "X")
    try store.upsertPeople([a, b], channels: [])
    try store.replaceProposedGroups([PersonGroup(id: "g", memberIds: [a.id, b.id], joinedBy: .email, confirmed: true)])
    try store.deletePerson(id: b.id)
    #expect(try store.groupsByPerson()[a.id] == nil)   // a group of one is no group
}

@Test func readOnlyStoreRefusesWrites() throws {
    let url = tmp().appendingPathComponent("ties.sqlite")
    let writable = try Store.open(at: url)
    let p = Person(givenName: "A", familyName: "X"); try writable.upsertPeople([p], channels: [])
    let readOnly = try Store.openReadOnly(at: url)
    #expect(try readOnly.allPeople().count == 1)
    #expect(throws: (any Error).self) { try readOnly.upsertPeople([Person(givenName: "B", familyName: "Y")], channels: []) }
}

// The store side of what `PersonEditView.reembed` does to a hand-typed profile: a manual save
// leaves `embedderId` nil, and the vector that lands later is useless to search unless the
// re-embed names its space too. Without that line the person is invisible to `ask` forever.
@Test func reembeddingAHandEditedProfileNamesItsSpace() async throws {
    let store = try Store.inMemory()
    let p = Person(givenName: "Sara", familyName: "Ahmed"); try store.upsertPeople([p], channels: [])
    let facts = ProfileFacts(occupation: "Plumber", canHelpWith: ["pipes"])
    try store.upsertProfile(Profile(personId: p.id, facts: facts, confidence: 1, providerId: "manual"))

    let embedder = HashEmbedder()
    #expect(try store.allEmbeddings(embedderId: embedder.id).isEmpty)

    var latest = try #require(try store.profile(personId: p.id))
    latest.embedding = try await embedder.embed(facts.searchableText)
    latest.embedderId = embedder.id
    try store.upsertProfile(latest)

    #expect(try store.allEmbeddings(embedderId: embedder.id).map(\.personId) == [p.id])
    #expect(try store.embedderIds() == [embedder.id: 1])
}

// The grouper regroups from nothing every pass, so it keeps re-finding the evidence behind a join
// the user already confirmed. Its proposal must not overwrite that answer with an unconfirmed one.
@Test func aConfirmedGroupSurvivesBeingProposedAgain() throws {
    let store = try Store.inMemory()
    let a = Person(givenName: "Sara", familyName: "Ahmed"), b = Person(givenName: "Sara", familyName: "Ahmed")
    try store.upsertPeople([a, b], channels: [])
    try store.replaceProposedGroups([PersonGroup(id: "g1", memberIds: [a.id, b.id], joinedBy: .phone)])
    try store.confirmGroup(id: "g1")

    try store.replaceProposedGroups([PersonGroup(id: "g2", memberIds: [a.id, b.id], joinedBy: .email)])
    #expect(try store.groups().count == 1)
    #expect(try store.groups().first?.id == "g1")
    #expect(try store.groups().first?.confirmed == true)
    #expect(try store.groups().first?.joinedBy == .phone)
}

@Test func openReadOnlyRefusesAPathWithNoDatabase() throws {
    #expect(throws: StoreError.missingFile) {
        try Store.openReadOnly(at: tmp().appendingPathComponent("nothing-here.sqlite"))
    }
    // And it did not invent one on the way out.
    let url = tmp().appendingPathComponent("nothing-here.sqlite")
    _ = try? Store.openReadOnly(at: url)
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

// A reader cannot migrate, so a file written by an older build has to be refused rather than
// queried through a schema that is half of what this build expects.
@Test func openReadOnlyRefusesADatabaseBehindTheMigrations() throws {
    let url = tmp().appendingPathComponent("ties.sqlite")
    let writable = try Store.open(at: url)
    try writable.writer.write { db in
        try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = ?", arguments: ["v4"])
    }
    #expect(throws: StoreError.schemaBehind) { try Store.openReadOnly(at: url) }
}
