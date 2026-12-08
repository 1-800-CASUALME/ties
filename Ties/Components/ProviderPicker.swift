import SwiftUI
import TiesCore

/// The provider catalogue as a grid of logos: the five worth trying first, and every other one
/// behind More, a row of tiles per tier and divided from the next.
///
/// Twenty-six logos at once is a catalogue rather than a choice, and the first screen of setup is
/// the worst place to hand somebody one. The five up front are one good answer each to "what
/// should I pick", one per way of running a model: nothing to set up (Apple Intelligence), a free
/// tier (Gemini), a paid key (Anthropic, OpenAI), and a server on this Mac that no word leaves
/// (Ollama). The other twenty-one are still all there, one disclosure away, and More opens by
/// itself when the chosen provider is inside it — a Settings pane must never draw a choice as
/// unmade because it is folded up.
///
/// Shared by setup's Choose-your-AI screen and Settings' Providers tab: they show the same
/// catalogue and the same green dots, and differ only in what selecting one leads to. Detection
/// is the caller's to run — the wizard keeps its own copy of the results.
struct ProviderGrid: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let detections: [String: DetectResult]
    let selectedId: String?
    let onSelect: (String) -> Void

    /// The five shown before More, in the order they are drawn.
    private static let featuredIds = ["apple", "gemini", "anthropic", "openai", "ollama"]

    /// The tiers in catalogue order; each becomes one row of the grid inside More.
    private let tiers: [ProviderTier] = [.onDevice, .freeCloud, .cli, .local, .paidCloud, .custom]

    @State private var showingMore = false

    var body: some View {
        VStack(spacing: 12) {
            grid(Self.featuredIds.compactMap(ProviderCatalog.spec))
            DisclosureGroup("More", isExpanded: $showingMore) {
                VStack(spacing: 12) {
                    ForEach(rest) { group in
                        grid(group.specs)
                        if group.id != rest.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(.top, 12)
            }
        }
        // A provider chosen in an earlier session is in whichever half it is in; the disclosure
        // follows the selection rather than the user having to go looking for their own choice.
        .onChange(of: selectedId, initial: true) {
            if let selectedId, !Self.featuredIds.contains(selectedId) { showingMore = true }
        }
        // Unfolding More pushes everything under it down the pane, so with Reduce Motion on it
        // opens without the movement rather than with a gentler version of it (§6).
        .animation(reduceMotion ? nil : .snappy, value: showingMore)
    }

    /// Everything that isn't featured, grouped by tier, with the tiers nobody is left in
    /// dropped — an empty row would otherwise draw as a divider with nothing above it.
    private var rest: [TierGroup] {
        tiers.compactMap { tier in
            let specs = ProviderCatalog.all.filter { $0.tier == tier && !Self.featuredIds.contains($0.id) }
            return specs.isEmpty ? nil : TierGroup(tier: tier, specs: specs)
        }
    }

    /// One row of More: the tier is the identity, because a tier appears once.
    private struct TierGroup: Identifiable {
        let tier: ProviderTier
        let specs: [ProviderSpec]
        var id: ProviderTier { tier }
    }

    private func grid(_ specs: [ProviderSpec]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 12) {
            ForEach(specs) { spec in
                LogoTile(
                    spec,
                    detected: detections[spec.id],
                    selected: selectedId == spec.id
                ) {
                    onSelect(spec.id)
                }
            }
        }
    }
}

/// Whatever the chosen provider needs before it can answer: an API key for a cloud one, a base
/// URL and model for a local server or a custom endpoint, the two models it routes between when
/// it has two, and nothing at all for Apple Intelligence.
///
/// Every field writes straight through as it is typed — the key to the Keychain under the
/// provider's id, the rest to the provider's saved config — so there is no Save button and
/// nothing to lose by closing the window. Switching provider reloads all of them from storage,
/// so one provider's key can never appear under another's name.
struct ProviderFields: View {
    @Environment(AppModel.self) private var model

    let spec: ProviderSpec

    @State private var apiKey = ""
    @State private var baseURL = ""
    @State private var modelName = ""
    /// The Model field as this view last knew it, so `followModelField` can tell a value the
    /// user typed from the one `loadFields` put there.
    ///
    /// `.onChange(of: modelName)` cannot: it reports the *previous state*, which on first
    /// appearance and on every provider switch is the empty initial value, so every load looks
    /// like the user having cleared the field and retyped it — and a role field would follow
    /// away from a stored override that happened to match what an empty Model resolves to. A
    /// `loading` flag cleared in `loadFields` would not do either: `onChange` runs at the next
    /// view update rather than at the assignment, and does not run at all when the loaded value
    /// happens to equal what was already there, which would leave the flag stuck on.
    @State private var loadedModelName = ""
    /// Whether easy people go to the smaller model. On unless the saved config says otherwise,
    /// which is also what a config written before routing existed means.
    @State private var routing = true
    @State private var fastModel = ""
    @State private var deepModel = ""

