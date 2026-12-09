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
    static let defaultsPrefix = "searchHealth."

    /// The engines with a test running right now. A set rather than one id because the key
    /// sheet and the Settings tab can both be open, and each button has to know whether it is
    /// the one that is spinning.
    private(set) var testing: Set<String> = []

    /// Every verdict read back at launch and written through from then on, and the rule that
    /// decides whether one landing late is still about the key in the field. Held in memory as
    /// well as in `UserDefaults` so the dots redraw the moment a test lands — `@Observable`
    /// watches this property, and nothing watches the defaults. The rule itself lives in
    /// `TiesCore` because it is the part of this with a test.
    private var ledger = SearchHealthLedger()

    private let defaults: UserDefaults
    private let client: any HTTPClient

    init(defaults: UserDefaults = .standard, client: any HTTPClient) {
        self.defaults = defaults
        self.client = client
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.defaultsPrefix) {
            guard let data = defaults.data(forKey: key),
                  let record = try? JSONDecoder().decode(SearchHealthLedger.Record.self, from: data)
            else { continue }
            ledger.restore(record, for: String(key.dropFirst(Self.defaultsPrefix.count)))
        }
    }

    /// What the last test of this engine found, or `nil` if it has never been tested.
    func health(for id: String) -> SearchHealth? {
        ledger.health(for: id)
    }

    /// When that verdict was reached, for a caption that wants to say how old it is.
    func checkedAt(for id: String) -> Date? {
        ledger.checkedAt(for: id)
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
        let started = ledger.generation
        let health = await SearchHealthCheck.run(backend)
        // The key may have changed, or everything may have been deleted, while this was in the
        // air — `store` refuses a verdict from before that; and a cancelled test is one nobody
        // is waiting for.
        guard !Task.isCancelled, let record = ledger.store(health, for: id, startedAt: started) else { return }
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.defaultsPrefix + id)
    }

    /// Where the ledger's clock stands, for a caller about to use an engine for real — a scan —
    /// to hand back with what it learns, under the same rule a test's verdict answers to.
    var generation: Int { ledger.generation }

    /// Files what a scan learned the hard way: the engine refused the key, or had no credit
    /// left on it. The same verdict the Test button would have reached, so the picker's dot
    /// turns red and Settings › Research says "That key was refused." beside the field to fix.
    /// Refused, like a test's, if the key changed or everything was deleted while the scan ran.
    func note(_ refusal: KeyRefusal, startedAt generation: Int) {
        let health: SearchHealth = refusal.outOfCredit ? .outOfCredit : .refused
        guard let record = ledger.store(health, for: refusal.engineId, startedAt: generation),
              let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.defaultsPrefix + refusal.engineId)
    }

    /// Drops what is known about one engine, and abandons any test of it in flight. Called when
    /// its key changes: the verdict was about the old key, and "that key was refused" sitting
    /// under a freshly pasted one is a lie the user has no way to argue with.
    func forget(_ id: String) {
        ledger.forget(id)
        defaults.removeObject(forKey: Self.defaultsPrefix + id)
    }

    /// Forgets every verdict, as part of "Delete Everything": which engines were tried, and how
    /// they answered, is part of what Ties put on this Mac.
    func clear() {
        ledger.clear()
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.defaultsPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
