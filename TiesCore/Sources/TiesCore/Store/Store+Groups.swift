import Foundation
import GRDB

/// The identity of a channel for de-duplication across a group's members: two rows carrying the
/// same number in the same kind are one channel, whatever label or raw spelling each holds.
private struct ChannelKey: Hashable {
    var kind: Channel.Kind
    var normalized: String
}

/// One pair of people the user pulled apart, stored with the ids sorted so that the pair is its
/// own primary key however the two arrived. Both columns cascade, so a split is forgotten when
/// either person is.
private struct PersonGroupSplitRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "personGroupSplit"

    var personA: String
    var personB: String
}

extension Store {
    /// Replaces every unconfirmed group with `groups`, in one transaction. `PersonGrouper` looks
    /// at the whole address book and proposes the whole set each pass, so there is no per-group
    /// update: the last proposal goes, this one lands. A confirmed group is the user's answer
    /// rather than a proposal, and is left exactly where it is.
    ///
    /// A proposal that names anyone already in a confirmed group is dropped rather than written.
    /// The grouper regroups from nothing and will keep re-finding the evidence that led to the
    /// confirmed join, so its proposal would otherwise overwrite those rows with `confirmed:
    /// false` and quietly undo the user's answer on every pass.
    ///
    /// A proposal holding a pair the user has split is dropped whole, for the same reason from the
    /// other side: the join was proposed once and answered no, and re-proposing it every pass
    /// would make the answer worthless. Dropping the whole proposal rather than the pair keeps
    /// this honest — the chain that led here is the grouper's, and editing it down to a group the
    /// grouper never proposed would be this layer inventing a join of its own.
    public func replaceProposedGroups(_ groups: [PersonGroup]) throws {
        try writer.write { db in
            _ = try PersonGroupRow.filter(Column("confirmed") == false).deleteAll(db)
            // Members of a surviving group, not every row left in the table: a confirmed group
            // that lost a member to a delete leaves one row behind that no longer forms a group,
            // and protecting that person would bar them from every future proposal with no way
            // back — `groups()` does not return the remnant, so nothing can split it either.
            let surviving = Self.assemble(try PersonGroupRow.order(Column("groupId"), Column("position")).fetchAll(db))
            let spokenFor = Set(surviving.flatMap(\.memberIds))
            let split = Set(try PersonGroupSplitRow.fetchAll(db).map { [$0.personA, $0.personB] })
            for group in groups {
                guard group.memberIds.allSatisfy({ !spokenFor.contains($0) }) else { continue }
                guard !Self.pairs(of: group.memberIds).contains(where: { split.contains($0) }) else { continue }
                // `insert`, not `save`: after the filters above nothing here can collide with an
                // existing row, so a primary-key conflict is a bug worth hearing about.
                for row in PersonGroupRow.rows(for: group) {
                    try row.insert(db)
                }
            }
        }
    }

    /// Every group, members primary-first, ordered by group id so repeated reads agree.
    ///
    /// Groups left with fewer than two members are dropped rather than returned: a member's row
    /// cascades away when the person is deleted, and one person on their own is not a join of
    /// anything. The leftover row sits there until something clears it — the next proposal pass
    /// does if it was proposed, and `replaceProposedGroups` reads membership through this same
    /// assembly so that a confirmed remnant cannot quietly bar its survivor from being proposed
    /// again either.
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
            _ = try PersonGroupRow
                .filter(Column("groupId") == id)
                .updateAll(db, Column("confirmed").set(to: true))
        }
    }

    /// Unjoins a group, leaving its members the separate people they were on screen, and records
    /// every pair it held as one the user has said no to.
    ///
    /// Without that record the split would not survive the next pass: the grouper regroups from
    /// nothing and re-finds the very evidence that made the join, so the group would come back
    /// within seconds and the button would read as broken. The record is per pair rather than per
    /// group because a group of three is three answers: pulling one card out says nothing about
    /// the two that are left.
    public func splitGroup(id: String) throws {
        try writer.write { db in
            let members = try PersonGroupRow
                .filter(Column("groupId") == id)
                .order(Column("position"))
                .fetchAll(db)
                .map(\.personId)
            for pair in Self.pairs(of: members) {
                // The same pair can be split twice — proposed again inside a larger group, split
                // again — and the second no is the same answer, not a conflict.
                try PersonGroupSplitRow(personA: pair[0], personB: pair[1]).insert(db, onConflict: .ignore)
            }
            _ = try PersonGroupRow.filter(Column("groupId") == id).deleteAll(db)
        }
    }

    /// Every pair of people the user has pulled apart, each as a sorted two-element array — what
    /// `replaceProposedGroups` refuses to propose again.
    public func splitPairs() throws -> Set<[String]> {
        try writer.read { db in
            Set(try PersonGroupSplitRow.fetchAll(db).map { [$0.personA, $0.personB] })
        }
    }

    /// The person's channels plus those of everyone in their group — what research runs against.
    ///
    /// A group exists because one human being's number and mail address landed on two rows;
    /// scanning either row alone searches with half of what is known about them. The person's own
    /// channels come first, and a channel repeated across members — often the very thing that
    /// joined them — is kept once.
    public func researchChannels(personId: String) throws -> [Channel] {
        // Straight to this person's group rather than through `groupsByPerson()`: research runs
        // person by person, and assembling every group in the database to answer for one of them
        // is a whole-table read per person scanned.
        let group = try writer.read { db -> PersonGroup? in
            guard let membership = try PersonGroupRow.filter(Column("personId") == personId).fetchOne(db) else {
                return nil
            }
            let rows = try PersonGroupRow
                .filter(Column("groupId") == membership.groupId)
                .order(Column("position"))
                .fetchAll(db)
            return Self.assemble(rows).first
        }
        let memberIds = [personId] + (group?.memberIds.filter { $0 != personId } ?? [])
        let byPerson = try channelsByPerson(ids: memberIds)

        var seen: Set<ChannelKey> = []
        return memberIds.flatMap { byPerson[$0] ?? [] }.filter { channel in
            seen.insert(ChannelKey(kind: channel.kind, normalized: channel.normalized)).inserted
        }
    }

    /// Every unordered pair of `memberIds`, each sorted, which is how a split is stored and
    /// looked up: the pair is the unit of the user's answer, not the group it happened to be in.
    private static func pairs(of memberIds: [String]) -> [[String]] {
        var result: [[String]] = []
        for (offset, member) in memberIds.enumerated() {
            for other in memberIds[(offset + 1)...] {
                result.append([member, other].sorted())
            }
        }
        return result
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
