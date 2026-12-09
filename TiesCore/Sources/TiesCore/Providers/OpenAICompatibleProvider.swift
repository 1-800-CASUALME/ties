import Foundation

/// Talks to anything that speaks OpenAI's `/chat/completions`: the free and paid clouds in
/// the catalogue, plus every local runner (Ollama, LM Studio, llama.cpp, …), which is why
/// this one provider covers most of the catalogue.
///
/// Structured output is requested with `response_format: json_schema` in strict mode, at
/// `temperature: 0`. Plenty of OpenAI-compatible servers implement the endpoint but not the
/// schema field, and reasoning models refuse any temperature but their own, so a 400 that names
/// either is answered by retrying without it — the same request, degraded, rather than a failed
/// call. That belongs to `complete`, so it covers every schema the app asks for.
public struct OpenAICompatibleProvider: AIProvider {
    public let spec: ProviderSpec
    private let baseURL: String
    private let apiKey: String?
    private let modelId: String
    private let extraHeaders: [String: String]
    private let client: any HTTPClient

    public init(
        spec: ProviderSpec,
        baseURL: String,
        apiKey: String?,
        model: String,
        extraHeaders: [String: String] = [:],
        client: any HTTPClient
    ) {
        self.spec = spec
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.modelId = model
        self.extraHeaders = extraHeaders
        self.client = client
    }

    /// The model every request names.
    public var model: String? { modelId }

    public func complete(
        system: String,
        user: String,
        schemaJSON: String,
        schemaName: String
    ) async throws -> Data {
        let schema = try SchemaJSON.value(schemaJSON)
        var request = Request(system: system, schema: schema, temperature: 0)
        // Each 400 that blames one optional field takes that field away and tries again, so a
        // server that refuses both gets there in three calls; once nothing is left to drop,
        // `degraded` says so and the 400 is the answer.
        while true {
            do {
                return try await send(request, user: user, schemaName: schemaName)
            } catch let error as HTTPError {
                guard case .status(400, let body) = error, let degraded = request.degraded(by: body, schemaJSON: schemaJSON) else {
                    throw ProviderError.from(error)
                }
                request = degraded
            }
        }
    }

    /// The parts of a request that a server can refuse and still be talked to without.
    ///
    /// `temperature: 0` keeps an extraction repeatable on the models that honour it, but
    /// OpenAI's reasoning models (the GPT-5 family and the o-series) accept only their default
    /// and answer anything else with a 400 that names the field. Strict `json_schema` is the
    /// same story on plenty of local servers. Either is dropped on the 400 that names it.
    struct Request {
        var system: String
        var schema: Any?
        var temperature: Double?

        func degraded(by body: String, schemaJSON: String) -> Request? {
            let lowercased = body.lowercased()
            if temperature != nil, lowercased.contains("temperature") {
                var next = self
                next.temperature = nil
                return next
            }
            if schema != nil, lowercased.contains("response_format") || lowercased.contains("json_schema") {
                var next = self
                next.schema = nil
                next.system = "\(system)\n\nReturn only JSON matching this schema:\n\(schemaJSON)"
                return next
            }
            return nil
        }
    }

    /// One `/chat/completions` round trip. A `schema` asks for strict structured output; `nil`
    /// asks for plain JSON mode. Throws `HTTPError` untouched so the caller can decide between
    /// retrying and mapping, and `ProviderError` for anything about the answer's shape.
    private func send(_ request: Request, user: String, schemaName: String) async throws -> Data {
        guard let url = URL(string: "\(baseURL.trimmingTrailingSlashes())/chat/completions") else {
            throw ProviderError.badResponse("invalid base URL: \(baseURL)")
        }

        var body: [String: Any] = [
            "model": modelId,
            "messages": [
                ["role": "system", "content": request.system],
                ["role": "user", "content": user],
            ],
        ]
        if let temperature = request.temperature {
            body["temperature"] = temperature
        }
        if let schema = request.schema {
            body["response_format"] = [
                "type": "json_schema",
                "json_schema": [
                    "name": schemaName,
                    "strict": true,
                    "schema": schema,
                ] as [String: Any],
            ]
        } else {
            body["response_format"] = ["type": "json_object"]
        }

        let data: Data
        do {
            data = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        } catch {
            throw ProviderError.badResponse("could not encode request: \(error)")
        }

        var headers = extraHeaders
        headers["Content-Type"] = "application/json"
        if let apiKey, !apiKey.isEmpty { headers["Authorization"] = "Bearer \(apiKey)" }

        let response = try await client.post(url, headers: headers, body: data)
        return try parse(response)
    }

    /// The assistant message's content as the bytes the caller decodes.
    private func parse(_ response: HTTPResponse) throws -> Data {
        let envelope = try? JSONSerialization.jsonObject(with: response.body)
        guard
            let choices = (envelope as? [String: Any])?["choices"] as? [[String: Any]],
            let message = choices.first?["message"] as? [String: Any]
        else {
            throw ProviderError.badResponse("unexpected response: \(response.text.prefix(300))")
        }

        if let content = message["content"] as? String, !content.isEmpty {
            return Data(content.utf8)
        }
        // A reasoning model on some servers (Mistral Large 4) answers with a list of chunks —
        // its thinking, then the text — instead of a string. Only the text is the answer.
        if let chunks = message["content"] as? [[String: Any]] {
            let text = chunks
                .filter { ($0["type"] as? String) == "text" }
                .compactMap { $0["text"] as? String }
                .joined()
            if !text.isEmpty { return Data(text.utf8) }
        }
        // A strict-mode model that declines answers with `refusal` and a null `content`.
        if let refusal = message["refusal"] as? String, !refusal.isEmpty {
            throw ProviderError.badResponse(refusal)
        }
        throw ProviderError.badResponse("empty response from \(spec.name)")
    }
}

extension String {
    /// Trims trailing `/` so a base URL pasted with or without one builds the same path.
    func trimmingTrailingSlashes() -> String {
        var trimmed = Substring(self)
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return String(trimmed)
    }
}
