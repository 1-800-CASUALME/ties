import Foundation

/// One tool call by an agent: who asked, which tool, what they asked, and how many people came
/// back — never the people (MCP spec §5.5). *Claude Code asked "who knows Stripe onboarding" — 3
/// people, 14:22* is the line the settings pane builds from this.
public struct AgentAuditEntry: Codable, Sendable, Equatable {
    public var at: Date
    /// The client's name from MCP `initialize`, or "agent" when it gave none.
    public var client: String
    public var tool: String
    /// The query, the person id, the days — whatever the call was about. Never a note's text.
    public var query: String
    public var count: Int

    public init(at: Date, client: String, tool: String, query: String, count: Int) {
        self.at = at
        self.client = client
        self.tool = tool
        self.query = query
        self.count = count
    }
}

/// The audit trail: a JSONL file beside the database, one entry per line, appended by the server
/// and read by the app. A file rather than a table because the server opens the database
/// read-only and must stay that way — a bug in it cannot corrupt anything it cannot write — and
/// because an append with `O_APPEND` is atomic for lines this short, so two servers (two agents,
/// two terminals) can write to it at once without a lock.
public struct AgentAudit: Sendable {
    public let url: URL

    /// `<dir>/agent-audit.jsonl`, beside `agent.json`.
    public init(url: URL) {
        self.url = url
    }

    /// `<dir>/agent-audit.jsonl`, beside the database at `storeURL`.
    public static func defaultURL(beside storeURL: URL) -> URL {
        storeURL.deletingLastPathComponent().appendingPathComponent("agent-audit.jsonl")
    }

    /// Appends one line. The file is created with mode 0600 like `agent.json`: the queries in it
    /// are the user's questions about their friends.
    public func append(_ entry: AgentAuditEntry) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(entry)
        line.append(UInt8(ascii: "\n"))

        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: line)
        try handle.close()
    }

    /// The last `limit` entries, newest first. A line that will not decode — the tail of a write
    /// that was cut off, a hand edit — is skipped rather than hiding every line before it.
    public func recent(limit: Int = 100) throws -> [AgentAuditEntry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { try? decoder.decode(AgentAuditEntry.self, from: Data($0.utf8)) }
        return Array(entries.suffix(max(limit, 0)).reversed())
    }

    /// Empties the trail. Removing the file rather than truncating it, so a server holding it
    /// open for append starts a fresh one on its next line instead of writing into the old inode.
    public func clear() throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
}
