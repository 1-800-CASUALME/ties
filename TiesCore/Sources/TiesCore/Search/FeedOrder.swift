import Foundation

/// Who the Discover feed shows, and in what order (§4 of the dashboard design).
///
/// A grid answers "show me everyone"; the feed answers "who should I be thinking about", which is
/// a ranking and therefore something that can be got wrong quietly. It lives here, over plain ids,
/// so it can be tested without a window: the view's job is to look people up, not to decide.
public enum FeedOrder {
    /// How recently a profile has to have been written to count as newly extracted. A day, so a
    /// scan finished this morning still has somewhere to be seen this evening.
    public static let freshWindow: TimeInterval = 24 * 60 * 60

    public static func isRecent(_ extractedAt: Date, now: Date = .now) -> Bool {
        extractedAt > now.addingTimeInterval(-freshWindow)
    }

    /// The same question asked of a person who may not have been written up at all, which is what
    /// a card has in its hand. Somebody with no profile is not newly extracted.
    public static func isRecent(_ profile: Profile?, now: Date = .now) -> Bool {
        profile.map { isRecent($0.extractedAt, now: now) } ?? false
    }

    /// The feed's order, in bands: whoever answers the question currently in the search field,
    /// then the people worth reconnecting with, then whoever a scan has just written up, then
    /// whoever's match is still waiting on a decision. Each person appears once, at the highest
    /// band they qualified for, and nobody outside `pool` appears at all.
    ///
    /// - Parameters:
    ///   - pool: the people the feed is allowed to show, in the order the window holds them.
    ///   - askResults: the ids the question ranked, best first; empty when nothing was asked.
    ///   - reconnect: the Reconnect order the window already worked out.
    ///   - extractedAt: when each person's profile was written, for the "just extracted" band.
    ///   - pending: the people whose best candidate is still unresolved.
    ///   - narrowedByQuery: whether `pool` is what survived a search-field filter rather than the
    ///     whole list. When it is, everything that survived belongs in the feed and trails the
    ///     bands — a person who is researched, recently talked to and settled is in no band at
    ///     all, and answering their name with "research someone and they show up here" tells the
    ///     user that somebody the app just found does not exist.
    public static func ids(
        pool: [String],
        askResults: [String] = [],
        reconnect: [String] = [],
        extractedAt: [String: Date] = [:],
        pending: [String] = [],
        narrowedByQuery: Bool = false,
        now: Date = .now
    ) -> [String] {
        let allowed = Set(pool)
        var seen: Set<String> = []
        var ordered: [String] = []

        func add(_ ids: [String]) {
            for id in ids where allowed.contains(id) {
                guard seen.insert(id).inserted else { continue }
                ordered.append(id)
            }
        }

        add(askResults)
        add(reconnect)
        add(justExtracted(pool: pool, extractedAt: extractedAt, now: now))
        add(pending)
        if narrowedByQuery { add(pool) }
        return ordered
    }

    /// People a scan has written up in the last day, newest first.
    private static func justExtracted(
        pool: [String],
        extractedAt: [String: Date],
        now: Date
    ) -> [String] {
        pool
            .compactMap { id in extractedAt[id].map { (id: id, at: $0) } }
            .filter { isRecent($0.at, now: now) }
            .sorted { $0.at > $1.at }
            .map(\.id)
    }
}
