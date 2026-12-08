import Foundation

/// Wire protocol used to talk to a provider.
public enum Transport: String, Codable, Sendable {
    case appleFoundation, openAIChat, anthropic, claudeCLI, codexCLI, geminiCLI
}

/// Where and how a provider runs, used to group the catalogue for display.
public enum ProviderTier: String, Codable, Sendable {
    case onDevice, freeCloud, cli, local, paidCloud, custom
}

/// Which of a provider's models a job wants: the small one for the easy, frequent calls
/// (extracting an easy person, expanding a query, checking facts) or the large one for the
/// calls that need reasoning (a hard person, the candidate judge, a draft the user asked for).
/// A provider with only one model maps both roles to it.
public enum ProviderRole: String, Codable, Sendable, CaseIterable {
    case fast, deep
}

/// How `ProviderDetector` checks whether a provider is usable on this Mac.
public enum DetectRule: Sendable, Hashable {
    /// On-device Apple Intelligence.
    case appleIntelligence
    /// An app bundle name (e.g. `"Jan.app"`), checked at `/Applications/<name>` and
    /// `~/Applications/<name>`.
    case appBundle(String)
    /// A CLI executable name (e.g. `"claude"`), resolved via the login shell's `PATH`
    /// and a few well-known install locations.
    case executable(String)
    /// A local HTTP server health/status URL, probed with a short-timeout GET.
    case http(String)
}

/// Static description of one AI provider in the catalogue: how to reach it, what it costs,
/// and how to detect whether it is already available on this Mac.
public struct ProviderSpec: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    /// Asset name in `ProviderLogos` (equal to `id` for every catalogue entry).
    public let logo: String
    public let transport: Transport
    public let tier: ProviderTier
    public let defaultBaseURL: String?
    /// The `.deep` model, and the only model where `defaultFastModel` is `nil`.
    public let defaultModel: String?
    /// The `.fast` model, or `nil` when the provider has no smaller one worth routing to.
    public let defaultFastModel: String?
    /// The models this provider documents today that are worth offering beside the model
    /// fields, strongest first. A shortcut, never a limit: any model id can still be typed.
    public let models: [String]
    public let apiKeyURL: String?
    public let detect: DetectRule?
    public let needsAPIKey: Bool
    public let supportsJSONSchema: Bool

    public init(
        id: String,
        name: String,
        logo: String,
        transport: Transport,
        tier: ProviderTier,
        defaultBaseURL: String? = nil,
        defaultModel: String? = nil,
        defaultFastModel: String? = nil,
        models: [String] = [],
        apiKeyURL: String? = nil,
        detect: DetectRule? = nil,
        needsAPIKey: Bool = true,
        supportsJSONSchema: Bool = true
    ) {
        self.id = id
        self.name = name
        self.logo = logo
        self.transport = transport
        self.tier = tier
        self.defaultBaseURL = defaultBaseURL
        self.defaultModel = defaultModel
        self.defaultFastModel = defaultFastModel
        self.models = models
        self.apiKeyURL = apiKeyURL
        self.detect = detect
        self.needsAPIKey = needsAPIKey
        self.supportsJSONSchema = supportsJSONSchema
    }
}

/// Per-provider user overrides (custom base URL/model/headers), persisted as JSON in
/// `UserDefaults` under the key `"providerConfigs"`.
///
/// `model` predates roles and stays as the single-model override: a config saved before
/// routing existed keeps working untouched, and it wins over the catalogue's per-role
/// defaults for both roles. `fastModel`/`deepModel` override one role each. Every new field
/// is optional so old JSON still decodes.
public struct ProviderConfig: Codable, Sendable, Hashable {
    public var id: String
    public var baseURL: String?
    public var model: String?
    public var fastModel: String?
    public var deepModel: String?
    /// Whether easy people go to the fast model; `nil` means on.
    public var routing: Bool?
    public var extraHeaders: [String: String]

    public init(
        id: String,
        baseURL: String? = nil,
        model: String? = nil,
        fastModel: String? = nil,
        deepModel: String? = nil,
        routing: Bool? = nil,
        extraHeaders: [String: String] = [:]
    ) {
        self.id = id
        self.baseURL = baseURL
        self.model = model
        self.fastModel = fastModel
        self.deepModel = deepModel
        self.routing = routing
        self.extraHeaders = extraHeaders
    }
}

extension ProviderConfig {
    /// This config without the values the catalogue has retired for its provider, and without a
    /// base URL that only repeats the current default.
    ///
    /// A cleared field falls back to the catalogue, which is the point: the stored copy of an old
    /// default is what kept a shut-down model or an old host in use after the catalogue moved
    /// on. A value the user chose that was never a default is kept, whatever it is.
    public func droppingRetiredDefaults(spec: ProviderSpec) -> ProviderConfig {
        let retired = ProviderCatalog.retiredDefaults[spec.id] ?? []
        func keep(_ value: String?) -> String? {
            guard let value else { return nil }
            return retired.contains(value.trimmingCharacters(in: .whitespacesAndNewlines)) ? nil : value
        }
        var config = self
        config.model = keep(model)
        config.fastModel = keep(fastModel)
        config.deepModel = keep(deepModel)
        config.baseURL = keep(baseURL)
        if let baseURL = config.baseURL, baseURL == spec.defaultBaseURL {
            config.baseURL = nil
        }
        return config
    }
}
