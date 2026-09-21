import Foundation

/// One line of JSON-RPC in, one line out — the whole of the MCP protocol Ties speaks.
///
/// It lives in `TiesCore` rather than in the `ties-mcp` executable so that the protocol has
/// tests: `swift test` cannot depend on a built binary, and a dispatcher that is only
/// reachable by spawning one is a dispatcher nobody checks. `main.swift` is then a loop over
/// `readLine()` and nothing else.
///
/// A dispatcher built with `service: nil` still speaks the protocol — it initializes, it lists
/// its tools — and answers every `tools/call` with `refusal` as an error result. That is the
/// shape a client can explain: "Ties is off" reaching the user beats a server that refuses to
/// start and leaves them reading a connection error.
public struct MCPDispatcher: Sendable {
    /// The version of the MCP protocol this server speaks, echoed from `initialize`.
    public static let protocolVersion = "2025-06-18"

    private let service: AgentService?
    private let refusal: String?
    private let clientName = ClientName()

    public init(service: AgentService?, refusal: String?) {
        self.service = service
        self.refusal = refusal
    }

    /// The reply line for `line`, or `nil` when there is nothing to answer — a notification, or
    /// a blank line. The reply never contains a newline of its own: JSON escapes the ones
    /// inside strings, and the framing is one message per line.
    public func handle(_ line: String) async -> String? {
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        guard let parsed = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": Self.error(-32700, "Parse error.")])
        }
        guard let request = parsed as? [String: Any], let method = request["method"] as? String else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": Self.error(-32600, "Not a JSON-RPC request object.")])
        }
        let params = request["params"] as? [String: Any] ?? [:]

        // Read before the answer, because `initialize` is both a request and the only place the
        // client ever says its name — and a notification's side effect still has to happen.
        if method == "initialize", let name = (params["clientInfo"] as? [String: Any])?["name"] as? String, !name.isEmpty {
            await clientName.set(name)
        }

        let outcome = await respond(to: method, params: params)

        // A notification has no id, and JSON-RPC forbids answering one — including to say the
        // method was unknown.
        guard let id = request["id"], !(id is NSNull) else { return nil }
        switch outcome {
        case .result(let result): return encode(["jsonrpc": "2.0", "id": id, "result": result])
        case .failure(let code, let message): return encode(["jsonrpc": "2.0", "id": id, "error": Self.error(code, message)])
        case .none: return nil
        }
    }

    private enum Outcome {
        case result([String: Any])
        case failure(code: Int, message: String)
        /// Nothing to say even to a request: only `notifications/*`, which never carry an id.
        case none
    }

    private func respond(to method: String, params: [String: Any]) async -> Outcome {
        switch method {
        case "initialize":
            return .result([
                "protocolVersion": Self.protocolVersion,
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "ties", "version": TiesCore.version],
            ])

        case "ping":
            return .result([:])

        case "tools/list":
            // Listed even when the service is off: an agent that can read the tool descriptions
            // can tell the user what turning Ties on would give them.
            return .result(["tools": AgentService.toolDefinitions])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return .failure(code: -32602, message: "tools/call needs a tool name.")
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard var service = self.service else {
                return .result(Self.toolError(refusal ?? AgentError.disabled.message))
            }
            service.client = await clientName.value
            do {
                let result = try await service.call(name, arguments: arguments)
                return .result(["content": [["type": "text", "text": encode(result)]], "isError": false])
            } catch let error as AgentError {
                // A refusal is an answer, not a protocol failure: the MCP spec puts tool errors
                // in the result so the model reads them and can act on what they say.
                return .result(Self.toolError(error.message))
            } catch {
                // The detail goes to the log, not to the client: a database error carries SQL
                // and column names, and this client is a program that reads everything it is
                // told and may act on it.
                FileHandle.standardError.write(Data("ties-mcp: \(name) failed: \(error)\n".utf8))
                return .result(Self.toolError("Ties could not answer that."))
            }

        default:
            if method.hasPrefix("notifications/") { return .none }
            return .failure(code: -32601, message: "Unknown method: \(method).")
        }
    }

    private static func toolError(_ text: String) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": true]
    }

    private static func error(_ code: Int, _ message: String) -> [String: Any] {
        ["code": code, "message": message]
    }

    /// One line of JSON. Keys are sorted so two identical answers are identical bytes, which is
    /// what makes a transcript of a session worth diffing.
    private func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            // Only reachable if a tool built something JSONSerialization cannot write, which is
            // a bug here rather than a bad request — so it is reported as one, not swallowed.
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Ties built a reply it could not serialize."}}"#
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The client's name, from `initialize`, held apart from the service: it arrives in one
    /// message and is stamped on every call after it, and an actor is the small amount of
    /// machinery that makes that safe without making `handle` mutating.
    private actor ClientName {
        /// What the audit line says when the client never introduced itself.
        private(set) var value = "agent"

        func set(_ name: String) {
            value = name
        }
    }
}
