import Foundation
import GRDB

/// The identity of a channel for de-duplication across a group's members: two rows carrying the
/// same number in the same kind are one channel, whatever label or raw spelling each holds.
private struct ChannelKey: Hashable {
    var kind: Channel.Kind
    var normalized: String
}

extension Store {
    /// Replaces every unconfirmed group with `groups`, in one transaction. `PersonGrouper` looks
    /// at the whole address book and proposes the whole set each pass, so there is no per-group
    /// update: the last proposal goes, this one lands. A confirmed group is the user's answer
    /// rather than a proposal, and is left exactly where it is.
    public func replaceProposedGroups(_ groups: [PersonGroup]) throws {
        try writer.write { db in
            _ = try PersonGroupRow.filter(Column("confirmed") == false).deleteAll(db)
            for group in groups {
                for row in PersonGroupRow.rows(for: group) {
                    try row.save(db)
                }
            }
        }
    }

    /// Every group, members primary-first, ordered by group id so repeated reads agree.
    ///
    /// Groups left with fewer than two members are dropped rather than returned: a member's row
    /// cascades away when the person is deleted, and one person on their own is not a join of
    /// anything. The leftover row is harmless where it sits — the next proposal pass clears it
    /// if it was proposed, and nothing reads it in the meantime.
    public func groups() throws -> [PersonGroup] {
        let rows = try writer.read { db in
            try PersonGroupRow.order(Column("groupId"), Column("position")).fetchAll(db)
        }
        return Self.assemble(rows)
    }

    /// Each group keyed by every one of its members' ids, so a list can ask what a row belongs to
    /// without walking the whole set per row.
    public func groupsByPerson() throws -> [String: PersonGroup] {
        var result: [String: PersonGroup] = [:]
        for group in try groups() {
            for memberId in group.memberIds {
                result[memberId] = group
            }
        }
        return result
    }

    /// Accepts a proposed join, so the next proposal pass no longer owns it.
    public func confirmGroup(id: String) throws {
        try writer.write { db in
            try PersonGroupRow
                .filter(Column("groupId") == id)
                .updateAll(db, Column("confirmed").set(to: true))
        }
    }

    /// Unjoins a group, leaving its members the separate people they were on screen. The rows are
    /// deleted rather than marked rejected: nothing here records what *not* to propose, so a
    /// split the user wants to stick has to be a decision about the people, not about this row.
    public func splitGroup(id: String) throws {
        try writer.write { db in
            _ = try PersonGroupRow.filter(Column("groupId") == id).deleteAll(db)
        }
    }

    /// The person's channels plus those of everyone in their group — what research runs against.
    ///
    /// A group exists because one human being's number and mail address landed on two rows;
    /// scanning either row alone searches with half of what is known about them. The person's own
    /// channels come first, and a channel repeated across members — often the very thing that
    /// joined them — is kept once.
    public func researchChannels(personId: String) throws -> [Channel] {
        let group = try groupsByPerson()[personId]
        let memberIds = [personId] + (group?.memberIds.filter { $0 != personId } ?? [])
        let byPerson = try channelsByPerson(ids: memberIds)

        var seen: Set<ChannelKey> = []
        return memberIds.flatMap { byPerson[$0] ?? [] }.filter { channel in
            seen.insert(ChannelKey(kind: channel.kind, normalized: channel.normalized)).inserted
        }
    }

    /// Folds rows — already ordered by `groupId`, then `position` — back into `PersonGroup`s,
    /// dropping the ones a cascade left with fewer than two members.
    private static func assemble(_ rows: [PersonGroupRow]) -> [PersonGroup] {
        var order: [String] = []
        var members: [String: [PersonGroupRow]] = [:]
        for row in rows {
            if members[row.groupId] == nil { order.append(row.groupId) }
            members[row.groupId, default: []].append(row)
        }
        return order.compactMap { groupId in
            guard let rows = members[groupId], let first = rows.first, rows.count >= 2 else { return nil }
            return PersonGroup(
                id: groupId,
                memberIds: rows.map(\.personId),
                joinedBy: first.joinedBy,
                confirmed: first.confirmed
            )
        }
    }
}
