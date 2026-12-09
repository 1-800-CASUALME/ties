import Testing
import Foundation
@testable import TiesCore

@Test func chunkerRespectsBoundaries() {
    let text = (0..<50).map { "Sentence number \($0) is here." }.joined(separator: " ")
    let chunks = TextChunker.chunks(text, maxTokens: 30)   // ≈120 chars
    #expect(chunks.count > 5)
    #expect(chunks.allSatisfy { $0.count <= 130 && !$0.hasPrefix(" ") })
    #expect(chunks.joined(separator: " ").replacingOccurrences(of: "  ", with: " ") == text)
}

@Test func schemaDecodeIsTolerant() throws {
    let f = try ProfileFactsSchema.decode(Data("```json\n{\"occupation\":\"CTO\",\"companies\":[{\"text\":\"Acme\",\"sources\":[\"s1\"]}],\"canHelpWith\":[\"Cloud\"]}\n```".utf8))
    #expect(f.occupation == "CTO"); #expect(f.companies.first?.sources == ["s1"]); #expect(f.achievements.isEmpty)
}

@Test func mergerDedupes() {
    let a = ProfileFacts(occupation: "CTO", companies: [Fact(text: "Acme", sources: ["1"])], canHelpWith: ["Cloud", "hiring"])
    let b = ProfileFacts(occupation: nil, companies: [Fact(text: "ACME", sources: ["2"])], canHelpWith: ["cloud", "sales"])
    let m = FactsMerger.merge([a, b])
    #expect(m.occupation == "CTO"); #expect(m.companies.count == 1); #expect(m.companies[0].sources == ["1", "2"])
    #expect(m.canHelpWith == ["cloud", "hiring", "sales"])
}

