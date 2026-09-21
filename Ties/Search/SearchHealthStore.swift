import Foundation
import Observation
import TiesCore

/// What the last real call to each search engine did, remembered between launches.
///
/// "Has a key" was never the same question as "works": a key with a trailing space, or one
/// pasted from another service, is non-empty and useless, and every screen showed the engine as
/// ready. One query answers it properly, and the answer is kept here so the pickers can say what
/// they know without asking the engine again.
///
/// A verdict is advisory and never a gate. `SearchBackendChoice.hasKey` still decides whether an
/// engine can be *chosen*; a `.refused` stored here only says that the one query we sent was
/// refused, and a single 403 can be a rate limit wearing the wrong status code. An engine the
/// user is locked out of choosing would be worse than one shown in red.
///
/// One `UserDefaults` row per engine, under `searchHealth.<engineId>`, rather than one blob for
/// all of them: a verdict about Tavily can't then be lost by a write about Exa, and a row whose
/// JSON no longer decodes simply reads as "not tested".
@MainActor
@Observable
final class SearchHealthStore {
    /// One engine's verdict and the moment it was reached. The date is stored because "working"
    /// from a week ago and "working" from a minute ago are different claims, and the row is
    /// what the Test button replaces rather than adds to.
    private struct Record: Codable {
        var health: SearchHealth
        var checkedAt: Date
    }

    static let defaultsPrefix = "searchHealth."

    /// The engines with a test running right now. A set rather than one id because the key
    /// sheet and the Settings tab can both be open, and each button has to know whether it is
    /// the one that is spinning.
    private(set) var testing: Set<String> = []

    /// Every verdict read back at launch and written through from then on. Held in memory as
    /// well as in `UserDefaults` so the dots redraw the moment a test lands — `@Observable`
    /// watches this dictionary, and nothing watches the defaults.
    private var records: [String: Record] = [:]

    /// Bumped whenever a stored verdict is thrown away. A test that was already in flight
    /// carries the number it started with and, finding it stale, keeps its answer to itself —
    /// otherwise a query still running when "Delete Everything" finished would put a row back
    /// that the user had just been promised was gone.
    ///
    /// One counter for every engine rather than one each: forgetting Tavily's verdict abandons
    /// a test of Exa running at the same moment, which cannot happen from any screen in the app
    /// (one key field is visible at a time) and costs nothing worse than a Test button coming
    /// back ready.
    private var epoch = 0

    private let defaults: UserDefaults
    private let client: any HTTPClient

    init(defaults: UserDefaults = .standard, client: any HTTPClient) {
        self.defaults = defaults
        self.client = client
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.defaultsPrefix) {
            guard let data = defaults.data(forKey: key),
                  let record = try? JSONDecoder().decode(Record.self, from: data) else { continue }
            records[String(key.dropFirst(Self.defaultsPrefix.count))] = record
        }
    }

    /// What the last test of this engine found, or `nil` if it has never been tested.
    func health(for id: String) -> SearchHealth? {
        records[id]?.health
    }

    /// When that verdict was reached, for a caption that wants to say how old it is.
    func checkedAt(for id: String) -> Date? {
        records[id]?.checkedAt
    }

    /// Whether a test of this engine is in flight.
    func isTesting(_ id: String) -> Bool {
        testing.contains(id)
    }

    /// Sends one query — the constant `"Ada Lovelace"`, never a contact's name — to `id` and
    /// keeps what comes back.
    ///
    /// An engine whose key is missing has nothing to test: `makeBackend` returns nothing for
    /// it, and the verdict already on file (if any) is left alone rather than overwritten with
    /// a guess. The button that calls this is disabled in that case anyway.
    func test(_ id: String) async {
        guard !testing.contains(id) else { return }
        testing.insert(id)
        defer { testing.remove(id) }

        guard let backend = AppModel.makeBackend(for: id, defaults: defaults, client: client) else { return }
        let started = epoch
        let health = await SearchHealthCheck.run(backend)
        // The key may have changed, or everything may have been deleted, while this was in the
        // air; and a cancelled test is one nobody is waiting for.
        guard started == epoch, !Task.isCancelled else { return }
        record(health, for: id)
    }

    /// Drops what is known about one engine. Called when its key changes: the verdict was about
    /// the old key, and "that key was refused" sitting under a freshly pasted one is a lie the
    /// user has no way to argue with.
    func forget(_ id: String) {
        guard records.removeValue(forKey: id) != nil else { return }
        epoch += 1
        defaults.removeObject(forKey: Self.defaultsPrefix + id)
    }

    /// Forgets every verdict, as part of "Delete Everything": which engines were tried, and how
    /// they answered, is part of what Ties put on this Mac.
    func clear() {
        records.removeAll()
        epoch += 1
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.defaultsPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func record(_ health: SearchHealth, for id: String) {
        let record = Record(health: health, checkedAt: .now)
        records[id] = record
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.defaultsPrefix + id)
    }
}
