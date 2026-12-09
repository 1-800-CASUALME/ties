import Foundation

/// When a person was last in touch, and how often in the last year — the two numbers Select
/// needs to sort an address book into tiers (triage design §3, §4).
///
/// Nothing else: no names, no words, no links. These are the fields `LocalSignals.publicSafe`
/// already strips before anything reaches a provider, so a tier is computed on this Mac and is
/// never part of a prompt (§8).
public struct Recency: Sendable, Equatable {
    /// The most recent message in either direction, or `nil` when there has never been one.
    public var lastContact: Date?
    /// Messages in the last 365 days, the window `LocalSignals.interactions` counts over.
    public var interactions: Int

    public init(lastContact: Date? = nil, interactions: Int = 0) {
        self.lastContact = lastContact
        self.interactions = interactions
    }

    /// The two stores' verdicts about one person, as one: the later contact and the combined
    /// count. A person reachable on both Messages and WhatsApp has talked as recently as the
    /// more recent of the two, and as often as both together.
    public func merged(with other: Recency) -> Recency {
        Recency(
            lastContact: [lastContact, other.lastContact].compactMap { $0 }.max(),
            interactions: interactions + other.interactions
        )
    }
}

/// A local store that can answer "who do you talk to" for everybody at once.
///
/// The triage pass runs in front of a screen the user is waiting on, so it may not walk the
/// address book person by person: each source is asked once, sweeps its store with a single
/// indexed query, and hands back a table the service looks people up in (design §3).
public protocol TriageSource: Sendable {
    /// The collector id ("messages", "whatsapp") the progress line names while this source is
    /// being swept, and the one `SourceCollector` already answers with.
    var id: String { get }
    /// Keys are lowercased handles as the store knows them (E.164 phones and emails for Messages,
    /// JIDs for WhatsApp — `handles(for:)` maps a person's channels to them).
    func triage() async throws -> [String: Recency]
    func handles(for channels: [Channel]) -> [String]
}

/// Runs every triage source once and writes what they found to the `signal` rows of the people
/// the caller named (design §3).
///
/// A source that throws is skipped rather than fatal: Full Disk Access refused, or WhatsApp not
/// installed, means the screen has less to say about some people — a tier degrades to Thin or
/// Unknown — not that triage failed.
public struct TriageService: Sendable {
    private let store: Store
    private let sources: [any TriageSource]

    public init(store: Store, sources: [any TriageSource]) {
        self.store = store
        self.sources = sources
    }

    /// Writes lastContact/interactions for every person with a handle in any source. Returns how
    /// many people got a value. Sources that throw are skipped (Full Disk Access refused → less
    /// data, not a failure).
    public func run(personIds: [String]) async throws -> Int {
        guard !personIds.isEmpty else { return 0 }
        let channels = try store.channelsByPerson(ids: personIds)

        var byPerson: [String: Recency] = [:]
        for source in sources {
            // One sweep per store, whatever the size of the batch.
            guard let sweep = try? await source.triage(), !sweep.isEmpty else { continue }
            for personId in personIds {
                var found: Recency?
                // A person with two numbers on one card is one person: their handles are summed
                // here, not counted twice as two people.
                for handle in Set(source.handles(for: channels[personId] ?? [])) {
                    guard let recency = sweep[handle] else { continue }
                    found = found.map { $0.merged(with: recency) } ?? recency
                }
                guard let found else { continue }
                byPerson[personId] = byPerson[personId].map { $0.merged(with: found) } ?? found
            }
        }

        // A run the caller has walked away from must not look like a finished one: the sweeps
        // above are the slow part, and a cancellation that arrived during them would otherwise
        // be reported as a pass that simply found nobody.
        try Task.checkCancellation()

        // Stable order, so a pass over the same stores writes the same rows in the same order.
        let rows = byPerson.keys.sorted().map { (personId: $0, recency: byPerson[$0] ?? Recency()) }
        try store.upsertRecencyBatch(rows)
        return rows.count
    }
}
