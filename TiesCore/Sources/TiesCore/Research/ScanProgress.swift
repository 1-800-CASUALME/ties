import Foundation

/// A snapshot of a `Scanner` run's progress, streamed to observers (e.g. the UI) as each
/// person finishes or the scanner starts waiting out a search-backend challenge.
public struct ScanProgress: Sendable, Equatable {
    /// Number of people finished so far. A person counts as finished whether their probes all
    /// succeeded, some failed, or the person-level scan itself failed.
    public var completed: Int
    /// Total number of people in this scan run.
    public var total: Int
    /// Display name of the person this event concerns: the one just finished, or the one about
    /// to be researched.
    public var currentName: String?
    /// Set (to a backend name, e.g. "DuckDuckGo") while a probe is backing off after that
    /// backend returned a challenge/CAPTCHA response; `nil` at every other time.
    public var waitingFor: String?
    /// `true` only on the final event of the stream, once every person has finished (or the
    /// scan was cancelled and no more will be scheduled).
    public var finished: Bool
    /// What is happening for `currentName` right now, in words for a caption: a probe's
    /// `displayName` such as "the web" or "GitHub". `nil` between people and on the final event.
    public var stage: String?
    /// The probes already finished for `currentName`, in order, by `displayName`. Empty until
    /// the first one completes; reset for every person.
    public var finishedStages: [String]
    /// A run-level warning worth showing above the progress, e.g. that web search has been
    /// switched off after repeated challenges. `nil` when there is nothing to say.
    public var notice: String?
    /// The search engine that refused the run's key, once it has — carried on every later
    /// event and on the final one, so a screen can stop at the end of the run and say which key
    /// to fix instead of moving on as though the web had answered. `nil` while every key works.
    public var keyRefusal: KeyRefusal?

    public init(
        completed: Int,
        total: Int,
        currentName: String? = nil,
        waitingFor: String? = nil,
        finished: Bool = false,
        stage: String? = nil,
        finishedStages: [String] = [],
        notice: String? = nil,
        keyRefusal: KeyRefusal? = nil
    ) {
        self.completed = completed
        self.total = total
        self.currentName = currentName
        self.waitingFor = waitingFor
        self.finished = finished
        self.stage = stage
        self.finishedStages = finishedStages
        self.notice = notice
        self.keyRefusal = keyRefusal
    }
}

/// A search engine that would not take the key it was given: which engine, whether it said the
/// key was wrong or merely out of credit, and where the searches went instead.
///
/// Structured rather than left in the notice's words, because the Scan screen decides from it
/// whether a finished run is a success it can move on from, and Settings marks the engine's key
/// as refused from it. Matching on a sentence for either would break the day the sentence did.
public struct KeyRefusal: Sendable, Equatable {
    /// The engine whose key was refused, by id ("tavily", "exa").
    public var engineId: String
    /// True when the engine took the key but said there was no credit left on it.
    public var outOfCredit: Bool
    /// The engine the searches went to instead, by id, or `nil` when there was none and the
    /// people it would have searched were left for another run.
    public var fallbackId: String?

    public init(engineId: String, outOfCredit: Bool, fallbackId: String?) {
        self.engineId = engineId
        self.outOfCredit = outOfCredit
        self.fallbackId = fallbackId
    }

    /// The engine's name the way the picker shows it.
    public var engine: String { SearchBackendName.display(engineId) }

    /// The one line for the banner over the progress.
    public var notice: String {
        Scanner.keyRefusedNotice(
            engine: engine,
            fallback: fallbackId.map(SearchBackendName.display),
            outOfCredit: outOfCredit
        )
    }
}
