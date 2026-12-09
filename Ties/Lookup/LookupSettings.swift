import Foundation
import TiesCore

/// Where the lookup slot's settings live, and how a provider is built out of them.
///
/// Lookup is the one source that leaves this Mac, so it is the one source that is off until the
/// user has chosen a service and given it a key: everything here answers "not set up" rather
/// than guessing a default, and `makeProvider` returns `nil` until there is something real to
/// call. The keys themselves are never in `UserDefaults` — they are in the Keychain, under
/// accounts `LookupCatalog` names.
enum LookupSettings {
    static let providerKey = "lookup.providerId"
    /// One endpoint per service, keyed by its catalogue id: choosing one described service and
    /// then another must not have the second quietly inherit the first one's URL.
    static let configKeyPrefix = "lookup.config."
    /// Where the single described endpoint lived before there was more than one of them.
    static let legacyConfigKey = "lookup.customConfig"
    static let budgetKey = "lookup.budget"

    /// How many numbers one pass may ask about before it stops. A lookup is billed per call and
    /// an address book is long; 250 is a few dollars at the usual rates rather than a few
    /// hundred, and the stepper in Settings moves it.
    static let defaultBudget = 250
    static let budgetRange = 25...5000

    static func selectedId(_ defaults: UserDefaults = .standard) -> String? {
        guard let id = defaults.string(forKey: providerKey), LookupCatalog.spec(id) != nil else { return nil }
        return id
    }

    static func setSelectedId(_ id: String?, _ defaults: UserDefaults = .standard) {
        if let id { defaults.set(id, forKey: providerKey) } else { defaults.removeObject(forKey: providerKey) }
    }

    // MARK: - Services the catalogue no longer has

    /// The retired services whose endpoint has already been copied across to Custom. A note
    /// about the offer, not about the data: the endpoint itself is left exactly where it is.
    static let adoptedRetiredKey = "lookup.retired.adopted"

    /// The services this build's catalogue has no row for that still have an endpoint saved
    /// under them — rows dropped while somebody was using them.
    ///
    /// Read off the saved endpoints rather than off `lookup.providerId`, because the pointer is
    /// not what is stranded. Tapping any tile moves the pointer, and deriving the notice from it
    /// meant one tap — a mis-tap, or the obvious response to a notice that says Custom does the
    /// same job and sits right above the Custom tile — withdrew the only offer to get a saved
    /// endpoint back and left a terminal as the way to reach it. What was saved outlives the
    /// choice, so what was saved is what is asked, and the offer stands until it is taken.
    static func retiredIds(_ defaults: UserDefaults = .standard) -> [String] {
        LookupCatalog.retiredIds(
            inKeys: defaults.dictionaryRepresentation().keys,
            prefix: configKeyPrefix,
            adopted: Set(defaults.stringArray(forKey: adoptedRetiredKey) ?? [])
        )
    }

    /// Whether this service still has anything of the user's on this Mac: an endpoint written
    /// down for it, a key saved for it, or both. A row leaving the catalogue deletes neither —
    /// what was typed and what was paid for outlive the row that asked for them.
    static func hasSavedSomething(for id: String, _ defaults: UserDefaults = .standard) -> Bool {
        if defaults.data(forKey: configKeyPrefix + id) != nil { return true }
        if id == LookupCatalog.customId, defaults.data(forKey: legacyConfigKey) != nil { return true }
        return Keychain.get(account: LookupCatalog.secretAccount(id))?.isEmpty == false
    }

