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
    /// A proposal holding a pair the user has split is not dropped whole: the members are unioned
    /// again with the split edges removed, and whatever components of two or more survive are
    /// proposed. Dropping it whole would lose the joins the user never rejected — split `{a,b}`,
    /// and a later true duplicate `{a,c}` arriving inside the chain `{a,b,c}` could never be
    /// proposed at all, which is the same "barred with no way back" the remnant sweep below
    /// exists to prevent, from the other side.
    public func replaceProposedGroups(_ groups: [PersonGroup]) throws {
        try writer.write { db in
            _ = try PersonGroupRow.filter(Column("confirmed") == false).deleteAll(db)
            // Then the remnants: a group that lost a member to a delete leaves rows that are no
            // longer a group. `groups()` does not return them and no screen can reach them to
            // split, and a confirmed one is not touched by the delete above, so they never leave
            // on their own. Left there they bar their survivor from every future proposal, and
            // `researchChannels` — which resolves a person's group from any one of their rows —
            // can pick the remnant over the person's live group and scan them against half their
            // channels. Nothing reads a group of one, so there is nothing to keep.
            try db.execute(sql: """
                DELETE FROM personGroup WHERE groupId IN (
                    SELECT groupId FROM personGroup GROUP BY groupId HAVING COUNT(*) < 2
                )
                """)
            let spokenFor = Set(try PersonGroupRow.fetchAll(db).map(\.personId))
            let split = try Self.splitPairs(db)
            for group in groups {
                guard group.memberIds.allSatisfy({ !spokenFor.contains($0) }) else { continue }
                for component in Self.components(of: group, avoiding: split) {
                    // `insert`, not `save`: after the filters above nothing here can collide with
                    // an existing row, so a primary-key conflict is a bug worth hearing about.
                    for row in PersonGroupRow.rows(for: component) {
                        try row.insert(db)
                    }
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

    /// Every pair of people the user has pulled apart, each as a sorted two-element array — the
    /// edges `replaceProposedGroups` will not join again.
    public func splitPairs() throws -> Set<[String]> {
        try writer.read { db in try Self.splitPairs(db) }
    }

    /// Sorted here as well as on the way in. The sort is what makes a pair its own key, and a
    /// lookup against an unsorted one would miss silently — the split would simply stop holding,
    /// with nothing to see. The column order is checked by the schema; this costs nothing.
    private static func splitPairs(_ db: Database) throws -> Set<[String]> {
        Set(try PersonGroupSplitRow.fetchAll(db).map { [$0.personA, $0.personB].sorted() })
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

    /// One proposal, re-unioned with the pairs the user has split removed, as the components of
    /// two or more that come out of it.
    ///
    /// The members are joined pair by pair and a union is refused when the component it would
    /// make holds a pair the user pulled apart — so splitting `{a,b}` and then proposing
    /// `{a,b,c}` lands `{a,c}` and leaves `b` alone, rather than losing the `a`–`c` join nobody
    /// ever rejected. Which side `c` ends up on follows the member order, which is the grouper's
    /// and is stable; a chain that has been cut is not a question this layer can answer better
    /// than that. The loops are quadratic in the members of one proposed group, which is two or
    /// three people.
    ///
    /// Each component carries the proposal's own `joinedBy`: the store knows which pairs are
    /// forbidden, not which one carried the evidence. A proposal with no split pair in it is
    /// returned exactly as it arrived, id and all.
    private static func components(of group: PersonGroup, avoiding split: Set<[String]>) -> [PersonGroup] {
        let members = group.memberIds
        guard members.count > 1 else { return [] }
        guard pairs(of: members).contains(where: { split.contains($0) }) else { return [group] }

        var parent = Array(members.indices)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }
        func isSplit(_ a: Int, _ b: Int) -> Bool { split.contains([members[a], members[b]].sorted()) }

        for i in members.indices {
            for j in members.indices where j > i {
                guard !isSplit(i, j) else { continue }
                let rootI = find(i)
                let rootJ = find(j)
                guard rootI != rootJ else { continue }
                let left = members.indices.filter { find($0) == rootI }
                let right = members.indices.filter { find($0) == rootJ }
                guard !left.contains(where: { a in right.contains { isSplit(a, $0) } }) else { continue }
                parent[rootJ] = rootI
            }
        }

        var membersByRoot: [Int: [String]] = [:]
        var rootOrder: [Int] = []
        for index in members.indices {
            let root = find(index)
            if membersByRoot[root] == nil { rootOrder.append(root) }
            membersByRoot[root, default: []].append(members[index])
        }
        return rootOrder.compactMap { root in
            guard let ids = membersByRoot[root], ids.count > 1 else { return nil }
            // A fresh id: the proposal has become more than one group, and the id it arrived with
            // named a join that is not being made.
            return PersonGroup(memberIds: ids, joinedBy: group.joinedBy)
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
