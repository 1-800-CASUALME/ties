import Foundation
import TiesCore

/// `ties-mcp` — the MCP server that lets an agent ask the user's own network who they know.
///
/// **Why stdio and not a socket.** The design (§5.4) asked for a Unix domain socket in the
/// app's container, for the property that nothing off this Mac can reach it even by accident.
/// MCP's stdio transport has that property more simply: the client *spawns this process* and
/// talks to it over the pipe it was born with. There is no address, so there is nothing to
/// find, nothing to connect to twice, and nothing left listening when the client exits. The
/// token from §5.4 stays, because the file the client reads it from is the thing that says the
/// user meant to hand this network to that agent.
///
/// **Why the database is opened read-only.** This is the one program in Ties that acts on
/// somebody else's initiative, so a bug in it must not be able to corrupt the file the app
/// owns. It opens read-only (`Store.openReadOnly`), and the audit trail it writes is a JSONL
/// file beside the database rather than a table, so even the logging cannot touch the
/// database. `add_note` is the single exception: when the user has allowed notes, that one
/// call opens its own writable connection for the length of the write and nothing else does.
///
/// **What it speaks.** Newline-delimited JSON-RPC 2.0 on stdin/stdout, protocol version
/// `2025-06-18`. Everything it says to a client is a line on stdout; everything it says about
/// itself goes to stderr, because a log line on stdout is a protocol error.
enum TiesMCP {
    static func main() async {
        let environment = ProcessInfo.processInfo.environment
        // `TIES_DB` points a test — or a second copy of the app — at another database. Without
        // it the server reads exactly the file the app writes.
        let databaseURL = environment["TIES_DB"].map { URL(fileURLWithPath: $0) } ?? Store.defaultURL
        let settings = AgentSettings.load(from: AgentSettings.defaultURL(beside: databaseURL))

        let dispatcher = make(databaseURL: databaseURL, settings: settings, token: environment["TIES_AGENT_TOKEN"])

        while let line = readLine(strippingNewline: true) {
            guard let reply = await dispatcher.handle(line) else { continue }
            print(reply)
            // The client is blocked on this line, and stdout to a pipe is block-buffered:
            // without the flush the answer sits in this process until the buffer fills.
            fflush(stdout)
        }
    }

    /// The dispatcher for this run: one that answers, or one that speaks the protocol and
    /// refuses every call with a sentence saying why. A server that exits instead leaves the
    /// user reading their agent's connection error, which says nothing about the switch.
    private static func make(databaseURL: URL, settings: AgentSettings?, token: String?) -> MCPDispatcher {
        guard let settings, settings.enabled else {
            return refusing("Ties agents are off. Turn them on in Ties › Settings › Agents.")
        }
        guard settings.accepts(token: token) else {
            return refusing("Bad token.")
        }
        guard FileManager.default.fileExists(atPath: databaseURL.path) else {
            return refusing("Ties has no database at \(databaseURL.path) yet. Open Ties once, then start this server again.")
        }
        do {
            let store = try Store.openReadOnly(at: databaseURL)
            let service = AgentService(
                store: store,
                // The app writes vectors with this embedder too; `SearchService` skips any
                // vector another one wrote rather than comparing across two spaces, so the
                // worst a mismatch costs here is the semantic half of a search.
                embedder: NLContextualEmbedder(),
                settings: settings,
                audit: AgentAudit(url: AgentAudit.defaultURL(beside: databaseURL)),
                client: "agent",
                writableStoreURL: settings.allowNotes ? databaseURL : nil
            )
            log("serving \(databaseURL.path) at scope \(settings.scope.rawValue)\(settings.allowNotes ? ", notes allowed" : "")")
            return MCPDispatcher(service: service, refusal: nil)
        } catch StoreError.schemaBehind {
            return refusing("The Ties database is older than this server. Open Ties once to bring it forward.")
        } catch {
            return refusing("Ties could not open its database: \(error)")
        }
    }

    private static func refusing(_ reason: String) -> MCPDispatcher {
        log(reason)
        return MCPDispatcher(service: nil, refusal: reason)
    }

    /// stderr, always: stdout carries the protocol, and a stray line on it desynchronizes a
    /// client mid-conversation.
    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("ties-mcp: \(message)\n".utf8))
    }
}

await TiesMCP.main()
