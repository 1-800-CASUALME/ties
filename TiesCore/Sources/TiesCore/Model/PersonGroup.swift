import Foundation

/// Two or more contact rows that are the same human being — the duplicate a phone import and a
/// mail sync each created, joined so research runs once over everything known about them rather
/// than once per row against half the channels.
///
/// A group is a proposal until the user says otherwise: `PersonGrouper` regroups from scratch on
/// every pass and only `confirmed` groups survive that, so an accidental join is one regrouping
/// away from gone while a deliberate one is permanent.
public struct PersonGroup: Codable, Hashable, Sendable, Identifiable {
    /// What made the join look safe enough to propose.
    public enum Join: String, Codable, Sendable {
        case phone, email, nameAndOrganization
    }

    public var id: String
    /// Member person ids, primary first.
    public var memberIds: [String]
    public var joinedBy: Join
    /// False while the join is only a proposal from `PersonGrouper`; true once the user said so.
    public var confirmed: Bool

    /// The row the group is shown and researched as. A group always has at least two members —
    /// `Store.groups()` drops the remnants of one whose members were deleted — so there is
    /// always a member to be primary.
    public var primaryId: String { memberIds[0] }

    public init(
        id: String = UUID().uuidString,
        memberIds: [String],
        joinedBy: Join,
        confirmed: Bool = false
    ) {
        self.id = id
        self.memberIds = memberIds
        self.joinedBy = joinedBy
        self.confirmed = confirmed
    }
}