    /// Copies a retired service's endpoint — and its key, if Custom hasn't got one of its own —
    /// across to Custom, and makes Custom the choice.
    ///
    /// A copy rather than a move: nothing under the old id is removed, so a build that brings
    /// the row back, or a user who decides against this, finds everything where they left it.
    /// The endpoint is carried as the bytes it was stored as rather than decoded and re-encoded,
    /// so a field written by a build that knew more than this one survives the trip. The key is
    /// copied only into an empty slot, because a key already in Custom belongs to whatever
    /// Custom was pointed at and is not this function's to stand on.
    ///
    /// The caller decides whether to ask first; `hasSavedSomething(for:)` on Custom is the
    /// question, because an endpoint typed there is exactly as much the user's as this one.
    ///
    /// - Throws: whatever the Keychain refused the key with. By then the endpoint has been
    ///   copied and Custom is the choice — that much has happened and the caller should say so —
    ///   but the adoption is deliberately not recorded, so the offer stays up and can be taken
    ///   again. An endpoint that arrives without its key is the silent 401 this copy exists to
    ///   prevent, and it must not pass for a success.
    static func adoptRetired(_ id: String, _ defaults: UserDefaults = .standard) throws {
        let custom = LookupCatalog.customId
        if let endpoint = defaults.data(forKey: configKeyPrefix + id) {
            defaults.set(endpoint, forKey: configKeyPrefix + custom)
        }
        setSelectedId(custom, defaults)
        if Keychain.get(account: LookupCatalog.secretAccount(custom))?.isEmpty != false,
           let key = Keychain.get(account: LookupCatalog.secretAccount(id)), !key.isEmpty {
            try Keychain.set(key, account: LookupCatalog.secretAccount(custom))
        }
        var adopted = defaults.stringArray(forKey: adoptedRetiredKey) ?? []
        guard !adopted.contains(id) else { return }
        adopted.append(id)
        defaults.set(adopted, forKey: adoptedRetiredKey)
    }

    static func budget(_ defaults: UserDefaults = .standard) -> Int {
        let stored = defaults.integer(forKey: budgetKey)
        return budgetRange.contains(stored) ? stored : defaultBudget
    }

    static func setBudget(_ value: Int, _ defaults: UserDefaults = .standard) {
        defaults.set(min(max(value, budgetRange.lowerBound), budgetRange.upperBound), forKey: budgetKey)
    }

    /// What this service has been told about its endpoint: what the user typed, or an empty
    /// form until they have typed anything.
    static func config(for id: String, _ defaults: UserDefaults = .standard) -> CustomLookupConfig {
        if let data = defaults.data(forKey: configKeyPrefix + id),
           let config = try? JSONDecoder().decode(CustomLookupConfig.self, from: data) {
            return config
        }
        // The 0.2.1 key, before endpoints were per service. Read once, so a URL typed then is
        // still there now.
        if id == LookupCatalog.customId,
           let data = defaults.data(forKey: legacyConfigKey),
           let config = try? JSONDecoder().decode(CustomLookupConfig.self, from: data) {
            return config
        }
        return CustomLookupConfig()
    }

    static func setConfig(_ config: CustomLookupConfig, for id: String, _ defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: configKeyPrefix + id)
    }

    /// The chosen service, ready to call, or `nil` when nothing is set up. Reading the Keychain
    /// here rather than holding the key in memory keeps it out of the model — and out of a crash
    /// report.
    static func makeProvider(client: any HTTPClient, defaults: UserDefaults = .standard) -> (any LookupProvider)? {
        guard let id = selectedId(defaults) else { return nil }
        let secret = Keychain.get(account: LookupCatalog.secretAccount(id))

        guard let spec = LookupCatalog.spec(id) else { return nil }
        if spec.usesCustomEndpoint {
            let config = config(for: id, defaults)
            // A described service is an empty form until somebody types a URL into it, and an
            // empty form has nothing to call.
            guard config.isUsable else { return nil }
            return CustomLookupProvider(id: id, config: config, key: secret, client: client)
        }

        switch id {
        case LookupCatalog.twilioId:
            guard let sid = Keychain.get(account: LookupCatalog.identifierAccount(id)), !sid.isEmpty,
                  let token = secret, !token.isEmpty
            else { return nil }
            return TwilioLookupProvider(accountSID: sid, authToken: token, client: client)
        default:
            return nil
        }
    }

    /// Whether a provider could be built right now, which is what decides the Lookup row's
    /// status. Deliberately the same question `makeProvider` answers, asked without building
    /// anything, so the row can never say ready while a pass finds nothing to call.
    static func isConfigured(_ defaults: UserDefaults = .standard) -> Bool {
        makeProvider(client: URLSessionHTTPClient(), defaults: defaults) != nil
    }

    /// Forgets the choice, the custom endpoint and the budget. The keys themselves go with
    /// `Keychain.deleteAll()`, which "Delete Everything" already calls.
    static func clear(_ defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("lookup.") {
            defaults.removeObject(forKey: key)
        }
    }
}