@Test func openAIProviderSendsSchemaAndParses() async throws {
    let http = FakeHTTP()
    http.routes = [("chat/completions", 200, Data(#"{"choices":[{"message":{"content":"{\"occupation\":\"Baker\",\"companies\":[],\"achievements\":[],\"certificates\":[],\"experience\":[],\"canHelpWith\":[\"bread\"]}"}}]}"#.utf8))]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://api.groq.com/openai/v1", apiKey: "k", model: "m", client: http)
    let f = try await p.extractChunk(system: "s", user: "u")
    #expect(f.occupation == "Baker"); #expect(f.canHelpWith == ["bread"])
    #expect(http.requested.first == "https://api.groq.com/openai/v1/chat/completions")
}

@Test func openAIProviderMapsUnauthorized() async {
    let http = FakeHTTP(); http.routes = [("chat/completions", 401, Data())]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)
    await #expect(throws: ProviderError.self) { try await p.extractChunk(system: "s", user: "u") }
}

@Test func claudeCLIProviderParsesStructuredOutput() async throws {
    let p = ClaudeCLIProvider(spec: ProviderCatalog.spec("claude-cli")!, executable: "/fake/claude") { exe, args, stdin in
        #expect(exe == "/fake/claude")
        #expect(args.contains("--json-schema")); #expect(stdin?.contains("u") == true)
        return CLIRunResult(stdout: #"{"type":"result","structured_output":{"occupation":"Pilot","companies":[],"achievements":[],"certificates":[],"experience":[],"canHelpWith":[]}}"#, stderr: "", status: 0)
    }
    #expect(try await p.extractChunk(system: "s", user: "u").occupation == "Pilot")
}

@Test func codexCLIProviderRunsWithoutTools() async throws {
    let facts = #"{"occupation":"Pilot","companies":[],"achievements":[],"certificates":[],"experience":[],"canHelpWith":[]}"#
    let p = CodexCLIProvider(spec: ProviderCatalog.spec("codex-cli")!, executable: "/fake/codex") { exe, args, stdin in
        #expect(exe == "/fake/codex")
        #expect(args.first == "exec")
        #expect(stdin == nil)
        // The scraped page text is untrusted, so the shell is sandboxed read-only, the user's
        // config (and with it their MCP servers) is not loaded, and web search is off.
        #expect(args.contains("--sandbox")); #expect(args.contains("read-only"))
        #expect(args.contains("--ignore-user-config"))
        #expect(args.contains("--ephemeral"))
        #expect(args.contains("tools.web_search=false"))
        #expect(args.contains("mcp_servers={}"))
        #expect(args.last?.hasPrefix("Do not use any tools") == true)
        return CLIRunResult(stdout: facts, stderr: "", status: 0)
    }
    #expect(try await p.extractChunk(system: "s", user: "u").occupation == "Pilot")
}

@Test func geminiCLIProviderDeniesEveryToolByPolicy() async throws {
    let facts = #"{"occupation":"Pilot","companies":[],"achievements":[],"certificates":[],"experience":[],"canHelpWith":[]}"#
    let p = GeminiCLIProvider(spec: ProviderCatalog.spec("gemini-cli")!, executable: "/fake/gemini") { exe, args, stdin in
        #expect(exe == "/fake/gemini")
        #expect(stdin == nil)
        #expect(args.contains("-p")); #expect(args.contains("--output-format")); #expect(args.contains("json"))
        // The CLI has no "no tools" flag, so tools are denied through its policy engine.
        let policyIndex = try #require(args.firstIndex(of: "--policy"))
        let policy = try String(contentsOf: URL(fileURLWithPath: args[policyIndex + 1]), encoding: .utf8)
        #expect(policy.contains(#"toolName = "*""#))
        #expect(policy.contains(#"decision = "deny""#))
        #expect(args.contains { $0.hasPrefix("Do not use any tools") })
        return CLIRunResult(stdout: #"{"response":"\#(facts.replacingOccurrences(of: "\"", with: "\\\""))"}"#, stderr: "", status: 0)
    }
    #expect(try await p.extractChunk(system: "s", user: "u").occupation == "Pilot")
}

@Test func geminiCLIProviderRemovesItsPolicyFile() async throws {
    nonisolated(unsafe) var policyPath: String?
    let p = GeminiCLIProvider(spec: ProviderCatalog.spec("gemini-cli")!, executable: "/fake/gemini") { _, args, _ in
        policyPath = args.firstIndex(of: "--policy").map { args[$0 + 1] }
        return CLIRunResult(stdout: #"{"response":"{}"}"#, stderr: "", status: 0)
    }
    _ = try? await p.extractChunk(system: "s", user: "u")
    let path = try #require(policyPath)
    #expect(!FileManager.default.fileExists(atPath: path))
}

@Test func cliRunnerRunsRealProcess() async throws {
    let r = try await CLIRunner.run(executable: "/bin/echo", arguments: ["hi"], stdin: nil)
    #expect(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "hi"); #expect(r.status == 0)
}

@Test func defaultExtractChunksAndMerges() async throws {
    struct Echo: AIProvider {
        let spec = ProviderCatalog.spec("custom")!
        // Keyed on the prompt's length: a stable per-chunk identity that doesn't depend on
        // where the chunk boundary happened to land.
        func complete(system: String, user: String, schemaJSON: String, schemaName: String) async throws -> Data {
            Data(#"{"canHelpWith":["\#(user.count)"]}"#.utf8)
        }
        func validate() async throws {}
    }
    let p = Person(givenName: "A", familyName: "B")
    let pages = (0..<6).map { SourcePage(candidateId: "c", url: "https://p\($0)", title: "t", snippet: nil, bodyText: String(repeating: "word ", count: 3000), kind: .page) }
    let f = try await Echo().extract(ExtractionInput(person: p, channels: [], pages: pages))
    #expect(f.canHelpWith.count >= 2)   // more than one chunk was processed and merged
}

// MARK: - Fix round 1: source markers, stdin safety, and the paths the brief's tests miss

@Test func everySourceLineKeepsItsMarkerAcrossChunks() {
    let body = (0..<80).map { "Fact number \($0) about the person." }.joined(separator: " ")
    let pages = (0..<2).map {
        SourcePage(candidateId: "c", url: "https://p\($0)", title: "Page \($0)", snippet: "a snippet", bodyText: body, kind: .page)
    }
    let chunks = ExtractionPrompt.chunkedSources(pages, maxTokens: 40)   // ≈160 chars
    #expect(chunks.count > 2)
    let lines = chunks.flatMap { $0.split(separator: "\n") }
        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    #expect(lines.count >= chunks.count)
    #expect(lines.allSatisfy { $0.hasPrefix("[src:") })
    // Both pages' markers survive, so facts from either can still be cited.
    let document = chunks.joined(separator: "\n")
    for page in pages { #expect(document.contains("[src:\(page.id)]")) }
}

/// OpenAI's reasoning models take only their default temperature and say so in a 400. The
/// request goes again without it — and keeps its strict schema, which was never the problem.
@Test func openAIProviderRetriesWithoutATemperatureTheModelRefuses() async throws {
    let http = FakeHTTP()
    http.scripted = [
        (400, Data(#"{"error":{"message":"Unsupported value: 'temperature' does not support 0 with this model. Only the default (1) value is supported.","param":"temperature"}}"#.utf8)),
        (200, Data(#"{"choices":[{"message":{"content":"{\"occupation\":\"Baker\",\"canHelpWith\":[\"bread\"]}"}}]}"#.utf8)),
    ]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("openai")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)
    let f = try await p.extractChunk(system: "s", user: "u")

    #expect(f.occupation == "Baker")
    #expect(http.requested.count == 2)
    #expect(String(decoding: http.sentBodies[0], as: UTF8.self).contains(#""temperature":0"#))
    let retry = String(decoding: http.sentBodies[1], as: UTF8.self)
    #expect(!retry.contains("temperature"))
    #expect(retry.contains("json_schema"))
}

/// A 400 about something else entirely is the answer, not a reason to keep trying.
@Test func openAIProviderStopsAtA400ItCannotDegradeAround() async throws {
    let http = FakeHTTP()
    http.scripted = [(400, Data(#"{"error":{"message":"model 'nope' does not exist"}}"#.utf8))]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("openai")!, baseURL: "https://x/v1", apiKey: "k", model: "nope", client: http)
    await #expect(throws: ProviderError.self) { try await p.extractChunk(system: "s", user: "u") }
    #expect(http.requested.count == 1)
}

/// Mistral Large 4 always reasons, and answers with its thinking and its text as a list of
/// chunks rather than a string. The text chunk is the answer.
@Test func openAIProviderReadsAnAnswerSentAsContentChunks() async throws {
    let http = FakeHTTP()
    http.routes = [("chat/completions", 200, Data(#"{"choices":[{"message":{"role":"assistant","content":[{"type":"thinking","thinking":[{"type":"text","text":"hmm"}]},{"type":"text","text":"{\"occupation\":\"Baker\",\"canHelpWith\":[]}"}]}}]}"#.utf8))]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("mistral")!, baseURL: "https://x/v1", apiKey: "k", model: "mistral-large-latest", client: http)
    #expect(try await p.extractChunk(system: "s", user: "u").occupation == "Baker")
}

@Test func openAIProviderRetriesWithoutJSONSchema() async throws {
    let http = FakeHTTP()
    http.scripted = [
        (400, Data(#"{"error":{"message":"response_format.type json_schema is not supported"}}"#.utf8)),
        (200, Data(#"{"choices":[{"message":{"content":"{\"occupation\":\"Baker\",\"canHelpWith\":[\"bread\"]}"}}]}"#.utf8)),
    ]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)
    let f = try await p.extractChunk(system: "s", user: "u")

    #expect(f.occupation == "Baker"); #expect(f.canHelpWith == ["bread"])
    #expect(http.requested.count == 2)
    let retry = String(decoding: http.sentBodies[1], as: UTF8.self)
    #expect(retry.contains("json_object"))
    #expect(!retry.contains("json_schema"))
    #expect(retry.contains("Return only JSON matching this schema"))
}

@Test func openAIProviderMapsStatusesToProviderErrors() async {
    func provider(_ status: Int, _ body: Data = Data()) -> OpenAICompatibleProvider {
        let http = FakeHTTP(); http.scripted = [(status, body)]
        return OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)
    }
    await #expect(throws: ProviderError.unauthorized) { try await provider(401).extractChunk(system: "s", user: "u") }
    await #expect(throws: ProviderError.unauthorized) { try await provider(403).extractChunk(system: "s", user: "u") }
    await #expect(throws: ProviderError.contextTooLarge) { try await provider(413).extractChunk(system: "s", user: "u") }
    await #expect(throws: ProviderError.contextTooLarge) {
        try await provider(400, Data(#"{"error":"maximum context length exceeded"}"#.utf8)).extractChunk(system: "s", user: "u")
    }
}

@Test func anthropicProviderReadsJSONOutputsAndSendsAuthHeaders() async throws {
    let http = FakeHTTP()
    // What a current model sends: a thinking block (empty by default) before the text block.
    http.routes = [("v1/messages", 200, Data(#"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"occupation\":\"Chef\",\"summary\":null,\"companies\":[{\"text\":\"Acme\",\"sources\":[\"s1\"]}],\"achievements\":[],\"certificates\":[],\"experience\":[],\"canHelpWith\":[\"pastry\"]}"}]}"#.utf8))]
    let p = AnthropicProvider(spec: ProviderCatalog.spec("anthropic")!, apiKey: "sk-test", model: "claude-haiku-5-5", client: http)
    let f = try await p.extractChunk(system: "s", user: "u")

    #expect(f.occupation == "Chef"); #expect(f.companies.first?.sources == ["s1"]); #expect(f.canHelpWith == ["pastry"])
    #expect(http.requested.first == "https://api.anthropic.com/v1/messages")
    #expect(http.sentHeaders.first?["x-api-key"] == "sk-test")
    #expect(http.sentHeaders.first?["anthropic-version"] == "2023-06-01")
    // Haiku has no server-side fallback, and must not be sent one.
    #expect(http.sentHeaders.first?["anthropic-beta"] == nil)

    let sent = try #require(try JSONSerialization.jsonObject(with: http.sentBodies[0]) as? [String: Any])
    #expect(sent["tool_choice"] == nil)
    #expect(sent["fallbacks"] == nil)
    #expect(sent["max_tokens"] as? Int == AnthropicProvider.maxTokens)
    let format = try #require((sent["output_config"] as? [String: Any])?["format"] as? [String: Any])
    #expect(format["type"] as? String == "json_schema")
    let schema = try #require(format["schema"] as? [String: Any])
    let occupation = try #require((schema["properties"] as? [String: Any])?["occupation"] as? [String: Any])
    // `["string", "null"]` goes out as the `anyOf` Anthropic's compiler expects.
    #expect(occupation["type"] == nil)
    #expect((occupation["anyOf"] as? [[String: String]])?.map { $0["type"] ?? "" } == ["string", "null"])
}

/// Opus 5.5 and Sonnet 5.5 answer a forced `tool_choice` with a 400, and their safety
/// classifiers can decline: they get JSON outputs and Anthropic's default fallback.
@Test func theCurrentSmartModelsGetJSONOutputsAndTheDefaultFallback() async throws {
    for model in ["claude-sonnet-5-5", "claude-opus-5-5"] {
        let http = FakeHTTP()
        http.routes = [("v1/messages", 200, Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"{\"verdict\":\"yes\"}"}]}"#.utf8))]
        let p = AnthropicProvider(spec: ProviderCatalog.spec("anthropic")!, apiKey: "sk-test", model: model, client: http)
        _ = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
        let sent = try #require(try JSONSerialization.jsonObject(with: http.sentBodies[0]) as? [String: Any])
        #expect(sent["model"] as? String == model)
        #expect(sent["tool_choice"] == nil)
        #expect(sent["fallbacks"] as? String == "default")
        #expect(http.sentHeaders.first?["anthropic-beta"] == AnthropicProvider.fallbackBeta)
    }
    #expect(!AnthropicProvider.hasServerSideFallback("claude-haiku-5-5"))
    #expect(!AnthropicProvider.hasServerSideFallback("claude-sonnet-4-6"))
}

/// A decline is a 200 with no usable content. It has to read as a decline, not as "no answer".
@Test func aRefusalIsReportedAsOneBeforeTheContentIsRead() async throws {
    let http = FakeHTTP()
    http.routes = [("v1/messages", 200, Data(#"{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"general_harms"},"content":[]}"#.utf8))]
    let p = AnthropicProvider(spec: ProviderCatalog.spec("anthropic")!, apiKey: "sk-test", model: "claude-sonnet-5-5", client: http)
    await #expect(throws: ProviderError.badResponse("Claude declined to answer this one (general_harms).")) {
        _ = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    }
}

/// A model from before JSON outputs says so in a 400. It still knows forced tool calls.
@Test func aModelWithoutJSONOutputsGetsTheToolShapeOnce() async throws {
    let http = FakeHTTP()
    http.scripted = [
        (400, Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"output_config.format: not supported for this model"}}"#.utf8)),
        (200, Data(#"{"stop_reason":"tool_use","content":[{"type":"text","text":"ok"},{"type":"tool_use","name":"judge_verdict","input":{"verdict":"yes"}}]}"#.utf8)),
    ]
    let p = AnthropicProvider(spec: ProviderCatalog.spec("anthropic")!, apiKey: "sk-test", model: "claude-3-haiku", client: http)
    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["verdict"] as? String == "yes")
    #expect(http.sentBodies.count == 2)
    let retry = String(decoding: http.sentBodies[1], as: UTF8.self)
    #expect(retry.contains(#""tool_choice""#))
    #expect(!retry.contains("output_config"))
}

/// What JSON outputs reject goes; the names of the user's own properties do not.
@Test func theSchemaSentToAnthropicDropsOnlyWhatItsCompilerRejects() throws {
    let narrowed = try #require(AnthropicSchema.strict(try SchemaJSON.value(AISchemas.judgement)) as? [String: Any])
    let properties = try #require(narrowed["properties"] as? [String: Any])
    let reason = try #require(properties["reason"] as? [String: Any])
    #expect(reason["maxLength"] == nil)
    #expect(reason["type"] as? String == "string")
    #expect(narrowed["additionalProperties"] as? Bool == false)
    #expect(narrowed["required"] as? [String] == ["candidateId", "confidence", "reason"])

    let odd = #"{"type":"object","properties":{"pattern":{"type":"string","pattern":"^a"},"minimum":{"type":"integer","minimum":3}},"required":["pattern","minimum"],"additionalProperties":false}"#
    let kept = try #require(AnthropicSchema.strict(try SchemaJSON.value(odd)) as? [String: Any])
    let keptProperties = try #require(kept["properties"] as? [String: Any])
    #expect(Set(keptProperties.keys) == ["pattern", "minimum"])
    #expect((keptProperties["pattern"] as? [String: Any])?["pattern"] == nil)
    #expect((keptProperties["minimum"] as? [String: Any])?["minimum"] == nil)
}

@Test func factoryBuildsProvidersOrSaysWhyItCannot() throws {
    let http = FakeHTTP()
    let openai = try ProviderFactory.make(spec: ProviderCatalog.spec("openai")!, config: nil, apiKey: "k", detected: .unavailable, client: http)
    #expect(openai is OpenAICompatibleProvider); #expect(openai.spec.id == "openai")

    let claude = try ProviderFactory.make(spec: ProviderCatalog.spec("claude-cli")!, config: nil, apiKey: nil, detected: .available("/usr/local/bin/claude"), client: http)
    #expect(claude is ClaudeCLIProvider)

    #expect(throws: ProviderError.notInstalled("Claude Code")) {
        try ProviderFactory.make(spec: ProviderCatalog.spec("claude-cli")!, config: nil, apiKey: nil, detected: .unavailable, client: http)
    }
    #expect(throws: ProviderError.unavailable("Apple Intelligence")) {
        try ProviderFactory.make(spec: ProviderCatalog.spec("apple")!, config: nil, apiKey: nil, detected: .available("Apple Intelligence"), client: http)
    }
}

@Test func extractHalvesAChunkThatOverflowsContext() async throws {
    actor Calls {
        private(set) var count = 0
        func record() { count += 1 }
    }
    struct Picky: AIProvider {
        let spec = ProviderCatalog.spec("custom")!
        let limit: Int
        let calls: Calls
        func complete(system: String, user: String, schemaJSON: String, schemaName: String) async throws -> Data {
            await calls.record()
            if user.count > limit { throw ProviderError.contextTooLarge }
            return Data(#"{"canHelpWith":["ok"]}"#.utf8)
        }
        func validate() async throws {}
    }

    let body = (0..<1000).map { "Fact number \($0) about the person." }.joined(separator: " ")   // ≈34k chars
    let page = SourcePage(candidateId: "c", url: "https://p", title: "t", snippet: nil, bodyText: body, kind: .page)
    let calls = Calls()
    let person = Person(givenName: "A", familyName: "B")
    // One chunk holds the whole page; each half of it fits.
    let f = try await Picky(limit: 20_000, calls: calls).extract(ExtractionInput(person: person, pages: [page]))

    #expect(f.canHelpWith == ["ok"])
    #expect(await calls.count > 1)
}

@Test func cliRunnerSurvivesAChildThatNeverReadsStdin() async throws {
    // /usr/bin/true exits immediately, so the prompt is written into a pipe nobody is
    // reading: without SIGPIPE ignored this kills the whole process.
    let r = try await CLIRunner.run(executable: "/usr/bin/true", arguments: [], stdin: String(repeating: "x", count: 200_000))
    #expect(r.status == 0); #expect(r.stdout.isEmpty)
}

@Test func cliRunnerTimesOutAndKillsTheChild() async throws {
    let start = Date()
    await #expect(throws: ProviderError.self) {
        try await CLIRunner.run(executable: "/bin/sleep", arguments: ["37"], stdin: nil, timeout: 0.2)
    }
    // Well under the 37 s sleep: proves the child was killed, not waited out, without
    // failing when the whole suite shares a busy machine.
    #expect(Date().timeIntervalSince(start) < 15)

    try await Task.sleep(for: .milliseconds(500))
    let survivors = try await CLIRunner.run(executable: "/usr/bin/pgrep", arguments: ["-f", "sleep 37"], stdin: nil)
    #expect(survivors.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
}

@Test func cliNonZeroExitCarriesStderr() async {
    let p = ClaudeCLIProvider(spec: ProviderCatalog.spec("claude-cli")!, executable: "/fake/claude") { _, _, _ in
        CLIRunResult(stdout: "", stderr: "not logged in", status: 1)
    }
    await #expect(throws: ProviderError.badResponse("not logged in")) {
        try await p.extractChunk(system: "s", user: "u")
    }
}

// MARK: - Task 9: generic schema-constrained completions

/// A schema unrelated to profile facts, so a test that passes it proves `complete` is generic
/// rather than quietly reusing `ProfileFactsSchema`.
private let judgeSchema = #"{"additionalProperties":false,"properties":{"verdict":{"type":"string"}},"required":["verdict"],"type":"object"}"#

@Test func jsonExtractorFindsFirstBalancedObject() {
    func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }

    #expect(text(JSONExtractor.firstObject(in: "Sure! {\"a\":{\"b\":[1,2]}} — hope that helps")) == #"{"a":{"b":[1,2]}}"#)
    // Braces inside a string are not nesting.
    #expect(text(JSONExtractor.firstObject(in: #"prose {"a":"}{"} tail"#)) == #"{"a":"}{"}"#)
    // An escaped quote does not end the string, so the brace after it is still literal.
    #expect(text(JSONExtractor.firstObject(in: ##"{"a":"say \"}\" now"} tail"##)) == ##"{"a":"say \"}\" now"}"##)
    // The *first* object wins, even when a second follows.
    #expect(text(JSONExtractor.firstObject(in: #"{"a":1} {"b":2}"#)) == #"{"a":1}"#)
    // A stray closing brace before the object is ignored.
    #expect(text(JSONExtractor.firstObject(in: #"} leftover {"a":1}"#)) == #"{"a":1}"#)
    #expect(JSONExtractor.firstObject(in: "no object here") == nil)
    #expect(JSONExtractor.firstObject(in: #"{"a": 1"#) == nil)   // never closed
}

@Test func openAICompleteSendsSchemaNameAndReturnsContentBytes() async throws {
    let http = FakeHTTP()
    http.routes = [("chat/completions", 200, Data(#"{"choices":[{"message":{"content":"{\"verdict\":\"yes\"}"}}]}"#.utf8))]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)

    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    #expect(String(decoding: data, as: UTF8.self) == #"{"verdict":"yes"}"#)

    let sent = String(decoding: http.sentBodies[0], as: UTF8.self)
    #expect(sent.contains(#""name":"judge_verdict""#))
    #expect(sent.contains(#""strict":true"#))
    #expect(sent.contains(#""verdict""#))   // the schema itself, not the profile-facts one
    #expect(!sent.contains("occupation"))
}

@Test func openAICompleteRetriesAnySchemaInJSONObjectMode() async throws {
    let http = FakeHTTP()
    http.scripted = [
        (400, Data(#"{"error":{"message":"response_format.type json_schema is not supported"}}"#.utf8)),
        (200, Data(#"{"choices":[{"message":{"content":"{\"verdict\":\"no\"}"}}]}"#.utf8)),
    ]
    let p = OpenAICompatibleProvider(spec: ProviderCatalog.spec("groq")!, baseURL: "https://x/v1", apiKey: "k", model: "m", client: http)

    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    #expect(String(decoding: data, as: UTF8.self) == #"{"verdict":"no"}"#)
    #expect(http.requested.count == 2)

    let retry = String(decoding: http.sentBodies[1], as: UTF8.self)
    #expect(retry.contains("json_object"))
    #expect(!retry.contains("json_schema"))
    // The degraded request still carries *this* schema, not the extraction one.
    #expect(retry.contains("verdict"))
    #expect(!retry.contains("occupation"))
}

@Test func anthropicCompleteSendsThisSchemaAndReturnsTheAnswer() async throws {
    let http = FakeHTTP()
    http.routes = [("v1/messages", 200, Data(#"{"stop_reason":"end_turn","content":[{"type":"text","text":"{\"verdict\":\"yes\"}"}]}"#.utf8))]
    let p = AnthropicProvider(spec: ProviderCatalog.spec("anthropic")!, apiKey: "sk-test", model: "claude-haiku-5-5", client: http)

    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["verdict"] as? String == "yes")

    let sent = String(decoding: http.sentBodies[0], as: UTF8.self)
    #expect(sent.contains(#""output_config""#))
    #expect(sent.contains(#""verdict""#))
    #expect(!sent.contains("occupation"))
}

@Test func claudeCLICompleteFindsTheJSONObjectAmongProse() async throws {
    nonisolated(unsafe) var prompt: String?
    let p = ClaudeCLIProvider(spec: ProviderCatalog.spec("claude-cli")!, executable: "/fake/claude") { _, args, stdin in
        prompt = stdin
        #expect(args.contains(judgeSchema))   // the CLI's own schema flag carries this schema
        return CLIRunResult(stdout: "Sure, here it is:\n{\"verdict\":\"yes\"}\nLet me know!", stderr: "", status: 0)
    }
    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    #expect(String(decoding: data, as: UTF8.self) == #"{"verdict":"yes"}"#)
    #expect(prompt?.contains("Reply with one JSON object matching this schema and nothing else:") == true)
    #expect(prompt?.contains(judgeSchema) == true)
}

@Test func codexCLICompleteFindsTheJSONObjectAmongProse() async throws {
    nonisolated(unsafe) var prompt: String?
    let p = CodexCLIProvider(spec: ProviderCatalog.spec("codex-cli")!, executable: "/fake/codex") { _, args, _ in
        prompt = args.last
        return CLIRunResult(stdout: "thinking…\n{\"verdict\":\"yes\"}\ndone", stderr: "", status: 0)
    }
    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    #expect(String(decoding: data, as: UTF8.self) == #"{"verdict":"yes"}"#)
    #expect(prompt?.contains("Reply with one JSON object matching this schema and nothing else:") == true)
    #expect(prompt?.contains(judgeSchema) == true)
}

@Test func geminiCLICompleteFindsTheJSONObjectInsideItsEnvelope() async throws {
    nonisolated(unsafe) var prompt: String?
    let p = GeminiCLIProvider(spec: ProviderCatalog.spec("gemini-cli")!, executable: "/fake/gemini") { _, args, _ in
        prompt = args.first(where: { $0.contains("Reply with one JSON object") })
        return CLIRunResult(stdout: #"{"response":"here you go {\"verdict\":\"yes\"} bye"}"#, stderr: "", status: 0)
    }
    let data = try await p.complete(system: "s", user: "u", schemaJSON: judgeSchema, schemaName: "judge_verdict")
    #expect(String(decoding: data, as: UTF8.self) == #"{"verdict":"yes"}"#)
    #expect(prompt?.contains(judgeSchema) == true)
}

@Test func defaultExtractChunkGoesThroughComplete() async throws {
    /// Records what the shared `extractChunk` asks `complete` for.
    struct Recorder: AIProvider {
        let spec = ProviderCatalog.spec("custom")!
        let seen: Seen
        func complete(system: String, user: String, schemaJSON: String, schemaName: String) async throws -> Data {
            await seen.record(schemaJSON: schemaJSON, schemaName: schemaName)
            return Data(#"{"occupation":"Baker","canHelpWith":["bread"]}"#.utf8)
        }
    }
    actor Seen {
        private(set) var schemaJSON = ""
        private(set) var schemaName = ""
        func record(schemaJSON: String, schemaName: String) {
            self.schemaJSON = schemaJSON
            self.schemaName = schemaName
        }
    }

    let seen = Seen()
    let facts = try await Recorder(seen: seen).extractChunk(system: "s", user: "u")
    #expect(facts.occupation == "Baker")
    #expect(await seen.schemaName == "profile_facts")
    #expect(await seen.schemaJSON == ProfileFactsSchema.json)
}
