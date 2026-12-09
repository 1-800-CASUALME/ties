import Foundation

/// Talks to Anthropic's Messages API.
///
/// The schema goes in as JSON outputs (`output_config.format`), and the answer comes back as the
/// response's text block. Earlier versions offered the schema as a tool and forced the call with
/// `tool_choice`, which the current models refuse outright — Claude Opus 5.5 and Claude Sonnet
/// 5.5 answer a forced `tool_choice` with a 400 — so that shape survives only as the retry for a
/// model old enough not to know `output_config` at all.
///
/// Three things about the current models shape the request:
/// - They think before they answer, and the thinking counts against `max_tokens`, so the budget
///   is the API's recommended non-streaming default rather than the size of the answer.
/// - A safety classifier can decline a request with a 200 and `stop_reason: "refusal"`, so the
///   stop reason is read before the content is. The models that have a server-side fallback get
///   `fallbacks: "default"`, which re-runs a declined request on Anthropic's recommended model
///   inside the same call; Haiku has none and must not be sent one.
/// - JSON outputs accept a subset of JSON Schema. `AnthropicSchema.strict` drops the rest, the
///   way Anthropic's own SDKs do, and every caller re-checks what it decodes anyway.
public struct AnthropicProvider: AIProvider {
    /// The API version header Anthropic requires on every request.
    private static let apiVersion = "2023-06-01"
    private static let endpoint = "https://api.anthropic.com/v1/messages"
    /// The beta that turns on `fallbacks: "default"`.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Room for adaptive thinking plus a profile. Only what is used is billed.
    static let maxTokens = 16_000

    public let spec: ProviderSpec
    private let apiKey: String
    private let modelId: String
    private let client: any HTTPClient

    public init(spec: ProviderSpec, apiKey: String, model: String, client: any HTTPClient) {
        self.spec = spec
        self.apiKey = apiKey
        self.modelId = model
        self.client = client
    }

    /// The model every request names.
    public var model: String? { modelId }

    /// Whether this model has a server-side fallback to send declined requests to. Opus 5 and
    /// later, Sonnet 5.5 and the Fable line do; Claude Haiku 5.5 has none, and older models never
    /// heard of the parameter.
    static func hasServerSideFallback(_ model: String) -> Bool {
        ["claude-opus-5", "claude-sonnet-5-5", "claude-fable-5"].contains { model.hasPrefix($0) }
    }

    public func complete(
        system: String,
        user: String,
        schemaJSON: String,
        schemaName: String
    ) async throws -> Data {
        let schema = AnthropicSchema.strict(try SchemaJSON.value(schemaJSON))
        do {
            return try await send(system: system, user: user, schema: schema, schemaName: schemaName, asTool: false)
        } catch let error as HTTPError {
            // A model from before JSON outputs says so in a 400 that names the field. It still
            // knows forced tool calls, so it gets the shape it understands, once.
            guard case .status(400, let body) = error, Self.blamesJSONOutputs(body) else {
                throw ProviderError.from(error)
            }
            do {
                return try await send(system: system, user: user, schema: schema, schemaName: schemaName, asTool: true)
            } catch let retryError as HTTPError {
                throw ProviderError.from(retryError)
            }
        }
    }

    /// One round trip. Throws `HTTPError` untouched so `complete` can decide whether to retry,
    /// and `ProviderError` for anything about the answer itself.
    private func send(system: String, user: String, schema: Any, schemaName: String, asTool: Bool) async throws -> Data {
        guard let url = URL(string: Self.endpoint) else {
            throw ProviderError.badResponse("invalid endpoint: \(Self.endpoint)")
        }

        var body: [String: Any] = [
            "model": modelId,
            "max_tokens": Self.maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
        ]
        if asTool {
            body["tools"] = [[
                "name": schemaName,
                "description": "Return the result as this tool's input",
                "input_schema": schema,
            ] as [String: Any]]
            body["tool_choice"] = ["type": "tool", "name": schemaName]
        } else {
            body["output_config"] = ["format": ["type": "json_schema", "schema": schema] as [String: Any]]
        }

        var headers = [
            "x-api-key": apiKey,
            "anthropic-version": Self.apiVersion,
            "content-type": "application/json",
        ]
        if Self.hasServerSideFallback(modelId) {
            body["fallbacks"] = "default"
            headers["anthropic-beta"] = Self.fallbackBeta
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            throw ProviderError.badResponse("could not encode request: \(error)")
        }

        let response = try await client.post(url, headers: headers, body: data)
        return try Self.parse(response, schemaName: schemaName)
    }

