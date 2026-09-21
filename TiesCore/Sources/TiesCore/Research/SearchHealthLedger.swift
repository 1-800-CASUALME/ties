import Foundation

/// What is known about each search engine, and the one rule that decides whether a verdict is
/// still worth keeping when it finally arrives.
///
/// Split out of the app's `SearchHealthStore`, which keeps the `UserDefaults` rows, the spinner
/// and the engine-building: none of that can be tested here, and this can. A `SearchHealthCheck`
/// takes a real round trip, and the key it was sent with can be edited, replaced or deleted
/// while it is in the air — so "is this answer still about the key in the field?" is a rule, and
/// a rule needs a test.
public struct SearchHealthLedger: Sendable, Equatable {
    /// One engine's verdict and the moment it was reached. The date is stored because "working"
    /// from a week ago and "working" from a minute ago are different claims, and the row is what
    /// a test replaces rather than adds to.
    public struct Record: Codable, Sendable, Equatable {
        public var health: SearchHealth
        public var checkedAt: Date

        public init(health: SearchHealth, checkedAt: Date) {
            self.health = health
            self.checkedAt = checkedAt
        }
    }

    private var records: [String: Record] = [:]

    /// Bumped whenever anything on file is thrown away. A test that was already in flight
    /// carries the number it started with and, finding it stale, keeps its answer to itself.
    ///
    /// One counter for every engine rather than one each: forgetting Tavily's verdict abandons a
    /// test of Exa running at the same moment, which cannot happen from any screen in the app
    /// (one key field is visible at a time) and costs nothing worse than a Test button coming
    /// back ready.
    public private(set) var generation = 0

    public init() {}

    /// What the last test of this engine found, or `nil` if it has never been tested.
    public func health(for id: String) -> SearchHealth? { records[id]?.health }

    /// When that verdict was reached, for a caption that wants to say how old it is.
    public func checkedAt(for id: String) -> Date? { records[id]?.checkedAt }

    /// Puts a row back as it was read from storage at launch. Not a new verdict, so it does not
    /// answer to `generation` — there is nothing in flight before the app has started.
    public mutating func restore(_ record: Record, for id: String) {
        records[id] = record
    }

    /// Files a verdict from a test that began at `generation`, or refuses it because something
    /// was thrown away in the meantime and the verdict is about a key nobody is asking about any
    /// more. Returns the row that was stored, for the caller to persist, or `nil` if it was
    /// refused.
    @discardableResult
    public mutating func store(
        _ health: SearchHealth,
        for id: String,
        checkedAt: Date = .now,
        startedAt generation: Int
    ) -> Record? {
        guard generation == self.generation else { return nil }
        let record = Record(health: health, checkedAt: checkedAt)
        records[id] = record
        return record
    }

    /// Drops what is known about one engine, and abandons any test of it that is in flight.
    ///
    /// Called when the key changes: the verdict was about the old key, and "that key was
    /// refused" sitting under a freshly pasted one is a lie the user has no way to argue with.
    ///
    /// The generation moves whether or not there was a row to drop. An engine being tested for
    /// the *first* time is exactly the case with no row — and exactly the case where a verdict
    /// about the key that was in the field a moment ago would land under the one just pasted,
    /// which is the whole reason this method exists.
    public mutating func forget(_ id: String) {
        generation += 1
        records.removeValue(forKey: id)
    }

    /// Forgets every verdict, as part of "Delete Everything": which engines were tried, and how
    /// they answered, is part of what Ties put on this Mac.
    public mutating func clear() {
        generation += 1
        records.removeAll()
    }
}
