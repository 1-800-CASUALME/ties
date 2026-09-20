import Foundation

/// Why a tool call could not be answered. Every one of these is the agent's fault or the
/// switch's — never the database's — so each carries a sentence an agent can act on rather
/// than an error a user would have to decode.
public enum AgentError: Error, Sendable, Equatable {
    /// The switch in Settings › Agents is off. Nothing is read, not even to say who exists.
    case disabled
    /// The tool needs a wider scope than the switch grants. The client cannot ask for more —
    /// the scope is the user's answer, not a parameter (spec §5.2).
    case unauthorized
    case unknownTool(String)
    /// `add_note` is the only write and it is off unless the user turned it on.
    case notesOff
    case badArguments(String)

    /// What the agent is told. The two refusals that are the user's to lift name the switch,
    /// because an agent that knows where the switch is can ask for it instead of retrying.
    public var message: String {
        switch self {
        case .disabled:
            "Ties agents are off. Turn them on in Ties › Settings › Agents."
        case .unauthorized:
            "That needs a wider scope than Ties grants right now. The user can raise it in Ties › Settings › Agents."
        case .unknownTool(let name):
            "No such tool: \(name)."
        case .notesOff:
            "Writing notes is off. The user can allow it in Ties › Settings › Agents."
        case .badArguments(let detail):
            detail
        }
    }
}

/// Every tool an agent can call, as JSON in and JSON out: the tools are the questions people
/// actually ask about their network, and each one is a call into `SearchService` or `Store`
/// that the app already makes. No search, no ranking and no business logic lives here — a
/// server that reimplemented any of it would drift from what the app shows.
///
/// Scope is applied in exactly one place, `payload(...)` below, and never requested by the
/// client (spec §5.2). Message-derived text — `LocalSignals.aliases`, `honorifics`,
/// `honorificsAsWritten`, `titles`, `companies`, `links` — is not in any answer at any scope
/// (§5.3): the server returns what the Mac *derived* from chats (when the user last spoke to
/// someone, how often), never a word it read in one.
public struct AgentService: Sendable {
    private let store: Store
    private let embedder: any Embedder
    private let settings: AgentSettings
    private let audit: AgentAudit?
    /// The client's name from MCP `initialize`, for the audit line. A `var` because the name
    /// arrives one message after the service is built, and `MCPDispatcher` stamps it on the
    /// copy it calls with.
    public var client: String
    /// Where `add_note` opens its own writable connection. The server's own `store` is
    /// read-only — a bug in a program that acts on its own initiative must not be able to
    /// corrupt anything — so the single write in the whole surface opens the file again, for
    /// that one call, and closes it. `nil` writes through `store`, which is what the app (and
    /// every test) hands over: a writer it already owns.
    ///
    /// `Store.open` migrates, and a reader has no business migrating the app's file — which is
    /// safe here only because `ties-mcp` ships inside the app bundle, so the migrator it would
    /// run is the app's own. A server copied out of the bundle and left behind by an update is
    /// the case this comment exists to warn the next person about.
    private let writableStoreURL: URL?

    public init(
        store: Store,
        embedder: any Embedder,
        settings: AgentSettings,
        audit: AgentAudit?,
        client: String,
        writableStoreURL: URL? = nil
    ) {
        self.store = store
        self.embedder = embedder
        self.settings = settings
        self.audit = audit
        self.client = client
        self.writableStoreURL = writableStoreURL
    }

    // MARK: - The tools

    /// How many people a list answer carries at most, whatever the client asks for. An agent
    /// reading twenty profiles into its context has stopped answering "who do I know" and
    /// started copying the database.
    private static let maxPeople = 25

