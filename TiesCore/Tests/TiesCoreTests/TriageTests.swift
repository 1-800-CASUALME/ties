import Testing
import Foundation
import GRDB
@testable import TiesCore

/// Adds a one-to-one session whose `ZSESSIONTYPE` is NULL — the shape a store takes when
/// WhatsApp never wrote the column, or numbers its session kinds some other way — to a fixture
/// store. None of its messages carries a `ZFROMJID`, which is how a direct chat is really
/// stored, so nothing but the session's own kind says who the user was talking to.
private func addSessionWithoutType(
    to store: URL,
    jid: String,
    messages: [(daysAgo: Double, fromMe: Bool)]
) throws {
    let queue = try DatabaseQueue(path: store.path)
    try queue.write { db in
        let session = (try Int64.fetchOne(db, sql: "SELECT MAX(Z_PK) FROM ZWACHATSESSION") ?? 0) + 1
        try db.execute(
            sql: """
                INSERT INTO ZWACHATSESSION (Z_PK, ZCONTACTJID, ZPARTNERNAME, ZLASTMESSAGEDATE, ZSESSIONTYPE)
                VALUES (?, ?, ?, ?, NULL)
                """,
            arguments: [session, jid, "Nadia Saleh", Date.now.timeIntervalSinceReferenceDate]
        )
        var pk = try Int64.fetchOne(db, sql: "SELECT MAX(Z_PK) FROM ZWAMESSAGE") ?? 0
        for message in messages {
            pk += 1
            try db.execute(
                sql: """
                    INSERT INTO ZWAMESSAGE (Z_PK, ZCHATSESSION, ZTEXT, ZISFROMME, ZMESSAGEDATE, ZFROMJID)
                    VALUES (?, ?, ?, ?, ?, NULL)
                    """,
                arguments: [
                    pk, session, "see you there", message.fromMe ? 1 : 0,
                    Date.now.addingTimeInterval(-message.daysAgo * 86_400).timeIntervalSinceReferenceDate,
                ]
            )
        }
    }
    try queue.close()
}

/// The triage pass: one sweep per store, and the two numbers it writes.
///
/// Each test builds its own fixture, so the suite runs in parallel with the rest.
struct TriageTests {
    @Test func messagesTriageMatchesThePerPersonTally() async throws {
        let db = try ChatDBFixture.make(at: tmp())
        let c = MessagesCollector(chatDB: db, userNames: [])
        let sweep = try await c.triage()
        let r = try #require(sweep[ChatDBFixture.personHandle.lowercased()])
        let expected = try await c.collect(for: input(name: ("Sara", "Ahmed"), phones: [ChatDBFixture.personHandle]), since: nil)
        #expect(r.interactions == expected.interactions)
        #expect(abs(r.lastContact!.timeIntervalSince(expected.lastContact!)) < 1)
    }

    @Test func whatsAppTriageFindsThePushNameOwner() async throws {
        let store = try WhatsAppFixture.make()
        let c = WhatsAppCollector(chatStorage: store)
        let sweep = try await c.triage()
        let jid = try #require(WhatsAppCollector.jid(forPhone: WhatsAppFixture.saraPhone))
        let r = try #require(sweep[jid])
        let expected = try await c.collect(for: input(name: ("Sara", "Ahmed"), phones: [WhatsAppFixture.saraPhone]), since: nil)
        #expect(r.interactions == expected.interactions)
        #expect(abs(r.lastContact!.timeIntervalSince(expected.lastContact!)) < 1)
    }

    /// A direct chat is direct because it is not a group, not because `ZSESSIONTYPE` happens to
    /// read 0. Both directions of one carry no `ZFROMJID`, so a sweep that asked for `= 0` would
    /// drop every message in it and report a person the user talks to weekly as never contacted.
    @Test func whatsAppTriageCountsADirectSessionWithNoSessionType() async throws {
        let store = try WhatsAppFixture.make()
        let phone = "+966500000009"
        let jid = try #require(WhatsAppCollector.jid(forPhone: phone))
        try addSessionWithoutType(to: store, jid: jid, messages: [(4, false), (3, true), (2, false)])

        let c = WhatsAppCollector(chatStorage: store)
        let sweep = try await c.triage()
        let expected = try await c.collect(for: input(name: ("Nadia", "Saleh"), phones: [phone]), since: nil)
        let r = try #require(sweep[jid])

        #expect(expected.interactions == 3)
        #expect(r.interactions == expected.interactions)
        #expect(abs(r.lastContact!.timeIntervalSince(expected.lastContact!)) < 1)
    }

