import Foundation

/// How strong a tie the address book says there is with one person, and so how likely the user
/// is to want them researched (spec §4). Four tiers, strongest first: the case order *is* the
/// display order and the `Comparable` order, because Select draws the sections in it.
public enum Tier: String, Codable, Sendable, CaseIterable, Comparable {
    /// Talked to within `closeDays`, or `closeInteractions` times in the last year.
    case close
    /// Some contact ever, or a card rich enough to research without any: an email and an employer.
    case known
    /// A real card with channels, but no message, mail or chat in either direction, ever.
    case silent
    /// Nothing to go on: no email, no number, no employer — a name and not much else.
    case thin

    public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rank < rhs.rank }

    /// Strongest first. Written out rather than read off `allCases` so the ordering survives a
    /// case being added in the wrong place, and so there is no index to force-unwrap.
    private var rank: Int {
        switch self {
        case .close: 0
        case .known: 1
        case .silent: 2
        case .thin: 3
        }
    }
}

extension Tier {
    /// The section heading in Select.
    public var title: String {
        switch self {
        case .close: "Close"
        case .known: "Known"
        case .silent: "Silent"
        case .thin: "Thin"
        }
    }

    public var systemImage: String {
        switch self {
        case .close: "flame"
        case .known: "person.2"
        case .silent: "moon.zzz"
        case .thin: "questionmark.circle"
        }
    }

    /// Whether Select ticks the tier on arrival. Research costs seconds per person and, with a
    /// Lookup provider configured, money per person, so the default is the people the user
    /// demonstrably knows; Silent and Thin are one click away for whoever wants them.
    public var selectedByDefault: Bool {
        switch self {
        case .close, .known: true
        case .silent, .thin: false
        }
    }
}

/// Where the line between Close and Known falls. Defaults, not law: spec §4 puts a stepper and a
/// switch above the list and redraws the tiers live, so someone researching a network they have
/// deliberately never messaged can move them.
public struct TierThresholds: Sendable, Equatable {
    /// Talked to within this many days is Close.
    public var closeDays = 90
    /// This many interactions in the last year is Close however long ago the last one was.
    public var closeInteractions = 10

    public init() {}
}

/// Sorting the address book by how strong the tie is, from the card and the local signals alone —
/// no network, no provider, and nothing that is not already on this Mac.
public enum Tiering {
    /// The tier one person lands in.
    ///
    /// Thin is decided from the card before the signals are consulted at all: a row with no email,
    /// no number and no employer cannot be researched however often the user has talked to them,
    /// and pre-selecting it would spend the budget on a name.
    public static func tier(
        person: Person,
        channels: [Channel],
        signals: LocalSignals?,
        thresholds: TierThresholds = .init(),
        now: Date = .now
    ) -> Tier {
        let hasEmail = channels.contains { $0.kind == .email }
        let hasPhone = channels.contains { $0.kind == .phone }
        let hasOrganization = !(person.organization ?? "").isEmpty
        guard hasEmail || hasPhone || hasOrganization else { return .thin }

        if let signals {
            let recent = signals.lastContact.map { now.timeIntervalSince($0) <= Double(thresholds.closeDays) * 86_400 } ?? false
            if recent || signals.interactions >= thresholds.closeInteractions { return .close }
            if signals.lastContact != nil || signals.interactions > 0 { return .known }
        }
        // Nobody has talked to them, or the triage pass has not run yet. An email plus an employer
        // is enough for the research to have somewhere to start, which is what Known means here.
        return hasEmail && hasOrganization ? .known : .silent
    }

    /// Strongest tie first inside a tier: most interactions, then latest contact, then name.
    ///
    /// Spec §4 orders a tier by tie rather than alphabetically — the point of the screen is to put
    /// the people worth researching under the cursor. A strict weak ordering, ending at the id so
    /// two rows that tie on everything visible still sort the same way on every redraw.
    public static func strengthFirst(_ lhs: (Person, LocalSignals?), _ rhs: (Person, LocalSignals?)) -> Bool {
        let leftInteractions = lhs.1?.interactions ?? 0
        let rightInteractions = rhs.1?.interactions ?? 0
        if leftInteractions != rightInteractions { return leftInteractions > rightInteractions }

        // Never contacted sorts as contacted infinitely long ago rather than as a separate case.
        let leftContact = lhs.1?.lastContact ?? .distantPast
        let rightContact = rhs.1?.lastContact ?? .distantPast
        if leftContact != rightContact { return leftContact > rightContact }

        let byName = lhs.0.displayName.localizedStandardCompare(rhs.0.displayName)
        if byName != .orderedSame { return byName == .orderedAscending }
        return lhs.0.id < rhs.0.id
    }
}