    /// The MCP `tools/list` payload: `{name, description, inputSchema}` per tool, in the order
    /// an agent meets them.
    ///
    /// Computed rather than stored because `[String: Any]` is not `Sendable`, and a stored
    /// static of a non-`Sendable` type is not something a concurrent server may share. Seven
    /// small dictionaries cost nothing to rebuild.
    public static var toolDefinitions: [[String: Any]] {
        [
            tool(
                "find_people",
                "Who the user knows that can help with something: a skill, a role, a company, a city. "
                    + "Searches their own contacts' profiles — keywords and meaning together — and returns each match with the line that matched.",
                properties: [
                    "query": ["type": "string", "description": "What help is needed, in the user's words: \"payments in Saudi\", \"reviews contracts\"."],
                    "limit": ["type": "integer", "description": "How many people to return. 1-25, default 5."],
                ],
                required: ["query"]
            ),
            tool(
                "get_person",
                "One person in full: occupation, summary, companies, what they can help with, and the hosts the profile was read from. "
                    + "Contact details and the user's own note come back only at the widest scope.",
                properties: ["id": ["type": "string", "description": "A person id from another tool's answer."]],
                required: ["id"]
            ),
            tool(
                "list_groups",
                "The groups Ties has already built from the network — Doctors, Founders, Engineers in Riyadh — with how many people are in each.",
                properties: [:],
                required: []
            ),
            tool(
                "people_in_group",
                "Who is in one group — the first 25 of them.",
                properties: ["id": ["type": "string", "description": "A group id from list_groups."]],
                required: ["id"]
            ),
            tool(
                "recently_active",
                "Who the user has actually talked to lately, the strongest tie first — the people an introduction could realistically go through. "
                    + "Needs the profiles-and-relationship scope or wider.",
                properties: ["days": ["type": "integer", "description": "How far back to look, in days. Default 30, at most a year."]],
                required: []
            ),
            tool(
                "suggest_for",
                "A project or problem described in prose; returns the few people whose profiles answer it. "
                    + "This server runs no query expansion — it has no AI provider, so the app's expansion of \"help with taxes\" into accountant, CPA, bookkeeper is not reachable from here. "
                    + "Name the roles and skills you are hoping for in the description itself.",
                properties: ["description": ["type": "string", "description": "The project or problem, in a sentence or two."]],
                required: ["description"]
            ),
            tool(
                "add_note",
                "Appends a line to the user's own note on a person, signed with your name, for them to read later. "
                    + "Off unless the user allowed it; it is the only tool that writes anything.",
                properties: [
                    "person_id": ["type": "string", "description": "A person id from another tool's answer."],
                    "text": ["type": "string", "description": "One or two sentences worth remembering about them."],
                ],
                required: ["person_id", "text"]
            ),
        ]
    }