    @Test func triageServiceWritesRecencyWithoutTouchingAliases() async throws {
        let store = try Store.inMemory()
        let p = Person(givenName: "Sara", familyName: "Ahmed")
        try store.upsertPeople([p], channels: [Channel(personId: p.id, kind: .phone, value: ChatDBFixture.personHandle, normalized: ChatDBFixture.personHandle)])
        try store.upsertSignals(LocalSignals(personId: p.id, aliases: ["Sarita"]))
        let messages = MessagesCollector(chatDB: try ChatDBFixture.make(at: tmp()), userNames: [])
        struct Broken: TriageSource { let id = "broken"; func triage() async throws -> [String: Recency] { throw SourceError.needsAccess }; func handles(for: [Channel]) -> [String] { [] } }
        let written = try await TriageService(store: store, sources: [messages, Broken()]).run(personIds: [p.id])
        #expect(written == 1)
        let s = try #require(try store.signals(personId: p.id))
        #expect(s.aliases == ["Sarita"]); #expect(s.interactions == ChatDBFixture.expectedInteractions); #expect(s.lastContact != nil)
    }

    /// Sara is on the same number in both stores, so the two sweeps are two halves of one
    /// answer: the counts add up and the later of the two last messages wins.
    @Test func twoStoresMergeIntoOneRecency() async throws {
        let store = try Store.inMemory()
        let p = Person(givenName: "Sara", familyName: "Ahmed")
        try store.upsertPeople([p], channels: [Channel(personId: p.id, kind: .phone, value: ChatDBFixture.personHandle, normalized: ChatDBFixture.personHandle)])
        #expect(ChatDBFixture.personHandle == WhatsAppFixture.saraPhone)

        let messages = MessagesCollector(chatDB: try ChatDBFixture.make(at: tmp()), userNames: [])
        let whatsApp = WhatsAppCollector(chatStorage: try WhatsAppFixture.make())
        let written = try await TriageService(store: store, sources: [messages, whatsApp]).run(personIds: [p.id])

        #expect(written == 1)
        let s = try #require(try store.signals(personId: p.id))
        #expect(s.interactions == ChatDBFixture.expectedInteractions + WhatsAppFixture.expectedInteractions)
        // Messages two days ago, WhatsApp nine: the merge keeps the Messages date.
        let last = try #require(s.lastContact)
        let newest = Date.now.addingTimeInterval(-ChatDBFixture.lastContactDaysAgo * 86_400)
        #expect(abs(last.timeIntervalSince(newest)) < 60)
    }

    /// Triage runs before anything has collected signals, so most of its rows are new ones. Such
    /// a row holds the two numbers and nothing else — and is dated `distantPast`, because
    /// nothing was collected for her and the pass that follows must not think otherwise.
    @Test func aPersonWithNoSignalRowGetsOneHoldingOnlyTheSweep() async throws {
        let store = try Store.inMemory()
        let p = Person(givenName: "Sara", familyName: "Ahmed")
        try store.upsertPeople([p], channels: [Channel(personId: p.id, kind: .phone, value: ChatDBFixture.personHandle, normalized: ChatDBFixture.personHandle)])
        let before = try store.signals(personId: p.id)
        #expect(before == nil)

        let messages = MessagesCollector(chatDB: try ChatDBFixture.make(at: tmp()), userNames: [])
        let written = try await TriageService(store: store, sources: [messages]).run(personIds: [p.id])
        #expect(written == 1)

        let s = try #require(try store.signals(personId: p.id))
        #expect(s.interactions == ChatDBFixture.expectedInteractions)
        #expect(s.lastContact != nil)
        #expect(s.aliases.isEmpty)
        #expect(s.honorifics.isEmpty)
        #expect(s.links.isEmpty)
        #expect(s.sources.isEmpty)
        #expect(s.collectedAt == .distantPast)
    }
}
