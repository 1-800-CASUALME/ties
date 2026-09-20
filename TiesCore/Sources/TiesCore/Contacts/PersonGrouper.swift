import Foundation

/// Finds the duplicate rows one human being ended up with across imports — the phone card, the
/// mail sync, the cousin entered three times — so research runs once per person instead of once
/// per row against a third of what is known about them (spec §5).
///
/// The sibling of `Research/CandidateGrouper`, and the same union-find: a join chains, so a card
/// sharing a number with a second and a mail address with a third puts all three together.
/// Nothing here touches Apple Contacts: a group is a row of ids in Ties' own database, and every
/// group it returns is a proposal the user can split.
public enum PersonGrouper {
    /// Groups people who are the same human being. Two rows join when they share a normalized
    /// phone, share a normalized email, or carry the same normalized display name *and* a
    /// matching normalized organization.
    ///
    /// Name alone never joins, however exact the match: two Mohammed Alis are two people, and a
    /// wrong merge — one person's research written onto another's card — costs more than the
    /// duplicate it would have saved. Only groups of two or more are returned; the result is a
    /// partition, so no person appears in two of them.
    ///
    /// The primary is the member carrying the most channels, ties going to the oldest card: it is
    /// the row research runs as, so the one that already knows the most about them wins.
    public static func group(people: [Person], channels: [Channel]) -> [PersonGroup] {
        // One row per id before anything else, so the partition is structural: the same person
        // twice in the input would otherwise come back twice inside one group, and the store
        // inserts a proposal's members rather than upserting them — the pass would throw and roll
        // back. `Store.allPeople()` cannot produce a duplicate; a hand-assembled list can.
        var idsSeen: Set<String> = []
        let people = people.filter { idsSeen.insert($0.id).inserted }
        let count = people.count
        guard count > 1 else { return [] }

        var channelsByPerson: [String: [Channel]] = [:]
        for channel in channels {
            channelsByPerson[channel.personId, default: []].append(channel)
        }

        var parent = Array(0..<count)
        func find(_ x: Int) -> Int {
            var x = x
            while parent[x] != x {
                parent[x] = parent[parent[x]]
                x = parent[x]
            }
            return x
        }
        // What made each group look safe enough to propose. A chain can be built out of several
        // kinds of evidence, and the one shown is the strongest of them: a group that started at
        // a shared number is still a phone join after a name has pulled a third card in.
        var joinReason: [Int: PersonGroup.Join] = [:]
        func union(_ a: Int, _ b: Int, _ join: PersonGroup.Join) {
            let rootA = find(a)
            let rootB = find(b)
            guard rootA != rootB else { return }
            parent[rootB] = rootA
            joinReason[rootA] = [joinReason[rootA], joinReason[rootB], join]
                .compactMap(\.self)
                .min { strength($0) < strength($1) }
            joinReason[rootB] = nil
        }
        // Unions every person sharing a key with the first person that claimed it.
        func joinOnKeys(_ keys: [(index: Int, key: String)], as join: PersonGroup.Join) {
            var firstClaim: [String: Int] = [:]
            for (index, key) in keys {
                if let first = firstClaim[key] {
                    union(first, index, join)
                } else {
                    firstClaim[key] = index
                }
            }
        }

        var phones: [(index: Int, key: String)] = []
        var emails: [(index: Int, key: String)] = []
        var namesWithOrganization: [(index: Int, key: String)] = []
        for (index, person) in people.enumerated() {
            for channel in channelsByPerson[person.id] ?? [] {
                let normalized = channel.normalized.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !normalized.isEmpty else { continue }
                switch channel.kind {
                // A number arrives canonical — `Channel.normalized` is E.164 — but a mailbox does
                // not: the same address is spelled in either case across two cards.
                case .phone: phones.append((index, normalized))
                case .email: emails.append((index, normalized.lowercased()))
                case .url: continue   // a shared link is a workplace as often as a person
                }
            }
            // A real name, not whatever is being shown: `Person.init` falls back to the
            // organization for `displayName`, so two nameless cards for one employer would key on
            // that employer twice over and merge on it alone — the name half of "name *and*
            // organization" quietly becoming the organization again.
            let name = NameMatcher.normalize(person.displayName)
            let named = !NameMatcher.normalize("\(person.givenName) \(person.familyName)").isEmpty
            if named, !name.isEmpty, let organization = normalizedOrganization(person.organization) {
                namesWithOrganization.append((index, "\(name)|\(organization)"))
            }
        }
        joinOnKeys(phones, as: .phone)
        joinOnKeys(emails, as: .email)
        joinOnKeys(namesWithOrganization, as: .nameAndOrganization)

        var membersByRoot: [Int: [Int]] = [:]
        var rootOrder: [Int] = []
        for index in 0..<count {
            let root = find(index)
            if membersByRoot[root] == nil { rootOrder.append(root) }
            membersByRoot[root, default: []].append(index)
        }

        return rootOrder.compactMap { root -> PersonGroup? in
            // A group with no reason recorded cannot happen — a root only gains members through a
            // union, and every union records one — and inventing a join to show would be worse
            // than the missing proposal.
            guard let members = membersByRoot[root], members.count > 1, let joinedBy = joinReason[root] else { return nil }
            let ordered = members.sorted { lhs, rhs in
                let leftChannels = channelsByPerson[people[lhs].id]?.count ?? 0
                let rightChannels = channelsByPerson[people[rhs].id]?.count ?? 0
                if leftChannels != rightChannels { return leftChannels > rightChannels }
                if people[lhs].createdAt != people[rhs].createdAt { return people[lhs].createdAt < people[rhs].createdAt }
                return people[lhs].id < people[rhs].id
            }
            return PersonGroup(memberIds: ordered.map { people[$0].id }, joinedBy: joinedBy)
        }
    }

    /// An organization reduced to what two cards for the same employer will agree on: folded,
    /// punctuation dropped, and the legal-form words that one card carries and the other does not
    /// removed, so "Acme Ltd." and "ACME" are one company. `nil` when nothing is left, which is
    /// what makes a blank employer unable to join anyone to anyone.
    public static func normalizedOrganization(_ organization: String?) -> String? {
        guard let organization else { return nil }
        let words = NameMatcher.normalize(organization)
            .split(separator: " ")
            .map(String.init)
            .filter { !legalForms.contains($0) }
        let normalized = words.joined(separator: " ")
        return normalized.isEmpty ? nil : normalized
    }

    /// How much a join is worth saying: a shared number is the plainest evidence two cards are
    /// one person, a shared mailbox next, and a name with an employer the weakest of the three.
    private static func strength(_ join: PersonGroup.Join) -> Int {
        switch join {
        case .phone: 0
        case .email: 1
        case .nameAndOrganization: 2
        }
    }

    /// Words that name a company's legal form rather than the company. Normalized the same way
    /// the organization is, so the comparison is between like and like.
    private static let legalForms: Set<String> = Set(
        ["ltd", "llc", "inc", "co", "corp", "company", "gmbh", "plc", "limited", "شركة", "مؤسسة"]
            .map(NameMatcher.normalize)
    )
}
