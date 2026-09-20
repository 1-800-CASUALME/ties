import Foundation

/// How much reasoning one person's extraction is likely to need, decided before any model is
/// called.
///
/// The signal falls out of work that already ran: `CandidateScorer` scored and sorted the
/// person's identities, the probes attached evidence, the scan collected pages. A person whose
/// best candidate is clear, whose evidence agrees with itself, whose pages are a readable
/// amount and whose name is distinctive is `.easy` and goes to the fast model; anyone else is
/// `.hard` and goes to the deep one. Nothing here is a model call, so the decision is free.
public enum Difficulty: String, Sendable, Equatable {
    case easy, hard
}

/// The verdict with the rules that produced it, in words the dashboard can show beside the
/// person ("two candidates 0.4 apart"). An `.easy` report has no reasons.
public struct DifficultyReport: Sendable, Equatable {
    public var difficulty: Difficulty
    public var reasons: [String]

    public init(difficulty: Difficulty, reasons: [String]) {
        self.difficulty = difficulty
        self.reasons = reasons
    }
}

extension Difficulty {
    /// The score below which a lone candidate is not settled — the same 3.0 gate
    /// `CandidateJudge` uses to decide a person is worth asking about.
    public static let confidentScore = 3.0
    /// Two candidates closer than this are two identities the scorer could not separate.
    public static let closeMargin = 1.0
    /// More pages than this is a long prompt with more to get wrong.
    public static let manyPages = 6
    /// More prompt text than this, likewise. Measured over everything a page contributes to
    /// the prompt, not just its body — see `characters(in:)`.
    public static let manyCharacters = 20_000
    /// A single page contributing less prompt text than this is too little to reason over and
    /// easy to hallucinate past.
    public static let thinCharacters = 300

    /// Names so frequent that a web search for them is a namesake problem no scorer settles.
    /// Every token of the normalised name must be in here for the rule to fire: "John Smith"
    /// is common, "John Farouk" is not.
    static let commonNames: Set<String> = [
        "mohammed", "mohamed", "muhammad", "ahmed", "ahmad", "ali", "omar", "khalid", "abdullah",
        "hassan", "hussein", "ibrahim", "youssef", "sara", "sarah", "fatima", "noura",
        "john", "james", "david", "michael", "smith", "jones", "williams", "brown", "taylor",
        "lee", "wang", "li", "kim", "garcia", "martin",
    ]

    /// Judges one person from what the scan already knows. `evidence` is the best candidate's
    /// (evidence for other candidates is ignored); `pages` are the ones the model will be sent.
    public static func of(
        person: Person,
        candidates: [Candidate],
        evidence: [Evidence],
        pages: [SourcePage]
    ) -> DifficultyReport {
        var reasons: [String] = []

        let best = bestCandidate(in: candidates)
        // An accepted candidate is the user's answer to the identity question: margin and
        // confidence no longer matter, the model is told who this is.
        if !candidates.contains(where: { $0.status == .accepted }) {
            let open = candidates
                .filter { $0.status == .pending || $0.status == .auto }
                .sorted { $0.score > $1.score }
            if open.count >= 2, open[0].score - open[1].score < closeMargin {
                reasons.append("two candidates \(decimal(open[0].score - open[1].score)) apart")
            }
            if let top = open.first, top.score < confidentScore {
                reasons.append("no candidate above \(decimal(confidentScore))")
            }
        }

        if let best, evidence.contains(where: { $0.kind == .conflict && $0.candidateId == best.id }) {
            reasons.append("conflicting evidence")
        }

        let characters = characters(in: pages)
        if pages.count > manyPages || characters > manyCharacters {
            let count = pages.count == 1 ? "one page" : "\(pages.count) pages"
            reasons.append("\(count), \(grouped(characters)) characters")
        }
        // No pages at all is not thin: there is nothing to reason over, and the model is only
        // asked what it knows from the address book.
        if pages.count == 1, characters < thinCharacters {
            reasons.append("one page of \(characters) characters")
        }

        if isNonLatin(person.displayName) || isCommon(person.displayName) {
            reasons.append("common or non-Latin name")
        }

        return DifficultyReport(difficulty: reasons.isEmpty ? .easy : .hard, reasons: reasons)
    }

    /// How much prompt text these pages come to — title, snippet and body, because
    /// `ExtractionPrompt.markedLines` sends all three: every page is headed with its
    /// "title — snippet" line before its body. Counting `bodyText` alone made a `.serp` page
    /// with a snippet and no body measure zero characters, so it tripped the thin rule and a
    /// handful of them tripped the page-count rule on a prompt of a few hundred characters —
    /// both erring towards the deep model, which is the spend this decision exists to cut.
    static func characters(in pages: [SourcePage]) -> Int {
        pages.reduce(0) { total, page in
            total + (page.title?.count ?? 0) + (page.snippet?.count ?? 0) + (page.bodyText?.count ?? 0)
        }
    }

    /// The candidate whose evidence the conflict rule reads: the accepted one, else the
    /// highest-scoring one still in play. Shared with `Extractor` so both look at the same
    /// candidate.
    static func bestCandidate(in candidates: [Candidate]) -> Candidate? {
        if let accepted = candidates.first(where: { $0.status == .accepted }) { return accepted }
        return candidates
            .filter { $0.status != .rejected }
            .max { $0.score < $1.score }
    }

    /// True when the name carries any letter outside the Latin script. Digits, spaces and
    /// punctuation are neither here nor there; letters with diacritics ("José", "Zoë") are
    /// Latin.
    static func isNonLatin(_ name: String) -> Bool {
        name.unicodeScalars.contains { scalar in
            guard scalar.properties.isAlphabetic else { return false }
            switch scalar.value {
            case 0x0041...0x024F,   // Basic Latin, Latin-1, Latin Extended-A/B
                 0x1E00...0x1EFF:   // Latin Extended Additional
                return false
            default:
                return true
            }
        }
    }

    /// True when every token of the normalised name is in `commonNames`.
    static func isCommon(_ name: String) -> Bool {
        let tokens = NameMatcher.normalize(name).split(separator: " ").map(String.init)
        return !tokens.isEmpty && tokens.allSatisfy { commonNames.contains($0) }
    }

    private static func decimal(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// "41,000": a fixed locale so the wording is the same on every Mac (POSIX would drop the
    /// separator altogether).
    private static func grouped(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic).locale(Locale(identifier: "en_US")))
    }
}