    var body: some View {
        VStack(spacing: 10) {
            if spec.needsAPIKey {
                HStack(spacing: 12) {
                    SecureField("API key", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    if let url = spec.apiKeyURL.flatMap(URL.init(string:)) {
                        Link(destination: url) {
                            Label("Get a key", systemImage: "arrow.up.right.square")
                        }
                        .font(.callout)
                    }
                }
            }

            if showsModelField {
                HStack(spacing: 12) {
                    if showsBaseURLField {
                        TextField("Base URL", text: $baseURL)
                            .textFieldStyle(.roundedBorder)
                    }
                    modelField("Model", text: $modelName)
                        .frame(maxWidth: showsBaseURLField ? 200 : 260)
                }
            }

            if canRoute {
                routingRows
            }
        }
        .onChange(of: spec.id, initial: true) { loadFields() }
        .onChange(of: apiKey) { _, key in saveAPIKey(key) }
        .onChange(of: baseURL) { saveConfig() }
        .onChange(of: modelName) { _, current in
            followModelField(to: current)
            saveConfig()
        }
        .onChange(of: routing) { saveConfig() }
        .onChange(of: fastModel) { saveConfig() }
        .onChange(of: deepModel) { saveConfig() }
    }

    // MARK: - Two models, one key

    /// The switch that sends the easy people to the smaller model, and the two models it
    /// chooses between. Both run under the key above: routing never introduces a second vendor
    /// behind the user's back, which is what the caption says in as many words.
    private var routingRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Use a smaller model where it's easy", isOn: $routing)
                .toggleStyle(.switch)

            // With routing off every call goes to the smart model, so that field stays: hiding
            // it too would leave the one model actually in use with no way to see or change it.
            HStack(spacing: 12) {
                if routing {
                    modelField("Fast model", text: $fastModel)
                }
                modelField(routing ? "Smart model" : "Model", text: $deepModel)
            }

            Text("Both run under the same key. Easy people go to the fast model; anyone the research couldn't settle, and every judge call, goes to the smart one.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy, value: routing)
    }

    /// A model field with the provider's current models one click away. Typing stays the way
    /// in: the menu is what the provider documents today, not a limit on what it serves.
    private func modelField(_ title: String, text: Binding<String>) -> some View {
        HStack(spacing: 4) {
            TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
            if !spec.models.isEmpty {
                Menu {
                    ForEach(spec.models, id: \.self) { id in
                        Button {
                            text.wrappedValue = id
                        } label: {
                            if id == text.wrappedValue {
                                Label(id, systemImage: "checkmark")
                            } else {
                                Text(id)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Choose one of \(spec.name)'s current models")
                .accessibilityLabel("Choose the \(title.lowercased())")
            }
        }
    }

    /// Whether this provider has two models to choose between at all.
    ///
    /// Three transports take no model: Apple Intelligence is the one model on this Mac, and the
    /// Codex and Gemini CLIs run whatever they were configured with outside Ties. Past those,
    /// the question is whether there is a second model to route *to*: one the catalogue names
    /// that is a *different* model from the deep one, or one the user types. Entries with
    /// neither — nine paid-cloud ones name no fast model at all, and Mistral names the same
    /// string twice — would prefill both fields with the same model, so the switch and the two
    /// fields would be three controls that change nothing, and they show no rows.
    private var canRoute: Bool {
        switch spec.transport {
        case .appleFoundation, .codexCLI, .geminiCLI:
            return false
        case .openAIChat, .anthropic, .claudeCLI:
            return hasDistinctFastModel || showsBaseURLField
        }
    }

    private var hasDistinctFastModel: Bool {
        guard let fast = spec.defaultFastModel else { return false }
        return fast != spec.defaultModel
    }

    /// Where the endpoint itself is the user's: a local server, or a custom one.
    private var showsBaseURLField: Bool {
        spec.tier == .local || spec.tier == .custom
    }

    /// The single Model field: where a model has to be typed in (a local server serves whatever
    /// is loaded, a custom endpoint is whatever the user points it at), and for a cloud provider
    /// with only one model, which would otherwise have no field at all — and no way off a free
    /// model the day the provider withdraws it. A model typed here runs both roles.
    private var showsModelField: Bool {
        switch spec.transport {
        case .appleFoundation, .codexCLI, .geminiCLI:
            return false
        case .openAIChat, .anthropic, .claudeCLI:
            return showsBaseURLField || !hasDistinctFastModel
        }
    }

    private func loadFields() {
        let config = model.providerConfig(for: spec.id)
        apiKey = Keychain.get(account: spec.id) ?? ""
        baseURL = config?.baseURL ?? spec.defaultBaseURL ?? ""
        modelName = config?.model ?? spec.defaultModel ?? ""
        loadedModelName = modelName
        routing = config?.routing ?? true
        // A stored role model is one somebody typed (see `saveConfig`); anything else follows
        // from the Model field and the catalogue.
        fastModel = config?.fastModel ?? roleDefault(.fast, model: modelName) ?? ""
        deepModel = config?.deepModel ?? roleDefault(.deep, model: modelName) ?? ""
    }

    /// What a role runs on when nobody has typed anything into its field: the Model field if
    /// this provider has one, else the catalogue's model for that role.
    ///
    /// This is the baseline the two fields are filled from and, in `saveConfig`, measured
    /// against — a field still showing the baseline is not an override and is not stored. That
    /// is what keeps `ProviderConfig.model` meaningful: it outranks the catalogue for both roles
    /// but loses to a stored role model, so a role model quietly saved from the catalogue's own
    /// default would make the Model field a no-op — a local-server user would type `qwen3`, see
    /// it accepted, and have every call still go to `llama3.2`.
    private func roleDefault(_ role: ProviderRole, model single: String) -> String? {
        ProviderFactory.model(
            for: role,
            spec: spec,
            config: ProviderConfig(id: spec.id, model: showsModelField ? trimmed(single) : nil)
        )
    }

    /// Keeps a role field in step with the Model field it was showing. A field the user has
    /// typed something else into is theirs and stays put; one that was simply echoing the
    /// single model follows it, so editing Model moves both roles with it.
    ///
    /// Only a real edit moves anything. `loadFields` assigns the Model field too, and following
    /// *that* would drop a stored override the moment Settings was opened: on Ollama with Model
    /// `qwen3` and Fast `llama3.2`, the load transition reads as a change away from the empty
    /// initial value, whose fast role resolves to the catalogue's `llama3.2` — so the field
    /// would look like a baseline, follow to `qwen3`, and be erased from the config by the
    /// `saveConfig` that follows.
    private func followModelField(to current: String) {
        let previous = loadedModelName
        loadedModelName = current
        guard previous != current else { return }
        if fastModel == (roleDefault(.fast, model: previous) ?? "") {
            fastModel = roleDefault(.fast, model: current) ?? ""
        }
        if deepModel == (roleDefault(.deep, model: previous) ?? "") {
            deepModel = roleDefault(.deep, model: current) ?? ""
        }
    }

    private func saveAPIKey(_ key: String) {
        if key.isEmpty {
            Keychain.delete(account: spec.id)
        } else {
            try? Keychain.set(key, account: spec.id)
        }
    }

    /// Writes every field of this provider's config at once, because it is one stored JSON blob
    /// and a partial write is a lost field. `extraHeaders` has no field of its own and is
    /// carried through rather than dropped.
    ///
    /// Only what somebody actually chose is stored. The single model is written where its field
    /// is shown and nowhere else — the copy of the catalogue's own default that this view used
    /// to write into every cloud provider's config outranked `defaultFastModel` and would leave
    /// routing doing nothing. A role model is written only where it differs from what it would
    /// resolve to anyway, so it can never shadow the Model field the user typed into.
    private func saveConfig() {
        let existing = model.providerConfig(for: spec.id)
        model.setProviderConfig(
            ProviderConfig(
                id: spec.id,
                // Neither is stored when it only repeats the catalogue: a stored copy of a default
                // outranks the catalogue, so the next build's default would never arrive.
                baseURL: trimmed(baseURL).flatMap { $0 == spec.defaultBaseURL ? nil : $0 },
                model: showsModelField ? trimmed(modelName).flatMap { $0 == spec.defaultModel ? nil : $0 } : nil,
                fastModel: override(fastModel, role: .fast),
                deepModel: override(deepModel, role: .deep),
                routing: routing,
                extraHeaders: existing?.extraHeaders ?? [:]
            )
        )
    }

    /// A role field's value, or `nil` when it is only echoing what the role would resolve to
    /// without it.
    private func override(_ value: String, role: ProviderRole) -> String? {
        guard canRoute, let typed = trimmed(value), typed != roleDefault(role, model: modelName) else { return nil }
        return typed
    }

    private func trimmed(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
