import Foundation

/// What researching a selection will cost, in the two currencies the user cares about: the wall
/// clock and the lookups that are billed per person.
///
/// Spec §4 puts this under the Research button — *about 20 minutes, 214 lookups* — because cost is
/// the reason the Select screen was rebuilt at all, and a screen that hides what it is about to
/// spend is the one that makes people press Select All.
public struct ResearchEstimate: Sendable, Equatable {
    /// How many people the estimate covers, kept beside the numbers it produced so a caller can
    /// redraw the line without recomputing it.
    public var people: Int
    /// The wall clock, already divided by how many people are scanned at once.
    public var seconds: Int
    /// Billable lookups, zero when no Lookup provider is configured.
    public var lookups: Int

    public init(people: Int, seconds: Int, lookups: Int) {
        self.people = people
        self.seconds = seconds
        self.lookups = lookups
    }

    /// The estimate for a scan of `people` in `mode`, `concurrency` at a time.
    ///
    /// The per-person seconds are the ones `ScanMode` describes — a quick pass brings a person in
    /// under ten seconds, a thorough one takes around half a minute — rounded to whole numbers,
    /// because an estimate that reads "about 18 minutes" is not improved by more precision than
    /// the network will honour anyway.
    public static func estimate(people: Int, mode: ScanMode, concurrency: Int, lookupsPerPerson: Int) -> ResearchEstimate {
        let people = max(0, people)
        let lanes = max(1, concurrency)
        let seconds = Int((Double(people * secondsPerPerson(mode)) / Double(lanes)).rounded())
        return ResearchEstimate(people: people, seconds: seconds, lookups: people * max(0, lookupsPerPerson))
    }

    /// The estimate as the one line that sits under the button.
    ///
    /// The unit changes with the size so the number stays readable — ten-second steps under a
    /// minute and a half, whole minutes to an hour and a half, then hours to a tenth. Rounding is
    /// the point: "about 1070 seconds" tells the user nothing they can act on.
    public var summary: String {
        var text: String
        if seconds < 90 {
            // A scan that will take a moment still takes a moment: rounding a real job down to
            // "about 0 seconds" would read as "free", which is the one thing it is not.
            let steps = max(seconds > 0 ? 1 : 0, Int((Double(seconds) / 10).rounded()))
            text = "about \(steps * 10) seconds"
        } else if seconds < 5400 {
            text = "about \(Int((Double(seconds) / 60).rounded())) minutes"
        } else {
            let hours = (Double(seconds) / 360).rounded() / 10
            let rendered = hours == hours.rounded() ? "\(Int(hours))" : String(format: "%.1f", hours)
            text = "about \(rendered) hours"
        }
        if lookups > 0 {
            text += ", \(lookups) \(lookups == 1 ? "lookup" : "lookups")"
        }
        return text
    }

    /// How long one person takes in each mode. Here rather than on `ScanMode` because it is an
    /// estimate for a screen, not a budget the scanner enforces — `ScanMode.perPersonBudget` is
    /// that, and it is a cap rather than an average.
    private static func secondsPerPerson(_ mode: ScanMode) -> Int {
        switch mode {
        case .quick: 10
        case .thorough: 35
        }
    }
}
