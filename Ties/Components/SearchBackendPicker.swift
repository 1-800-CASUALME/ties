import SwiftUI
import TiesCore

/// One search engine as the UI knows it: the id stored in `UserDefaults`, the name shown for it,
/// and the Keychain account its API key lives under — `nil` for the one that needs no key.
struct SearchBackendChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let keyAccount: String?

    /// The three engines, in the order they are offered.
    static let all = [
        SearchBackendChoice(id: "duckduckgo", name: "DuckDuckGo", keyAccount: nil),
        SearchBackendChoice(id: "tavily", name: "Tavily", keyAccount: "tavily"),
        SearchBackendChoice(id: "exa", name: "Exa", keyAccount: "exa"),
    ]

    /// Falls back to DuckDuckGo, which is also what `AppModel` builds for an unknown id.
    static func named(_ id: String?) -> SearchBackendChoice {
        all.first { $0.id == id } ?? all[0]
    }

    /// Whether this engine could actually run right now: DuckDuckGo always can, the other two
    /// only with a key saved for them.
    var hasKey: Bool {
        guard let keyAccount else { return true }
        return !(Keychain.get(account: keyAccount) ?? "").isEmpty
    }

    /// What the last real query to this engine did, or `nil` if nobody has tried one.
    ///
    /// Deliberately separate from `hasKey`: that is the gate on whether this engine can be
    /// *chosen*, and this only says whether it is *working*. A refused verdict colours the dot
    /// red and stops there — a lone 403 can be a rate limit wearing the wrong status code, and
    /// locking someone out of their own engine over one of those would be worse than the dot.
    @MainActor
    func health(in store: SearchHealthStore) -> SearchHealth? {
        store.health(for: id)
    }

    /// The dot beside this engine's name: grey for the one with no key to be wrong about, green
    /// once a query came back, red for a key the engine wouldn't take, amber for everything
    /// still unknown — never tested, or unreachable when we tried.
    @MainActor
    func healthTint(in store: SearchHealthStore) -> Color {
        guard keyAccount != nil else { return .secondary }
        switch health(in: store) {
        case .working: return .green
        case .refused, .outOfCredit: return .red
        case .unreachable, nil: return .orange
        }
    }

    /// The dot in words, for the screen reader that can't see it.
    @MainActor
    func healthPhrase(in store: SearchHealthStore) -> String {
        guard keyAccount != nil else { return "no key needed" }
        return health(in: store)?.summary ?? "not tested"
    }
}

/// The engine picker and the key field the chosen engine needs, which Settings' Research tab and
/// the Scan screen's sheet both show.
///
/// Each row carries a dot for what that engine's last real query did, because "has a key" was
/// never the same question as "works", and the row under the key field is where a key can be
/// proved — one query, at the moment it can still be fixed, rather than halfway through a scan.
struct SearchBackendPicker: View {
    @Environment(AppModel.self) private var model

    @Binding var backend: String
    /// Called once the key for the current engine has been committed — Return, or the field
    /// losing focus — so whoever is showing this can rebuild the backend around it. Not per
    /// keystroke: rebuilding the backend throws away a web view, and doing that for every
    /// character of a pasted key is work nobody asked for.
    var onKeyCommitted: (String) -> Void = { _ in }

    /// Whether the chosen engine has a key right now. Kept in `@State` and fed by the field's
    /// per-keystroke callback because the Keychain is not something a view can observe: read
    /// straight in `body`, the Test button would sit there disabled until some unrelated change
    /// happened to redraw this.
    @State private var keyPresent = false

    private var choice: SearchBackendChoice { SearchBackendChoice.named(backend) }

    var body: some View {
        Picker("Search with", selection: $backend) {
            ForEach(SearchBackendChoice.all) { row in
                Label {
                    Text(row.name)
                } icon: {
                    // An SF Symbol rather than a `Circle`: a `Picker` in a `Form` is drawn by
                    // AppKit as a pop-up menu, which renders text and images and quietly drops
                    // arbitrary shapes. A dot nobody can see is worse than no dot at all.
                    Image(systemName: "circle.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(row.healthTint(in: model.searchHealth))
                }
                .accessibilityLabel("\(row.name), \(row.healthPhrase(in: model.searchHealth))")
                .tag(row.id)
            }
        }
        .onChange(of: backend, initial: true) { keyPresent = choice.hasKey }
        if let account = choice.keyAccount {
            KeyField(
                title: "\(choice.name) key",
                account: account,
                onChange: { key in
                    keyPresent = !key.isEmpty
                    // A verdict is about the key that earned it. Leaving "that key was refused"
                    // under a freshly pasted one would be a lie the user can't argue with.
                    model.searchHealth.forget(choice.id)
                },
                onCommit: onKeyCommitted
            )
            KeyTestRow(choice: choice, hasKey: keyPresent)
        }
    }
}

/// The Test button and the line it writes: one real query (`"Ada Lovelace"` — no contact, no
/// number, nothing of this Mac's) sent to the engine whose key is in the field above, and what
/// came back, in the words the user reads.
///
/// Shown wherever a key is asked for, because the moment the key can still be fixed is the
/// moment it is being typed — not three probes into a scan that is quietly finding nothing.
struct KeyTestRow: View {
    @Environment(AppModel.self) private var model

