import SwiftUI
import TiesCore

/// The provider catalogue as a grid of logos, one row of tiles per tier, divided from the next.
///
/// Shared by setup's Choose-your-AI screen and Settings' Providers tab: they show the same
/// catalogue and the same green dots, and differ only in what selecting one leads to. Detection
/// is the caller's to run — the wizard keeps its own copy of the results.
struct ProviderGrid: View {
    let detections: [String: DetectResult]
    let selectedId: String?
    let onSelect: (String) -> Void

    /// The tiers in catalogue order; each becomes one row of the grid.
    private let tiers: [ProviderTier] = [.onDevice, .freeCloud, .cli, .local, .paidCloud, .custom]

    var body: some View {
        VStack(spacing: 12) {
            ForEach(tiers, id: \.self) { tier in
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 12) {
                    ForEach(ProviderCatalog.all.filter { $0.tier == tier }) { spec in
                        LogoTile(
                            spec,
                            detected: detections[spec.id],
                            selected: selectedId == spec.id
                        ) {
                            onSelect(spec.id)
                        }
                    }
                }
                if tier != tiers.last {
                    Divider()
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
                    TextField("Base URL", text: $baseURL)
                        .textFieldStyle(.roundedBorder)
                    TextField("Model", text: $modelName)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                }
            }

            if canRoute {
                routingRows
            }
        }
        .onChange(of: spec.id, initial: true) { loadFields() }
        .onChange(of: apiKey) { _, key in saveAPIKey(key) }
        .onChange(of: baseURL) { saveConfig() }
        .onChange(of: modelName) { saveConfig() }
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

            if routing {
                HStack(spacing: 12) {
                    TextField("Fast model", text: $fastModel)
                        .textFieldStyle(.roundedBorder)
                    TextField("Smart model", text: $deepModel)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Text("Both run under the same key. Easy people go to the fast model; anyone the research couldn't settle, and every judge call, goes to the smart one.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy, value: routing)
    }

    /// Whether this provider has two models to choose between at all.
    ///
    /// Three transports take no model: Apple Intelligence is the one model on this Mac, and the
    /// Codex and Gemini CLIs run whatever they were configured with outside Ties. A switch over
    /// them would be a control that does nothing, which is worse than no control. Everything
    /// else either names a smaller model in the catalogue or lets one be typed.
    private var canRoute: Bool {
        switch spec.transport {
        case .appleFoundation, .codexCLI, .geminiCLI:
            return false
        case .openAIChat, .anthropic, .claudeCLI:
            return spec.defaultFastModel != nil
                || [.local, .custom, .paidCloud, .freeCloud, .cli].contains(spec.tier)
        }
    }

    /// The single-model override is only offered where a model has to be typed in: a local
    /// server serves whatever is loaded, and a custom endpoint is whatever the user points it
    /// at. The cloud providers name theirs in the catalogue.
    private var showsModelField: Bool {
        spec.tier == .local || spec.tier == .custom
    }

    private func loadFields() {
        let config = model.providerConfig(for: spec.id)
        apiKey = Keychain.get(account: spec.id) ?? ""
        baseURL = config?.baseURL ?? spec.defaultBaseURL ?? ""
        modelName = config?.model ?? spec.defaultModel ?? ""
        routing = config?.routing ?? true
        fastModel = ProviderFactory.model(for: .fast, spec: spec, config: roleConfig(config)) ?? ""
        deepModel = ProviderFactory.model(for: .deep, spec: spec, config: roleConfig(config)) ?? ""
    }

    /// The saved config as the *roles* should read it.
    ///
    /// `ProviderConfig.model` outranks the catalogue for both roles, which is right for a model
    /// somebody typed — and wrong for the copy of its own default model that this view has been
    /// writing into every cloud provider's config since before roles existed. Left in, that copy
    /// would hide `defaultFastModel` and the two fields below would come up identical, so
    /// routing would silently do nothing for every config written before this build. It is
    /// ignored here, and `saveConfig` stops writing it.
    private func roleConfig(_ config: ProviderConfig?) -> ProviderConfig? {
        guard var config, !showsModelField else { return config }
        config.model = nil
        return config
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
    private func saveConfig() {
        let existing = model.providerConfig(for: spec.id)
        model.setProviderConfig(
            ProviderConfig(
                id: spec.id,
                baseURL: trimmed(baseURL),
                model: showsModelField ? trimmed(modelName) : nil,
                fastModel: canRoute ? trimmed(fastModel) : nil,
                deepModel: canRoute ? trimmed(deepModel) : nil,
                routing: routing,
                extraHeaders: existing?.extraHeaders ?? [:]
            )
        )
    }

    private func trimmed(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}
