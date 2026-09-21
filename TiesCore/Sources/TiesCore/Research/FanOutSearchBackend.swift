import Foundation

/// Two search backends asked at once, their answers merged into one ranking.
///
/// The engines are good at different people: Exa finds someone from a description when the name
/// is ambiguous, Tavily is better at fresh, news-shaped pages, DuckDuckGo knows the obvious
/// profile pages and costs nothing. On a hard person — a common name, no employer — the answer
/// is in the second engine, and a caller that only ever asks one never sees it.
///
/// Merging is not concatenation. `RankFusion.rrf` already blends ranked lists whose scores
/// aren't on comparable scales, and a hit's canonical URL is its id, so a URL that both engines
/// returned at rank 3 outranks one that a single engine put first. That is the point: two
/// independent engines agreeing on a profile is evidence in a way one engine's confidence is
/// not. Fusing by URL deduplicates for free.
///
/// It is a `SearchBackend` itself, so `SearchProbe`, `Scanner` and everything downstream stay
/// exactly as they are — the same trick `SearchPool` plays.
public struct FanOutSearchBackend: SearchBackend {
    /// The chosen engine's id, rather than an id of this backend's own.
    ///
    /// Only the primary's failures escape `search(_:)`, so the primary is who any report about
    /// this backend is really about. An id of its own made the one sentence that matters read
    /// *"two engines refused your key. Continuing with DuckDuckGo."*: it named no engine the
    /// user could go and fix, and it credited the refusal to the free engine, which has no key
    /// to refuse and was already being asked. A second opinion is how the chosen engine is
    /// asked, not another engine to blame.
    public var id: String { primary.id }

    /// The engine the user chose. Its failures are the ones the caller hears about.
    private let primary: any SearchBackend
    /// The second opinion. A silent one is worth no less than the first engine alone.
    private let secondary: any SearchBackend

    public init(primary: any SearchBackend, secondary: any SearchBackend) {
        self.primary = primary
        self.secondary = secondary
    }

    public func search(_ query: String) async throws -> [SearchHit] {
        // Both at once: fanning out is only worth doing if it costs one query's wall clock
        // rather than two.
        async let primaryOutcome = Self.attempt(primary, query)
        async let secondaryOutcome = Self.attempt(secondary, query)
        let first = await primaryOutcome
        let second = await secondaryOutcome

        let primaryHits: [SearchHit]
        switch first {
        case .success(let hits):
            primaryHits = hits
        case .failure(let error):
            // A bot wall or a refused key is the caller's business — `SearchProbe` rethrows it
            // and the scanner acts on it. Burying it under whatever the spare engine happened
            // to find would put back exactly the silence this change removes.
            if let backendError = error as? SearchBackendError,
               backendError == .challenge || backendError.isKeyProblem {
                throw backendError
            }
            // With nothing from either engine there is no search to report, and the reason the
            // caller gets is the chosen engine's rather than the spare's.
            if case .failure = second { throw error }
            primaryHits = []
        }
        // One engine down is one fewer opinion, not a failed search.
        let secondaryHits = (try? second.get()) ?? []

        return Self.fuse(primary: primaryHits, secondary: secondaryHits)
    }

    /// Runs one backend and keeps its failure rather than throwing it, so the other engine's
    /// answer is still in hand when it comes to deciding what a failure means.
    private static func attempt(_ backend: any SearchBackend, _ query: String) async -> Result<[SearchHit], any Error> {
        do {
            return .success(try await backend.search(query))
        } catch {
            return .failure(error)
        }
    }

    /// Reciprocal rank fusion over the two lists of URLs, rebuilt into hits. The first hit seen
    /// for a URL — the primary's, when both engines have it — supplies the title and snippet,
    /// because that is the text the chosen engine wrote about the page.
    private static func fuse(primary: [SearchHit], secondary: [SearchHit]) -> [SearchHit] {
        var byURL: [String: SearchHit] = [:]
        for hit in primary + secondary {
            let url = fusionKey(hit.url)
            if byURL[url] == nil { byURL[url] = hit }
        }
        let ranked = RankFusion.rrf([
            primary.map { fusionKey($0.url) },
            secondary.map { fusionKey($0.url) },
        ])
        return ranked.compactMap { byURL[$0.id] }
    }

    /// `ProbeFinding.canonical`, minus the scheme and any trailing slash. One engine routinely
    /// returns a page as `http://a.com` and the other as `https://a.com/`; two engines agreeing
    /// is the whole signal fusion exists to read, so it must not be lost to a scheme. The extra
    /// flattening stays here rather than in `canonical`, which is the identity URL findings are
    /// stored and grouped under and has to keep its scheme.
    private static func fusionKey(_ url: String) -> String {
        var key = ProbeFinding.canonical(url)
        for scheme in ["https://", "http://"] where key.hasPrefix(scheme) {
            key.removeFirst(scheme.count)
        }
        if key.count > 1, key.hasSuffix("/") { key.removeLast() }
        return key
    }
}
