import Testing
import Foundation
@testable import TiesCore

@Test func factoryPicksTheModelForTheRole() {
    let spec = ProviderCatalog.spec("openai")!
    #expect(ProviderFactory.model(for: .fast, spec: spec, config: nil) == "gpt-6-luna")
    #expect(ProviderFactory.model(for: .deep, spec: spec, config: nil) == "gpt-6.2-sol")
    let legacy = ProviderConfig(id: "openai", model: "gpt-4o")
    #expect(ProviderFactory.model(for: .fast, spec: spec, config: legacy) == "gpt-4o")
    #expect(ProviderFactory.model(for: .deep, spec: spec, config: legacy) == "gpt-4o")
    var routed = legacy; routed.fastModel = "gpt-4.1-nano"; routed.deepModel = "gpt-4.1"
    #expect(ProviderFactory.model(for: .fast, spec: spec, config: routed) == "gpt-4.1-nano")
    #expect(ProviderFactory.model(for: .deep, spec: spec, config: routed) == "gpt-4.1")
}

/// `model(for:)` picking the right string is only half of it — `make` has to hand that string
/// to the provider it builds, in every branch that takes one.
@Test func makeBuildsEachRoleOnItsOwnModel() throws {
    let http = FakeHTTP()
    let cli = ProviderCatalog.spec("claude-cli")!
    let fastCLI = try ProviderFactory.make(spec: cli, config: nil, apiKey: nil, detected: .available("/usr/local/bin/claude"), client: http, role: .fast)
    let deepCLI = try ProviderFactory.make(spec: cli, config: nil, apiKey: nil, detected: .available("/usr/local/bin/claude"), client: http, role: .deep)
    #expect(fastCLI is ClaudeCLIProvider); #expect(fastCLI.model == "haiku")
    #expect(deepCLI.model == "sonnet")

    // OpenRouter names no fast model, so `.fast` falls back to the one model it has rather than
    // to nothing: a provider left out of the catalogue's fast column still routes, it just
    // routes to the same place twice.
    let openrouter = ProviderCatalog.spec("openrouter")!
    #expect(openrouter.defaultFastModel == nil)
    let fastOpenRouter = try ProviderFactory.make(spec: openrouter, config: nil, apiKey: "k", detected: .unavailable, client: http, role: .fast)
    #expect(fastOpenRouter.model == openrouter.defaultModel)

    // And the catalogue's Anthropic pair reaches the provider it builds.
    let anthropic = ProviderCatalog.spec("anthropic")!
    #expect(try ProviderFactory.make(spec: anthropic, config: nil, apiKey: "k", detected: .unavailable, client: http, role: .fast).model == "claude-haiku-5-5")
    #expect(try ProviderFactory.make(spec: anthropic, config: nil, apiKey: "k", detected: .unavailable, client: http, role: .deep).model == "claude-sonnet-5-5")
}

