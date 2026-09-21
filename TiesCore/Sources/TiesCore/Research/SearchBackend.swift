import Foundation

/// A single organic result from a web search: its URL, title, and snippet text, exactly as
/// the backend returned them (not yet canonicalized or evidence-scored).
public struct SearchHit: Sendable, Hashable {
    public var url: String
    public var title: String
    public var snippet: String

    public init(url: String, title: String, snippet: String) {
        self.url = url
        self.title = title
        self.snippet = snippet
    }
}

/// Errors a `SearchBackend` can raise. `.challenge` signals the backend hit a bot-detection
/// wall (e.g. a CAPTCHA) and should be treated specially by callers (see `SearchProbe`, which
/// rethrows it so the scanner can back off instead of hammering the backend further).
///
/// `.unauthorized` and `.outOfCredit` are the two ways the *key* can be wrong rather than the
/// query. They are separate cases because the user fixes them differently — one by pasting a
/// better key, the other by paying for one — and because a key with no credit left used to
/// arrive as `.transport` and read as a quiet network.
public enum SearchBackendError: Error, Sendable, Equatable {
    case challenge
    case timeout
    case transport(String)
    case unauthorized
    case outOfCredit
}

extension SearchBackendError {
    /// True when the key, not this query, is what failed — so every remaining query will fail
    /// the same way. Callers stop asking instead of working through a list that cannot succeed:
    /// see `SearchProbe.run`, which rethrows these, and `Scanner`, which counts them and falls
    /// back to an engine that needs no key.
    public var isKeyProblem: Bool { self == .unauthorized || self == .outOfCredit }
}

/// The name to show a person for a backend id. The ids are internal — "pool" is the web-view
/// pool, which is DuckDuckGo as far as anyone reading a banner is concerned — so the translation
/// lives in one place rather than in every caption.
///
/// Every id that arrives here names one engine, and there is deliberately no entry for a
/// fan-out: `FanOutSearchBackend` reports its primary's id exactly so that a banner about a
/// refused key names the engine whose key it is, which is the only part of it anyone can act on.
public enum SearchBackendName {
    public static func display(_ id: String) -> String {
        switch id {
        case "tavily": return "Tavily"
        case "exa": return "Exa"
        case "duckduckgo", "pool": return "DuckDuckGo"
        default: return id.capitalized
        }
    }
}

/// A pluggable web-search provider. Implementations return at most 10 organic hits for a
/// single query string.
public protocol SearchBackend: Sendable {
    /// A short, stable identifier for this backend (e.g. "tavily", "duckduckgo").
    var id: String { get }

    func search(_ query: String) async throws -> [SearchHit]
}

/// Words engines put in the body when the key is fine but the balance is not. Checked because
/// no two engines agree on a status code for it, and several reuse a plain 400.
private let outOfCreditPhrases = ["credit", "quota", "usage limit", "insufficient"]

/// Maps a transport-level `HTTPError` onto the `SearchBackendError` a `SearchBackend` should
/// surface, so `TavilySearchBackend` and `ExaSearchBackend` share one mapping.
///
/// The credit statuses are read first, because they are the ones the engines disagree about:
/// 402 is the standard, Exa answers 432, and others answer an ordinary 4xx whose body is the
/// only place the words "insufficient credits" appear. An exhausted key that came back as
/// `.transport` looked exactly like a flaky network, which is the silence this change is about.
/// 401/403 then map to `.unauthorized`; anything else that isn't already a `SearchBackendError`
/// becomes `.transport` (or `.timeout` for an actual timeout).
func mapSearchHTTPError(_ error: Error) -> Error {
    guard let httpError = error as? HTTPError else { return error }
    switch httpError {
    case .status(let code, let body):
        if code == 402 || code == 432 {
            return SearchBackendError.outOfCredit
        }
        if (400..<500).contains(code) {
            let text = body.lowercased()
            if outOfCreditPhrases.contains(where: { text.contains($0) }) {
                return SearchBackendError.outOfCredit
            }
        }
        if code == 401 || code == 403 {
            return SearchBackendError.unauthorized
        }
        return SearchBackendError.transport("HTTP \(code): \(body)")
    case .rateLimited(let retryAfter):
        return SearchBackendError.transport("rate limited, retry after \(retryAfter)s")
    case .transport(let message):
        return SearchBackendError.transport(message)
    case .timeout:
        return SearchBackendError.timeout
    }
}
