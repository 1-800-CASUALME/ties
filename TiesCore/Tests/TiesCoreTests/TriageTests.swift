import Testing
import Foundation
@testable import TiesCore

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
}