    /// The JSON the model answered with: the text block of a JSON-outputs answer, or the input of
    /// the tool call a legacy answer made. Thinking blocks, and the marker a server-side fallback
    /// leaves between attempts, are skipped.
    static func parse(_ response: HTTPResponse, schemaName: String) throws -> Data {
        guard let envelope = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
            throw ProviderError.badResponse("unexpected response: \(response.text.prefix(300))")
        }

        switch envelope["stop_reason"] as? String {
        case "refusal":
            // A decline arrives as a success, possibly with no content at all. Reading the
            // content first would report "no answer" for what is really "won't answer".
            let category = (envelope["stop_details"] as? [String: Any])?["category"] as? String
            throw ProviderError.badResponse(
                "Claude declined to answer this one" + (category.map { " (\($0))" } ?? "") + "."
            )
        case "max_tokens":
            throw ProviderError.badResponse("Claude ran out of room before finishing the answer.")
        default:
            break
        }

        guard let content = envelope["content"] as? [[String: Any]] else {
            throw ProviderError.badResponse("unexpected response: \(response.text.prefix(300))")
        }
        if let call = content.first(where: { $0["type"] as? String == "tool_use" }),
           let input = call["input"],
           let inputData = try? JSONSerialization.data(withJSONObject: input) {
            return inputData
        }
        let text = content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderError.badResponse("no \(schemaName) in response: \(response.text.prefix(300))")
        }
        return Data(text.utf8)
    }

    /// True when a 400 is about the JSON-outputs field rather than about the prompt.
    static func blamesJSONOutputs(_ body: String) -> Bool {
        let lowercased = body.lowercased()
        return lowercased.contains("output_config") || lowercased.contains("output format")
            || lowercased.contains("structured output")
    }
}

/// The part of JSON Schema that Anthropic's JSON outputs accept.
///
/// The app's schemas are written for OpenAI's strict mode (`AISchemas`), which is close but not
/// the same: Anthropic's compiler rejects length and numeric bounds, and is happiest with
/// `anyOf` where a schema says `"type": ["string", "null"]`. Rather than keep a second copy of
/// every schema, the one copy is narrowed here on its way out. Nothing is lost that mattered:
/// every bound dropped here is re-applied after decoding (the judge's reason is re-capped, the
/// expander's terms are cut to forty characters).
enum AnthropicSchema {
    /// Keywords JSON outputs reject, from Anthropic's structured-outputs documentation.
    static let unsupported: Set<String> = [
        "minLength", "maxLength", "pattern",
        "minimum", "maximum", "exclusiveMinimum", "exclusiveMaximum", "multipleOf",
        "maxItems", "uniqueItems", "minProperties", "maxProperties",
    ]

    static func strict(_ schema: Any) -> Any {
        if let array = schema as? [Any] {
            return array.map(strict)
        }
        guard var object = schema as? [String: Any] else { return schema }

        for key in unsupported { object.removeValue(forKey: key) }
        // Only "none" or "at least one" survive the compiler.
        if let minItems = object["minItems"] as? Int, minItems > 1 {
            object["minItems"] = 1
        }
        for (key, value) in object {
            switch key {
            case "enum", "const", "required", "default", "examples":
                continue
            case "properties", "$defs", "definitions":
                // A map from names to schemas: the names are the user's, so a property that
                // happens to be called "pattern" or "minimum" must survive.
                if let named = value as? [String: Any] {
                    object[key] = named.mapValues(strict)
                }
            default:
                object[key] = strict(value)
            }
        }
        if let types = object["type"] as? [String] {
            object.removeValue(forKey: "type")
            let branches = types.map { ["type": $0] }
            object["anyOf"] = branches
        }
        return object
    }
}