    let choice: SearchBackendChoice
    /// Whether there is a key to test. The caller owns this rather than the row reading the
    /// Keychain itself: the field above writes the key through as it is typed, and only the
    /// screen holding that field knows the moment it changed.
    let hasKey: Bool

    private var testing: Bool { model.searchHealth.isTesting(choice.id) }

    var body: some View {
        HStack(spacing: 8) {
            Button("Test") {
                // Dismissing the sheet does not stop this: nothing here holds the task, and one
                // query is not worth a view that owns a handle to it. It runs to the end and the
                // store decides what to do with the answer — a verdict from before the key was
                // edited is dropped by `SearchHealthLedger`, and a row whose engine nobody is
                // looking at any more is simply a row.
                // What `track` buys is the other end: "Delete Everything" cancels every tracked
                // task, so a query outliving the deletion cannot write a verdict after it.
                model.track { await model.searchHealth.test(choice.id) }
            }
            .disabled(!hasKey || testing)
            .help("Send one query — \"\(SearchHealthCheck.query)\" — to \(choice.name)")

            if testing {
                ProgressView()
                    .controlSize(.small)
            }

            Text(verdict)
                .font(.caption)
                .foregroundStyle(verdictTint)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)
        }
        .animation(.snappy, value: testing)
    }

    private var verdict: String {
        guard hasKey else { return "Paste a key to test it." }
        guard let health = choice.health(in: model.searchHealth) else { return "Not tested yet." }
        return health.summary
    }

    /// Green only for an engine that answered; red for a key it wouldn't take. Everything else
    /// is a secondary line, because "not tested" is not a problem — it is an absence of news.
    private var verdictTint: Color {
        guard hasKey, let health = choice.health(in: model.searchHealth) else { return .secondary }
        switch health {
        case .working: return .green
        case .refused, .outOfCredit: return .red
        case .unreachable: return .secondary
        }
    }
}

/// Asks for the key an engine needs, at the moment the user picks it — a scan that switched to
/// Tavily and quietly carried on with DuckDuckGo because there was no key would look like the
/// switch had simply done nothing.
struct SearchBackendKeySheet: View {
    @Environment(AppModel.self) private var model

    let choice: SearchBackendChoice
    /// `true` once a key is in the Keychain and the user wants to go ahead with this engine.
    let onFinish: (Bool) -> Void

    @State private var hasKey = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("\(choice.name) needs a key", systemImage: "key")
                .font(.headline)
            Text("Paste your \(choice.name) API key. It is kept in this Mac's Keychain and is only ever sent to \(choice.name).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let account = choice.keyAccount {
                KeyField(title: "\(choice.name) key", account: account, onChange: { key in
                    hasKey = !key.isEmpty
                    model.searchHealth.forget(choice.id)
                })
                // Testable from here too, and a red line doesn't disable "Use X": having the
                // key refused once is a reason to look again, not a reason to be stopped.
                KeyTestRow(choice: choice, hasKey: hasKey)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { onFinish(false) }
                    .keyboardShortcut(.cancelAction)
                Button("Use \(choice.name)") { onFinish(true) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasKey)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { hasKey = choice.hasKey }
    }
}

/// One Keychain-backed secret. Written through as it is typed, and removed when emptied, so
/// there is nothing to save and no way to leave a stale key behind.
///
/// Two callbacks, because the two things watching a key field want different moments: whether
/// there is a key yet (per keystroke) and whether the user has finished typing one (Return, or
/// focus leaving the field). Anything that rebuilds itself around the key wants the second.
struct KeyField: View {
    let title: String
    let account: String
    /// Every change to the key as it is typed or cleared. Cheap reactions only.
    var onChange: (String) -> Void = { _ in }
    /// The key as it stands once the user has finished with the field.
    var onCommit: (String) -> Void = { _ in }

    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        SecureField(title, text: $value)
            .focused($focused)
            .onSubmit { onCommit(value) }
            .onChange(of: focused) { wasFocused, isFocused in
                if wasFocused, !isFocused { onCommit(value) }
            }
            .onChange(of: account, initial: true) { value = Keychain.get(account: account) ?? "" }
            .onChange(of: value) { _, key in
                // The field filling itself in from the Keychain is not a change the user made,
                // and reporting it as one is what had Settings rebuilding the search backend
                // every time its tab appeared.
                guard key != (Keychain.get(account: account) ?? "") else { return }
                if key.isEmpty {
                    Keychain.delete(account: account)
                } else {
                    try? Keychain.set(key, account: account)
                }
                onChange(key)
            }
    }
}