@Test func oldProviderConfigJSONStillDecodes() throws {
    let data = Data(#"{"id":"openai","model":"gpt-4o","extraHeaders":{}}"#.utf8)
    let config = try JSONDecoder().decode(ProviderConfig.self, from: data)
    #expect(config.fastModel == nil); #expect(config.routing == nil)
}

private func seeded(hard: Bool) throws -> (Store, Person) {
    let store = try Store.inMemory()
    let p = Person(givenName: hard ? "Mohammed" : "Lina", familyName: hard ? "Ali" : "Farouk")
    try store.upsertPeople([p], channels: [])
    let c = Candidate(personId: p.id, score: 8, status: .auto, primaryURL: "https://x")
    try store.replaceCandidates(personId: p.id, candidates: [c], evidence: [], pages: [SourcePage(candidateId: c.id, url: "https://x", title: "t", snippet: nil, bodyText: String(repeating: "Lina leads growth at Acme. ", count: 40), kind: .page)])
    return (store, p)
}

@Test func easyPeopleGoToTheFastModelAndHardOnesToDeep() async throws {
    let reply = #"{"occupation":"Growth lead"}"#
    for hard in [false, true] {
        let (store, p) = try seeded(hard: hard)
        let fast = ScriptedProvider(replies: [reply]), deep = ScriptedProvider(model: "scripted-deep", replies: [reply])
        let ex = Extractor(store: store, fast: fast, deep: deep, embedder: HashEmbedder())
        for await _ in await ex.run(personIds: [p.id]) {}
        #expect(fast.calls.count == (hard ? 0 : 1)); #expect(deep.calls.count == (hard ? 1 : 0))
    }
}

@Test func aBadSchemaFromTheFastModelEscalatesOnce() async throws {
    let (store, p) = try seeded(hard: false)
    let fast = ScriptedProvider(replies: ["not json at all"]), deep = ScriptedProvider(model: "scripted-deep", replies: [#"{"occupation":"Growth lead"}"#])
    let ex = Extractor(store: store, fast: fast, deep: deep, embedder: HashEmbedder())
    for await _ in await ex.run(personIds: [p.id]) {}
    #expect(fast.calls.count == 1); #expect(deep.calls.count == 1)
    #expect(try store.profile(personId: p.id)?.facts.occupation == "Growth lead")
    #expect(try store.profile(personId: p.id)?.model == deep.model)
}

@Test func contextTooLargeEscalatesToDeep() async throws {
    let (store, p) = try seeded(hard: false)
    let fast = ScriptedProvider(failure: ProviderError.contextTooLarge), deep = ScriptedProvider(model: "scripted-deep", replies: [#"{"occupation":"Growth lead"}"#])
    let ex = Extractor(store: store, fast: fast, deep: deep, embedder: HashEmbedder())
    for await _ in await ex.run(personIds: [p.id]) {}
    #expect(deep.calls.count == 1)
    #expect(try store.profile(personId: p.id)?.facts.occupation == "Growth lead")
}

@Test func aMostlyUnsupportedFactCheckReExtractsDeepAndKeepsTheBetterResult() async throws {
    let (store, p) = try seeded(hard: false)
    let fastFacts = #"{"occupation":"x","companies":[{"text":"A","sources":["https://x"]},{"text":"B","sources":["https://x"]},{"text":"C","sources":["https://x"]}]}"#
    let deepFacts = #"{"occupation":"y","companies":[{"text":"Acme","sources":["https://x"]}]}"#
    // fast: extraction, then its fact check (all three unsupported); deep: extraction, then its check (supported)
    let fast = ScriptedProvider(replies: [fastFacts, #"{"supported":[false,false,false]}"#, #"{"supported":[true]}"#])
    let deep = ScriptedProvider(model: "scripted-deep", replies: [deepFacts])
    let ex = Extractor(store: store, fast: fast, deep: deep, embedder: HashEmbedder(), factCheck: true)
    for await _ in await ex.run(personIds: [p.id]) {}
    let profile = try #require(try store.profile(personId: p.id))
    #expect(profile.facts.occupation == "y")
    #expect(profile.facts.companies.first?.supported == true)
    #expect(deep.calls.count == 1)
}

@Test func forcedDeepRunIgnoresDifficulty() async throws {
    let (store, p) = try seeded(hard: false)
    let fast = ScriptedProvider(replies: [#"{"occupation":"a"}"#]), deep = ScriptedProvider(model: "scripted-deep", replies: [#"{"occupation":"b"}"#])
    let ex = Extractor(store: store, fast: fast, deep: deep, embedder: HashEmbedder())
    for await _ in await ex.run(personIds: [p.id], role: .deep) {}
    #expect(fast.calls.isEmpty); #expect(try store.profile(personId: p.id)?.facts.occupation == "b")
}

@Test func oneProviderForBothRolesNeverEscalates() async throws {
    let (store, p) = try seeded(hard: false)
    let only = ScriptedProvider(replies: ["not json at all", #"{"occupation":"late"}"#])
    let ex = Extractor(store: store, provider: only, embedder: HashEmbedder())
    for await _ in await ex.run(personIds: [p.id]) {}
    #expect(only.calls.count == 1)
    #expect(try store.profile(personId: p.id) == nil)
    #expect(try store.counts(kind: .extract)[.failed] == 1)
}


/// The catalogue keeps its own promises: a default it offers is never one it has retired, and
/// the menu beside a model field lists the defaults it would fill the field with.
@Test func theCatalogueNeverOffersARetiredDefault() {
    for spec in ProviderCatalog.all {
        let retired = ProviderCatalog.retiredDefaults[spec.id] ?? []
        for value in [spec.defaultModel, spec.defaultFastModel, spec.defaultBaseURL].compactMap({ $0 }) {
            #expect(!retired.contains(value), "\(spec.id) offers \(value), which it has retired")
        }
        guard !spec.models.isEmpty else { continue }
        if let deep = spec.defaultModel { #expect(spec.models.contains(deep), "\(spec.id)'s menu lacks \(deep)") }
        if let fast = spec.defaultFastModel { #expect(spec.models.contains(fast), "\(spec.id)'s menu lacks \(fast)") }
    }
    for id in ProviderCatalog.retiredDefaults.keys {
        #expect(ProviderCatalog.spec(id) != nil, "retired defaults for \(id), which the catalogue doesn't have")
    }
}

/// A config saved by an older build holds copies of its defaults — the base URL always, a model
/// sometimes — and a stored value outranks the catalogue. The copies of retired defaults go;
/// what somebody chose that was never a default stays.
@Test func aSavedCopyOfARetiredDefaultFallsBackToTheCatalogue() {
    let openai = ProviderCatalog.spec("openai")!
    let old = ProviderConfig(id: "openai", baseURL: "https://api.openai.com/v1", fastModel: "gpt-4.1-nano", deepModel: "my-fine-tune", routing: true)
    let swept = old.droppingRetiredDefaults(spec: openai)
    #expect(swept.fastModel == nil)
    #expect(swept.deepModel == "my-fine-tune")
    // A base URL that only repeats today's default is a copy too, and goes.
    #expect(swept.baseURL == nil)
    #expect(swept.routing == true)
    #expect(ProviderFactory.model(for: .fast, spec: openai, config: swept) == "gpt-6-luna")

    let together = ProviderCatalog.spec("together")!
    let oldHost = ProviderConfig(id: "together", baseURL: "https://api.together.xyz/v1")
    #expect(oldHost.droppingRetiredDefaults(spec: together).baseURL == nil)
    let ownHost = ProviderConfig(id: "together", baseURL: "https://proxy.example.com/v1")
    #expect(ownHost.droppingRetiredDefaults(spec: together).baseURL == "https://proxy.example.com/v1")

    // Running it again changes nothing.
    #expect(swept.droppingRetiredDefaults(spec: openai) == swept)
}