    private static func tool(_ name: String, _ description: String, properties: [String: Any], required: [String]) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
        ]
    }

    /// Answers one tool call, or throws an `AgentError` saying why it will not.
    ///
    /// The audit line is written after the answer and before it is returned, and a trail that
    /// cannot be written fails the call: an answer the user can never see a record of is not
    /// one this server gives (§5.5).
    public func call(_ name: String, arguments: [String: Any]) async throws -> [String: Any] {
        guard settings.enabled else { throw AgentError.disabled }
        let answered = try await answer(name, arguments)
        try audit?.append(AgentAuditEntry(at: .now, client: client, tool: name, query: answered.query, count: answered.count))
        return answered.result
    }

    private func answer(_ name: String, _ arguments: [String: Any]) async throws -> (result: [String: Any], query: String, count: Int) {
        switch name {
        case "find_people":
            let query = try Self.string(arguments["query"], "find_people needs a query.")
            let people = try await search(query, limit: Self.int(arguments["limit"], default: 5, in: 1...Self.maxPeople))
            return (["people": people], query, people.count)

        case "suggest_for":
            let description = try Self.string(arguments["description"], "suggest_for needs a description.")
            // Four, not five: a suggestion an agent is meant to read out loud stops being one
            // at the point where it is a list.
            let people = try await search(description, limit: 4)
            return (["people": people], description, people.count)

        case "get_person":
            let id = try Self.string(arguments["id"], "get_person needs an id.")
            guard let person = try store.person(id: id) else { throw AgentError.badArguments("No such person: \(id).") }
            return (try payload(for: person, why: nil, detail: .full), id, 1)

        case "list_groups":
            let groups = try store.smartLists().map { ["id": $0.id, "name": $0.name, "count": $0.personIds.count] as [String: Any] }
            return (["groups": groups], "", 0)

        case "people_in_group":
            let id = try Self.string(arguments["id"], "people_in_group needs an id.")
            guard let list = try store.smartLists().first(where: { $0.id == id }) else {
                throw AgentError.badArguments("No such group: \(id).")
            }
            let people = try payloads(ids: Array(list.personIds.prefix(Self.maxPeople)), detail: .list)
            return (["people": people], id, people.count)

        case "recently_active":
            // The one tool the middle scope exists for: it answers with the relationship
            // itself, so at profiles-only there is nothing it could return that it may.
            guard settings.scope.covers(.relationship) else { throw AgentError.unauthorized }
            let days = Self.int(arguments["days"], default: 30, in: 0...365)
            let people = try recentlyActive(days: days)
            return (["people": people], "\(days) days", people.count)

        case "add_note":
            guard settings.allowNotes else { throw AgentError.notesOff }
            let personId = try Self.string(arguments["person_id"], "add_note needs a person_id.")
            let text = try Self.string(arguments["text"], "add_note needs some text.")
            try addNote(personId: personId, text: text)
            // The person id, never the text: the audit trail says an agent wrote a note, not
            // what it wrote — that is the note's job, and the user reads it in the app.
            return (["ok": true], personId, 1)

        default:
            throw AgentError.unknownTool(name)
        }
    }

    private func search(_ query: String, limit: Int) async throws -> [[String: Any]] {
        let hits = try await SearchService(store: store, embedder: embedder).ask(query, limit: limit)
        return try payloads(ids: hits.map(\.personId), why: Dictionary(hits.map { ($0.personId, $0.why) }, uniquingKeysWith: { first, _ in first }), detail: .list)
    }

    private func recentlyActive(days: Int) throws -> [[String: Any]] {
        let cutoff = Date.now.addingTimeInterval(-Double(days) * 86_400)
        let active = try store.signalsByPerson().values
            .filter { ($0.lastContact ?? .distantPast) >= cutoff }
            .sorted { lhs, rhs in
                // Strongest tie first: how often, then how recently, then the id so two people
                // who are equal on both never swap places between two identical calls.
                if lhs.interactions != rhs.interactions { return lhs.interactions > rhs.interactions }
                let (a, b) = (lhs.lastContact ?? .distantPast, rhs.lastContact ?? .distantPast)
                if a != b { return a > b }
                return lhs.personId < rhs.personId
            }
        return try payloads(ids: active.prefix(Self.maxPeople).map(\.personId), detail: .recency)
    }

    /// Appends `text` to the person's note, signed and dated, rather than replacing it. The
    /// note is the user's own prose — nothing an agent leaves there may overwrite a word they
    /// wrote, and the signature is what tells them which lines are theirs.
    private func addNote(personId: String, text: String) throws {
        let writer = try writableStoreURL.map { try Store.open(at: $0) } ?? store
        guard try writer.person(id: personId) != nil else { throw AgentError.badArguments("No such person: \(personId).") }
        let existing = try writer.note(personId: personId)?.body ?? ""
        // An ISO date rather than a formatted one: this is prose that gets stored, so it
        // outlives the locale that wrote it — and "9 Rab. II 1448 AH" is not what the user
        // will be reading it in two years from now.
        let signed = "\(text)\n— \(client), \(Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash)))"
        let body = existing.isEmpty ? signed : existing + "\n\n" + signed
        try writer.upsertNote(Note(personId: personId, body: body))
    }

    // MARK: - Scope

    /// How much of a person an answer carries. Which fields each one may include is still the
    /// scope's decision — this only says what the tool is for.
    private enum Detail {
        /// A row in a list of matches: who they are and why they came up.
        case list
        /// A row in `recently_active`, which is about the relationship itself.
        case recency
        /// `get_person`: everything the scope allows, for one person.
        case full
    }

    private func payloads(ids: [String], why: [String: String] = [:], detail: Detail) throws -> [[String: Any]] {
        try ids.compactMap { id in
            guard let found = try store.person(id: id) else { return nil }
            return try payload(for: found, why: why[id], detail: detail)
        }
    }

    /// **The only place scope is applied.** Every field an answer can carry is decided here,
    /// from `settings.scope` — so raising or lowering the switch changes every tool at once,
    /// and no tool can quietly grow a field the switch never granted.
    ///
    /// Nothing read out of a message is here at any scope (§5.3). The relationship fields are
    /// what the Mac *derived* from those messages: a date and a count, never a word.
    private func payload(for person: Person, why: String?, detail: Detail) throws -> [String: Any] {
        let profile = try store.profile(personId: person.id)
        let facts = profile?.facts

        var sourceURLs = (facts.map { $0.companies + $0.achievements + $0.certificates + $0.experience } ?? []).flatMap(\.sources)
        if detail == .full {
            // The accepted research pages, for the one person a caller asked about by name.
            // A list answer leaves them out rather than running this query per row.
            sourceURLs += try store.pagesForAccepted(personId: person.id).map(\.url)
        }

        var payload: [String: Any] = ["id": person.id, "name": person.displayName]
        if let occupation = facts?.occupation ?? person.jobTitle, !occupation.isEmpty { payload["occupation"] = occupation }
        if let summary = facts?.summary, !summary.isEmpty { payload["summary"] = summary }
        payload["companies"] = Self.unique((facts?.companies.map(\.text) ?? []) + [person.organization].compactMap(\.self))
        payload["skills"] = facts?.canHelpWith ?? []
        payload["sources"] = Self.hosts(sourceURLs)
        if let why = safeWhy(why, facts: facts) { payload["why"] = why }

        if settings.scope.covers(.relationship), detail != .list {
            let signals = try store.signals(personId: person.id)
            if let lastContact = signals?.lastContact { payload["lastContact"] = lastContact.formatted(.iso8601) }
            if let interactions = signals?.interactions { payload["interactions"] = interactions }
        }

        if settings.scope.covers(.everything), detail == .full {
            // From the address book, not from the chats: `Channel` is what the user's own
            // contact card holds, which is the number they would read out themselves.
            let channels = try store.channels(personId: person.id)
            payload["phones"] = channels.filter { $0.kind == .phone }.map(\.normalized)
            payload["emails"] = channels.filter { $0.kind == .email }.map(\.normalized)
            if let note = try store.note(personId: person.id)?.body, !note.isEmpty { payload["note"] = note }
        }

        return payload
    }

    /// The matched line, unless it came out of the user's note and the scope does not include
    /// notes. `SearchService` searches the note body alongside the profile — which is right for
    /// the person who wrote it — so the `why` it hands back is the one field that can carry a
    /// note's words into an answer that was never allowed to quote one.
    private func safeWhy(_ why: String?, facts: ProfileFacts?) -> String? {
        guard let why, !why.isEmpty else { return nil }
        if settings.scope.covers(.everything) { return why }
        let lines = (facts?.searchableText ?? "").split(separator: "\n", omittingEmptySubsequences: true)
        return lines.contains(where: { $0.hasPrefix(why) }) ? why : nil
    }

    // MARK: - Arguments and text

    private static func string(_ value: Any?, _ complaint: String) throws -> String {
        guard let text = value as? String else { throw AgentError.badArguments(complaint) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentError.badArguments(complaint) }
        return trimmed
    }

    /// A number the client may have sent as a JSON integer, a double or a string, clamped into
    /// `range`. Out of range is clamped rather than refused: an agent asking for a hundred
    /// people has misjudged the question, not broken the protocol.
    ///
    /// `Int(exactly:)` rather than `Int(_:)` because the double comes off the wire: `1e400`
    /// decodes to infinity, and the trapping initializer would turn a malformed argument into a
    /// crashed server. A number too big to be an `Int` at all falls back to the default rather
    /// than to the nearest bound — it is not a number anybody meant.
    private static func int(_ value: Any?, default fallback: Int, in range: ClosedRange<Int>) -> Int {
        let asked = (value as? Int)
            ?? (value as? Double).flatMap { Int(exactly: $0.rounded()) }
            ?? (value as? String).flatMap(Int.init)
            ?? fallback
        return min(max(asked, range.lowerBound), range.upperBound)
    }

    /// The hosts behind some source URLs, deduplicated, `www.` dropped, in the order they were
    /// first seen. A host is the whole of a source an answer carries: "according to their
    /// GitHub" is what an agent should be able to say, and a full URL invites it to fetch.
    private static func hosts(_ urls: [String]) -> [String] {
        unique(urls.compactMap { url in
            guard let host = URL(string: url)?.host()?.lowercased() else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        })
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
