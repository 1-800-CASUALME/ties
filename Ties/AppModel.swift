import AppKit
import Foundation
import Observation
import TiesCore

/// The app's single long-lived object graph: the open database, the shared HTTP client and
/// search backend, and the factories that build a provider, scanner, or extractor out of the
/// user's saved settings.
///
/// Everything here is `@MainActor` because the views own it; the pieces it hands out
/// (`Store`, `Scanner`, `Extractor`, probes) are `Sendable` and do their work off the main
/// actor themselves.
@MainActor
@Observable
final class AppModel {
    /// Keys this model reads and writes in `UserDefaults`. Provider base URL/model overrides
    /// use `providerConfigPrefix + <provider id>`.
    private enum Keys {
        static let hasCompletedSetup = "hasCompletedSetup"
        static let selectedProviderId = "selectedProviderId"
        static let searchBackend = "searchBackend"
        static let searchPoolSize = "searchPoolSize"
        static let scanMode = "scanMode"
        static let providerConfigPrefix = "providerConfig."
        static let shareSignals = "ai.shareSignals"
        static let secondOpinion = "search.secondOpinion"
        /// Set once `dropMachineWrittenModels` has run. See it for why it must not run twice.
        static let migratedProviderModels = "migratedProviderModels"
    }

    let store: Store
    let http: URLSessionHTTPClient
    /// The disk cache `http` reads and writes. Held here as well so "Delete Everything" can
    /// empty the one the app is actually using rather than a second handle on the same folder.
    let cache: DiskCache
    let contacts = ContactsService()
    /// What the research searches the web with. A `var` because the engine can be changed while
    /// the app is running — from Settings, or from the Scan screen mid-run — and `makeScanner()`
    /// reads whatever is here at the moment it builds a scanner.
    private(set) var searchBackend: any SearchBackend
    /// The chosen engine's id: "duckduckgo", "tavily" or "exa". Held as well as written to
    /// `UserDefaults` so the pickers showing it redraw when it changes.
    private(set) var searchBackendId: String
    /// How many hidden web views the web-search pool runs, 1-4. Held here as well as in
    /// `UserDefaults` so the stepper in Settings and the hint on the Scan screen agree.
    private(set) var searchPoolSize: Int
    /// How deeply a scan digs. Quick by default: someone researching hundreds of contacts is
    /// the case that hurts, and thorough is half a minute each. Held here as well as in
    /// `UserDefaults` so the two pickers showing it redraw when either changes it.
    private(set) var scanMode: ScanMode
    /// What the last real query to each engine did, and the Test button behind it. Advisory:
    /// it says whether an engine *works*, never whether it may be chosen.
    let searchHealth: SearchHealthStore

    /// Why the database on disk couldn't be opened, if it couldn't. `nil` in every normal case
    /// — including the one where an unopenable file was moved aside and a fresh one opened in
    /// its place. When it is set, `store` is a throwaway in-memory database that nothing reads
    /// and `RootView` shows the recovery screen instead of any of the app.
    let storeFailure: String?

    /// Starts as the on-device contextual model and is swapped for `HashEmbedder` by
    /// `warmEmbedder()` if that model can't be loaded.
    var embedder: any Embedder

    /// True once `warmEmbedder()` has had to fall back. It is worth a line on screen rather
    /// than a silent downgrade: `HashEmbedder` indexes and searches perfectly happily, but it
    /// matches words rather than meanings, so a search for "photographer" stops finding the
    /// person whose profile says "shoots weddings" — and somebody who doesn't know that reads
    /// it as Ties having got worse at its job.
    private(set) var embedderDegraded = false

    /// Query side of the index. Derived from `embedder` rather than stored, so a fallback can
    /// never leave searching and indexing on different vectors.
    var search: SearchService { SearchService(store: store, embedder: embedder) }

    /// What `ProviderDetector` last found for each provider id. Held in memory only: this
    /// describes the Mac right now (which CLIs are installed, which local server is up), not
    /// a preference worth persisting. The setup wizard fills it in before `makeProvider()`
    /// needs it.
    var detections: [String: DetectResult] = [:]

    /// Who the main window has selected, so menu commands — which have no view of their own —
    /// know whether "Refresh Selected" has anything to act on.
    var selectedPersonId: String?

    /// Menu commands act on the main window, which owns the sheets and the refresh. Each of
    /// these is bumped by the command and watched by the window; a counter rather than a flag
    /// so pressing the same command twice in a row lands twice.
    var newPersonRequest = 0
    var refreshRequest = 0
    /// ⌃⌘F: the window answers it by going into presentation mode, and by coming back out of it.
    var presentationRequest = 0

    /// Where the setup wizard should open when it is shown again. `nil` starts it from the
    /// beginning, which is what a first run (or a wiped database) wants; Settings' "Add more
    /// contacts…" sets it to `.access` so the wizard reopens at the Contacts step instead.
    /// Deliberately not persisted: it describes one trip through setup, not a preference.
    var resumeWizardStep: WizardStep?

    /// Long-running work a view has started — a refresh, a search — kept so something that
    /// pulls the ground out from under all of it can stop it first. Not observed: registering
    /// a task is bookkeeping, not a change any view draws.
    @ObservationIgnored private var work: [UUID: Task<Void, Never>] = [:]

    private var setupCompleted: Bool
    private var providerId: String?
    private var secondOpinionWanted: Bool
    private let defaults: UserDefaults

    /// Whether a thorough run asks DuckDuckGo as well as the chosen engine and merges the two
    /// answers (§3.2). On by default, because the second engine is the free one: thorough costs
    /// no more in money than it did, and a hard person — a common name, no employer — is exactly
    /// where the second engine's answer is the one worth having.
    ///
    /// Quick runs ignore it: one engine, the chosen one, is what quick means.
    var secondOpinion: Bool {
        get { secondOpinionWanted }
        set {
            secondOpinionWanted = newValue
            defaults.set(newValue, forKey: Keys.secondOpinion)
        }
    }

    /// Whether the setup wizard has been finished; `RootView` switches on it.
    var hasCompletedSetup: Bool {
        get { setupCompleted }
        set {
            setupCompleted = newValue
            defaults.set(newValue, forKey: Keys.hasCompletedSetup)
        }
    }

    /// The id of the chosen `ProviderCatalog` entry, or `nil` before the wizard picks one.
    var selectedProviderId: String? {
        get { providerId }
        set {
            providerId = newValue
            if let newValue {
                defaults.set(newValue, forKey: Keys.selectedProviderId)
            } else {
                defaults.removeObject(forKey: Keys.selectedProviderId)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        let opened = AppModel.openStore()
        let cache = DiskCache(directory: DiskCache.defaultDirectory)
        let http = URLSessionHTTPClient(cache: cache)
        let embedder = NLContextualEmbedder()
        AppModel.dropMachineWrittenModels(defaults: defaults)
        AppModel.dropRetiredDefaults(defaults: defaults)

        self.defaults = defaults
        // A database that had to be moved aside is empty now; run setup again rather than
        // dropping the user into a main window with nobody in it.
        if opened.movedAside { defaults.set(false, forKey: Keys.hasCompletedSetup) }
        self.store = opened.store
        self.storeFailure = opened.failure
        self.http = http
        self.cache = cache
        self.embedder = embedder
        self.searchBackend = AppModel.makeSearchBackend(defaults: defaults, client: http)
        self.searchBackendId = defaults.string(forKey: Keys.searchBackend) ?? AppModel.webBackendId
        self.searchPoolSize = AppModel.poolSize(defaults: defaults)
        self.scanMode = defaults.string(forKey: Keys.scanMode).flatMap(ScanMode.init(rawValue:)) ?? .quick
        self.searchHealth = SearchHealthStore(defaults: defaults, client: http)
        // On until the user says otherwise: the second engine is the free one, so a thorough
        // run costs no more money than it did and gains a second opinion (§3.2).
        self.secondOpinionWanted = defaults.object(forKey: Keys.secondOpinion) as? Bool ?? true
        self.setupCompleted = defaults.bool(forKey: Keys.hasCompletedSetup)
        self.providerId = defaults.string(forKey: Keys.selectedProviderId)
        // Off until the user says otherwise: a missing key means a cloud provider has never
        // been allowed near the signals collected from this Mac (§7.5).
        self.signalsShared = defaults.bool(forKey: Keys.shareSignals)
    }

    // MARK: - Opening the database

    /// Opens the database — `Store.open` creates the Application Support directory itself, so a
    /// first run has nothing to prepare — and, if it won't open, tries once to get out of the
    /// way of whatever is wrong with it: the file is renamed `ties.sqlite.broken-<timestamp>`
    /// (with its `-wal`/`-shm` siblings, which belong to it) and a fresh one opened in its
    /// place. Nothing is deleted; a file that can still be handed to `sqlite3` is worth more
    /// than a tidy folder.
    ///
    /// If that fails too, the app gets an in-memory database to stand in for the one it hasn't
    /// got, and a message for `RootView` to show. This used to be a `fatalError`: a corrupt
    /// file, a failed migration or a full disk meant a crash on every launch, with nothing said
    /// and no way to reach Settings.
    private static func openStore() -> (store: Store, failure: String?, movedAside: Bool) {
        let url = Store.defaultURL
        do {
            return (try Store.open(at: url), nil, false)
        } catch {
            let firstError = error
            do {
                try moveDatabaseAside(url)
                return (try Store.open(at: url), nil, true)
            } catch {
                let failure = """
                    Ties couldn't open \(url.path), and couldn't move it aside to start over.

                    \(firstError.localizedDescription)
                    """
                // Nothing was moved, so the on-disk database is intact: leave setup state alone.
                return (placeholderStore(), failure, false)
            }
        }
    }

    /// Renames the database and the two files SQLite keeps beside it out of the way, so the
    /// next `Store.open` makes a new one. A `-wal` left next to a fresh database would be read
    /// as part of it, so all three move together or the whole attempt is abandoned.
    private static func moveDatabaseAside(_ url: URL) throws {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = ".broken-" + formatter.string(from: .now)

        let manager = FileManager.default
        for sibling in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: url.path + sibling)
            guard manager.fileExists(atPath: source.path) else { continue }
            try manager.moveItem(at: source, to: URL(fileURLWithPath: source.path + suffix))
        }
    }

    /// Stands in for the database when there is none, so the rest of the object graph — every
    /// view of which holds a `Store` — can still be built and can still draw the recovery
    /// screen. Nothing is ever written to it or read back out.
    private static func placeholderStore() -> Store {
        do {
            return try Store.inMemory()
        } catch {
            // Migrating an empty in-memory database can only fail if the schema itself is
            // wrong, which is a bug in this build rather than anything on the user's Mac.
            preconditionFailure("Ties could not create an in-memory database: \(error)")
        }
    }

    /// Proves the on-device embedding model can actually produce a vector — it has to
    /// download assets the first time, and on some Macs never becomes available — and falls
    /// back to `HashEmbedder` if it can't. Called once from `RootView`'s `.task`, because
    /// `Embedder.embed` is async and `init` is not.
    func warmEmbedder() async {
        guard embedder is NLContextualEmbedder else { return }
        do {
            _ = try await embedder.embed("Ties")
        } catch {
            embedder = HashEmbedder()
            embedderDegraded = true
        }
    }

    /// Re-enters setup at the Contacts step, keeping everything already researched. It starts
    /// there rather than at the picker because "more contacts" usually means people added to
    /// the address book since the first run: `AccessView` re-reads the authorization status and
    /// syncs again on Continue, so those arrive in the store before the picker lists them.
    func addMoreContacts() {
        resumeWizardStep = .access
        hasCompletedSetup = false
    }

    // MARK: - Background work

    /// Runs `operation` as a tracked task: it is cancelled along with everything else by
    /// `cancelAllWork()`, and forgotten by itself once it finishes. The returned task is the
    /// caller's to cancel on its own account (a view leaving the screen, a newer query
    /// replacing an older one).
    @discardableResult
    func track(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let token = UUID()
        let task = Task { @MainActor in
            await operation()
            self.work[token] = nil
        }
        // The task can't have run yet — it is `@MainActor` and so are we — so this can never
        // re-add one that has already finished and removed itself.
        work[token] = task
        return task
    }

    /// Stops every tracked task. Called before the database is emptied: a scan or a search that
    /// outlives the rows it was reading would write results about people who no longer exist.
    func cancelAllWork() {
        let running = Array(work.values)
        work.removeAll()
        for task in running {
            task.cancel()
        }
        // Cancelling the task that started a collection doesn't reach the actor doing the
        // reading, which owns a task of its own; it has to be told.
        cancelSettingsCollection()
    }

    // MARK: - Erasing everything

    /// Removes everything Ties has put on this Mac: every row in the database (vacuumed, so the
    /// pages it frees don't keep the names and page bodies that were written on them), every
    /// Keychain item, the cached body of every page the research fetched, and the settings
    /// describing the setup that produced all of it. Exactly what the confirmation dialog in
    /// Settings promises, so that promise is true.
    ///
    /// Work still running is stopped first. A scan or a search started before this point is
    /// reading rows that are about to go, and would otherwise finish by writing candidates,
    /// profiles, or a note about people who no longer exist.
    ///
    /// The open database and the search backend themselves are left alone: both were built at
    /// launch, and the app is on its way back to setup, which builds what it needs again.
    func deleteEverything() throws {
        cancelAllWork()

        // Everything that can't fail goes first, so a database error can't leave the API keys
        // and the cached pages behind — they are the part of this the user has no other way to
        // reach, and the part the dialog is most explicit about.
        Keychain.deleteAll()
        cache.clear()
        clearSettings()
        forgetAgents()

        try store.deleteEverything()
    }

    /// Forgets the chosen provider, its saved overrides, the search engine, and the fact that
    /// setup was ever finished — which drops the app back into the wizard, the only screen with
    /// anything to show once the database is empty.
    private func clearSettings() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Keys.providerConfigPrefix) {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: Keys.selectedProviderId)
        defaults.removeObject(forKey: Keys.searchBackend)
        defaults.removeObject(forKey: Keys.searchPoolSize)
        defaults.removeObject(forKey: Keys.scanMode)
        defaults.removeObject(forKey: Keys.hasCompletedSetup)
        defaults.removeObject(forKey: Keys.shareSignals)
        defaults.removeObject(forKey: Keys.secondOpinion)
        // Which engines were tried, and how they answered, is part of what Ties put here.
        searchHealth.clear()
        // The source toggles are part of "everything" too: a fresh start should not remember
        // which of the user's chats and mail Ties was allowed to read.
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("sources.") {
            defaults.removeObject(forKey: key)
        }
        // The lookup slot goes with them: which service, the endpoint it was told about, and
        // how many calls a pass was allowed. Its keys are in the Keychain, which
        // `Keychain.deleteAll()` has already emptied.
        LookupSettings.clear(defaults)

        signalsShared = false
        secondOpinionWanted = true
        smartLists = []
        providerId = nil
        searchBackendId = AppModel.webBackendId
        searchPoolSize = AppModel.defaultPoolSize
        scanMode = .quick
        searchBackend = AppModel.makeSearchBackend(defaults: defaults, client: http)
        setupCompleted = false
        detections = [:]
        selectedPersonId = nil
        resumeWizardStep = nil
    }

    // MARK: - Factories

    /// Builds the selected provider from its catalogue spec, saved config, Keychain key, and
    /// last detection. A CLI provider with no detection yet throws `.notInstalled` rather
    /// than shelling out to a path we never found.
    ///
    /// `role` picks which of that provider's models runs the job — the small one for the easy,
    /// frequent calls, the larger one for the calls that need reasoning. It defaults to `.deep`
    /// so a caller with no opinion gets the model Ties always used.
    ///
    /// With "Use a smaller model where it's easy" switched off, every role resolves to `.deep`:
    /// somebody who asked for one model, the good one, means it for the query expander and the
    /// smart lists as well, not only for the people being written up.
    func makeProvider(role: ProviderRole = .deep) throws -> any AIProvider {
        guard let id = selectedProviderId, let spec = ProviderCatalog.spec(id) else {
            throw ProviderError.unavailable("No AI provider is selected")
        }
        let config = providerConfig(for: id)
        return try ProviderFactory.make(
            spec: spec,
            config: config,
            apiKey: Keychain.get(account: id),
            detected: detections[id] ?? .available(""),
            client: http,
            apple: { AppModel.appleProvider() },
            role: (config?.routing ?? true) ? role : .deep
        )
    }

    /// Whether easy people go to the fast model. Stored per provider, and `nil` — a config
    /// written before routing existed, or one that has never been touched — means on.
    var routesEasyPeopleToFastModel: Bool {
        selectedProviderId.flatMap { providerConfig(for: $0)?.routing } ?? true
    }

    /// The full probe set, each one configured with whatever optional key the user has saved
    /// and with how much work `mode` says a person is worth. `UsernameProbe` is left out
    /// entirely when the mode asks for no sites — a quick run — and skipped (rather than
    /// crashing the scan) if the bundled WhatsMyName dataset can't be read.
    ///
    /// `mode` defaults to the saved one; it is a parameter at all so a caller with a mode in
    /// hand — a screen that has just been switched — doesn't have to write it to
    /// `UserDefaults` first and read it back.
    ///
    /// Two things are handed the free engine as well as the chosen one. `searchFallback` is
    /// where the run continues if the chosen engine refuses the key three times — and it is
    /// deliberately `nil` when the web views are already what is searching, because falling
    /// back from DuckDuckGo to DuckDuckGo would announce a recovery that hasn't happened; the
    /// scanner then says the run skips the web instead. And on a thorough run with the second
    /// opinion on, the search probe asks both at once and merges the two answers (§3.2).
    func makeScanner(mode: ScanMode? = nil) -> ResearchScanner {
        let mode = mode ?? scanMode
        let fallback = usesWebSearchPool ? nil : AppModel.makeWebPool(defaults: defaults)

        var searchWith = searchBackend
        if mode == .thorough, secondOpinion, let fallback {
            searchWith = FanOutSearchBackend(primary: searchBackend, secondary: fallback)
        }

        var probes: [any Probe] = [
            GravatarProbe(apiKey: Keychain.get(account: "gravatar")),
            GitHubProbe(token: Keychain.get(account: "github")),
            SearchProbe(backend: searchWith, mode: mode),
        ]
        if mode.usernameSites > 0, let dataset = try? WMNDataset.bundled() {
            probes.append(UsernameProbe(
                dataset: dataset,
                maxSites: mode.usernameSites,
                maxUsernames: mode.usernameCandidates
            ))
        }
        probes.append(PageFetchProbe(maxPages: mode.pagesFetched))
        return ResearchScanner(
            store: store,
            probes: probes,
            client: http,
            mode: mode,
            concurrency: scanConcurrency,
            searchFallback: fallback
        )
    }

    /// How many people are researched at once.
    ///
    /// The web-search pool runs one query per hidden web view, so scanning people two-deep
    /// per view keeps every view busy without queueing a third query behind each of them.
    /// Tavily and Exa are HTTP calls that genuinely overlap, so they get a flat six.
    ///
    /// Readable from outside because it is half of what a run costs: `ResearchEstimate` divides
    /// the per-person seconds by it, and the line under Select's button would be quoting a
    /// number the scanner does not actually use if it guessed at this.
    var scanConcurrency: Int {
        usesWebSearchPool ? 2 * searchPoolSize : 6
    }

    /// The id of the engine that is actually searching, which is not always
    /// `searchBackendId`: an engine whose key has gone missing falls back to the web views
    /// underneath, and anything deciding what the research is really doing has to ask the
    /// backend rather than the saved choice.
    ///
    /// The pool reports itself as "pool"; what the engine menu and the pickers mean by
    /// "DuckDuckGo" is that whole family of hidden web views, so that is what they are told.
    var activeSearchBackendId: String {
        searchBackend.id == AppModel.poolBackendId ? AppModel.webBackendId : searchBackend.id
    }

    /// Whether the research is searching through the pool of hidden web views rather than an
    /// API engine.
    var usesWebSearchPool: Bool {
        searchBackend.id == AppModel.poolBackendId
    }

    /// The id `SearchPool` reports, and the one the UI calls that pool by.
    private static let poolBackendId = "pool"
    private static let webBackendId = "duckduckgo"

    /// The extractor, fact-checking by default (§7.6): a second pass costs one more call per
    /// person and is what puts the dotted underline under a claim the sources don't back.
    ///
    /// Two providers, one per role: an easy person goes to the fast model, a hard one to the
    /// smart one, and a fast answer that turns out wrong is retried on the smart one. With
    /// routing off both roles are the *same instance* of the deep provider, which is what tells
    /// the extractor there is nothing bigger to escalate to — a second instance of the same
    /// model would have it asking the same question twice.
    func makeExtractor(factCheck: Bool = true) throws -> Extractor {
        let deep = try makeProvider(role: .deep)
        guard routesEasyPeopleToFastModel else {
            return Extractor(store: store, provider: deep, embedder: embedder, factCheck: factCheck)
        }
        return Extractor(
            store: store,
            fast: try makeProvider(role: .fast),
            deep: deep,
            embedder: embedder,
            factCheck: factCheck
        )
    }

    // MARK: - AI features

    /// Whether a cloud provider may see the signals collected from this Mac — aliases, titles,
    /// companies, honorifics, and nothing else (§7.5). Off until the user turns it on, and read
    /// by `makeJudge()` and `makeDrafter()`, which is where the rule is actually applied: the
    /// on-device model is never gated by it.
    var shareSignals: Bool {
        get { signalsShared }
        set {
            signalsShared = newValue
            defaults.set(newValue, forKey: Keys.shareSignals)
        }
    }

    /// The smart lists as the sidebar and the Done screen show them. Held here rather than read
    /// per view because two screens draw them and a refresh started on one has to land on the
    /// other.
    private(set) var smartLists: [SmartList] = []
    /// Whether a regrouping is in flight, so the sidebar's refresh button can say so.
    private(set) var smartListsRefreshing = false

    private var signalsShared: Bool

    /// The judge runs only where the scorer already failed to settle an identity, so by
    /// construction every call it makes is a hard one: `.deep`, always.
    func makeJudge() throws -> CandidateJudge {
        CandidateJudge(store: store, provider: try makeProvider(role: .deep), shareSignals: shareSignals)
    }

    /// Naming a group of people who already have profiles is a labelling job, not a reasoning
    /// one.
    func makeSmartListBuilder() throws -> SmartListBuilder {
        SmartListBuilder(store: store, provider: try makeProvider(role: .fast))
    }

    /// A thesaurus with a schema, run on every question typed into the search field — the
    /// clearest case in the app for the small model.
    func makeExpander() throws -> QueryExpander {
        QueryExpander(provider: try makeProvider(role: .fast))
    }

    /// A message the user asked for and will send under their own name: worth the better model.
    func makeDrafter() throws -> MessageDrafter {
        MessageDrafter(provider: try makeProvider(role: .deep), shareSignals: shareSignals)
    }

    /// Re-reads the saved smart lists. Cheap enough for any screen that shows them to call on
    /// appear, which is how a window opened after a regrouping catches up with it.
    func loadSmartLists() {
        smartLists = (try? store.smartLists()) ?? []
    }

    /// Regroups the network in the background and keeps what comes back — unless nothing does:
    /// an empty answer replaces nothing, so a refresh the model fumbles (or one with no
    /// provider configured at all) leaves the lists already on screen alone.
    ///
    /// Silent by design. This is the one piece of AI that runs without the user asking for it,
    /// on the way out of extraction, and a failure there is not worth a dialog about.
    func refreshSmartLists() {
        guard !smartListsRefreshing else { return }
        guard let builder = try? makeSmartListBuilder() else { return }
        smartListsRefreshing = true
        track {
            defer { self.smartListsRefreshing = false }
            guard let lists = try? await builder.build(), !lists.isEmpty else { return }
            try? self.store.replaceSmartLists(lists)
            self.loadSmartLists()
        }
    }

    // MARK: - Provider detection and configuration

    /// Detects `spec` on this Mac, memoizing the result in `detections`.
    func detect(_ spec: ProviderSpec) async -> DetectResult {
        if let cached = detections[spec.id] { return cached }
        let detector = ProviderDetector(
            client: http,
            appleAvailable: { AppModel.appleIntelligenceAvailable }
        )
        let result = await detector.detect(spec)
        detections[spec.id] = result
        return result
    }

    /// The user's base URL/model/header overrides for one provider, stored as JSON under
    /// `providerConfig.<id>`.
    func providerConfig(for id: String) -> ProviderConfig? {
        guard let data = defaults.data(forKey: Keys.providerConfigPrefix + id) else { return nil }
        return try? JSONDecoder().decode(ProviderConfig.self, from: data)
    }

    func setProviderConfig(_ config: ProviderConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: Keys.providerConfigPrefix + config.id)
    }

    /// Clears `ProviderConfig.model` from every saved config that nobody typed it into.
    ///
    /// Until roles existed, the provider fields wrote the catalogue's own default model into
    /// each provider's config whenever it was selected — including for the providers whose
    /// Model field is never shown, which is all of them except a local server and a custom
    /// endpoint. That copy outranks `spec.defaultFastModel` for both roles, so every install
    /// that has been through setup would resolve `.fast` and `.deep` to the same model and
    /// routing would do nothing at all, silently, until the user happened to open Settings.
    ///
    /// Run at launch, before anything reads a config — and **once**, which is what the flag is
    /// for. This is an unconditional delete keyed on a question the *interface* answers today:
    /// which providers offer a Model field. It is right for every config that can exist now,
    /// because nothing else writes one and the field is shown nowhere else. But the day a Model
    /// field is offered for a cloud provider, a value somebody typed would be erased at the next
    /// launch with nothing to show for it. A migration that has already done its work has no
    /// business still running, so it stops.
    ///
    /// Within the one run it is still idempotent and narrow: a config for a provider that isn't
    /// in the catalogue, or one whose Model field the user can actually see, is left exactly as
    /// it is.
    private static func dropMachineWrittenModels(defaults: UserDefaults) {
        guard !defaults.bool(forKey: Keys.migratedProviderModels) else { return }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Keys.providerConfigPrefix) {
            let id = String(key.dropFirst(Keys.providerConfigPrefix.count))
            guard let spec = ProviderCatalog.spec(id), spec.tier != .local, spec.tier != .custom else { continue }
            guard let data = defaults.data(forKey: key),
                  var config = try? JSONDecoder().decode(ProviderConfig.self, from: data),
                  config.model != nil
            else { continue }
            config.model = nil
            guard let migrated = try? JSONEncoder().encode(config) else { continue }
            defaults.set(migrated, forKey: key)
        }
        // Written last, so the flag means "the sweep finished" rather than "the sweep started".
        // The preferences daemon outlives this process, so a flag set first would survive a crash
        // mid-loop and skip every config the loop had not reached yet — leaving routing quietly
        // dead for exactly the providers this exists to fix. The loop is idempotent, so the worst
        // a repeat costs is one more pass over a handful of keys.
        defaults.set(true, forKey: Keys.migratedProviderModels)
    }

    /// Clears every stored model or base URL that is only a copy of a default the catalogue has
    /// since retired — a shut-down model, an old host — so the provider falls back to what the
    /// catalogue says today.
    ///
    /// Unlike the sweep above this runs at every launch, and can: it removes only values on
    /// `ProviderCatalog.retiredDefaults`, which no build offers any more, so it never touches a
    /// value somebody chose that the catalogue never wrote. Running it again changes nothing.
    private static func dropRetiredDefaults(defaults: UserDefaults) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Keys.providerConfigPrefix) {
            let id = String(key.dropFirst(Keys.providerConfigPrefix.count))
            guard let spec = ProviderCatalog.spec(id),
                  let data = defaults.data(forKey: key),
                  let config = try? JSONDecoder().decode(ProviderConfig.self, from: data)
            else { continue }
            let swept = config.droppingRetiredDefaults(spec: spec)
            guard swept != config, let encoded = try? JSONEncoder().encode(swept) else { continue }
            defaults.set(encoded, forKey: key)
        }
    }

    // MARK: - Apple Intelligence

    /// `FoundationModels` only exists in the app target and only on macOS 26, so TiesCore
    /// takes the provider as a closure and this is what it calls.
    nonisolated static func appleProvider() -> (any AIProvider)? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), AppleFoundationProvider.isAvailable {
            return AppleFoundationProvider()
        }
        #endif
        return nil
    }

    nonisolated static var appleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return AppleFoundationProvider.isAvailable }
        #endif
        return false
    }

    // MARK: - Search backend

    /// Saves how deeply the next scan digs. Written through the same way the engine is, so a
    /// picker in Settings and one on the Scan screen agree the moment either is touched.
    func setScanMode(_ mode: ScanMode) {
        defaults.set(mode.rawValue, forKey: Keys.scanMode)
        scanMode = mode
    }

    /// Saves the chosen engine and rebuilds the backend around it, so the next scanner searches
    /// with it. An engine whose key is missing still falls back to DuckDuckGo underneath, which
    /// is why the pickers ask for the key before they get here.
    func setSearchBackend(_ id: String) {
        defaults.set(id, forKey: Keys.searchBackend)
        searchBackendId = id
        searchBackend = AppModel.makeSearchBackend(defaults: defaults, client: http)
    }

    /// Saves how many hidden web views the pool runs and rebuilds the backend around the new
    /// number, so the next scanner searches through that many. Clamped to 1-4: one is the old
    /// serial behaviour, and past four the engine notices before the Mac does.
    func setSearchPoolSize(_ size: Int) {
        let clamped = min(max(size, 1), AppModel.maxPoolSize)
        guard clamped != searchPoolSize else { return }
        defaults.set(clamped, forKey: Keys.searchPoolSize)
        searchPoolSize = clamped
        // The same path a changed engine takes: the backend is rebuilt from what is saved,
        // which is now a pool of `clamped` web views.
        setSearchBackend(searchBackendId)
    }

    static let maxPoolSize = 4
    static let defaultPoolSize = 2

    /// The saved pool size, clamped into range — a `0` from a never-written key means "not
    /// set", not "no web views".
    private static func poolSize(defaults: UserDefaults) -> Int {
        let saved = defaults.integer(forKey: Keys.searchPoolSize)
        guard saved > 0 else { return defaultPoolSize }
        return min(saved, maxPoolSize)
    }

    /// A pool of hidden web views unless the user picked an API-key backend and actually has a
    /// key for it.
    private static func makeSearchBackend(defaults: UserDefaults, client: any HTTPClient) -> any SearchBackend {
        let id = defaults.string(forKey: Keys.searchBackend) ?? webBackendId
        return makeBackend(for: id, defaults: defaults, client: client) ?? makeWebPool(defaults: defaults)
    }

    /// One engine, built from what is saved for it, or `nil` when it needs a key and there
    /// isn't one. Separate from `makeSearchBackend` because two other things need an engine
    /// that isn't the chosen one: the Test button, which builds whichever engine's key is being
    /// tested, and `makeScanner`, which builds the free one to fall back to.
    ///
    /// An unknown id is nobody's engine, so it gets nothing rather than quietly becoming
    /// DuckDuckGo — the caller that wants that fallback asks for it in as many words.
    static func makeBackend(for id: String, defaults: UserDefaults, client: any HTTPClient) -> (any SearchBackend)? {
        switch id {
        case "tavily":
            guard let key = Keychain.get(account: "tavily"), !key.isEmpty else { return nil }
            return TavilySearchBackend(apiKey: key, client: client)
        case "exa":
            guard let key = Keychain.get(account: "exa"), !key.isEmpty else { return nil }
            return ExaSearchBackend(apiKey: key, client: client)
        case webBackendId, poolBackendId:
            return makeWebPool(defaults: defaults)
        default:
            return nil
        }
    }

    /// The engine that needs no key: a fresh pool of hidden web views.
    ///
    /// The workers are built here rather than in `TiesCore` because a `WKWebView` is the app's
    /// to own; the pool itself knows nothing about WebKit, only that it has N things that can
    /// answer a query and a list of engines to move them onto when one hits a bot wall.
    static func makeWebPool(defaults: UserDefaults) -> SearchPool {
        let engines = SearchEngine.enabledEngines
        let first = engines.first ?? .duckduckgo
        let workers = (0..<poolSize(defaults: defaults)).map { _ in WebKitSearchBackend(engine: first) }
        return SearchPool(workers: workers, engines: engines)
    }

    // MARK: - Local sources

    /// Which of this Mac's own sources the user allows, and where each one stands right now.
    /// Held here because the wizard's Sources step and Settings › Sources show the same four
    /// rows, and `makeSignalCollector()` builds from exactly what they show.
    let sources = SourcesModel()

    /// The collection Settings › Sources started, while one is running.
    ///
    /// Held here rather than in that pane's `@State` because the Settings window can be closed
    /// — and rebuilt — while a run is in flight. A `SignalCollector` keeps its own internal
    /// task, which does not inherit cancellation from whoever started it, so a view-owned
    /// collector would go on reading Messages and Mail with nobody watching, and the next visit
    /// to the pane would find an empty `@State` and happily start a second run over the top of
    /// it.
    var settingsCollector: SignalCollector?

    /// Stops the Settings collection, if there is one. The pane calls this when it goes away,
    /// and `cancelAllWork()` calls it before the database is emptied.
    func cancelSettingsCollection() {
        guard let collector = settingsCollector else { return }
        settingsCollector = nil
        Task { await collector.cancel() }
    }

    /// The collector over every source worth running for this collection.
    ///
    /// Every source has to be switched on, Contacts included: its row draws the same switch as
    /// the others, and a privacy control that quietly does nothing is worse than one the user
    /// can turn back on. The file sources have to be `ready` as well — off, not installed, or
    /// still locked behind Full Disk Access is simply left out, which is how a run stays quiet
    /// about it instead of failing once per person.
    ///
    /// With everything off the collection still runs: each person's signal row is rebuilt from
    /// no sources at all, which empties it, rather than the pass failing.
    ///
    /// Statuses come from the last `sources.refresh()`; the screens that start a collection
    /// refresh immediately before asking for this.
    func makeSignalCollector() -> SignalCollector {
        var collectors: [any SourceCollector] = []
        for source in SourcesModel.allWithLookup {
            guard sources.isEnabled(source.id) else { continue }
            if source.id == LookupCollector.sourceId {
                // A budget per pass, not per person: the cap the user set is what one run of
                // "collect again" may spend in total, and the cache inside it is what stops a
                // number two contacts share being paid for twice.
                guard let provider = LookupSettings.makeProvider(client: http, defaults: defaults) else { continue }
                collectors.append(LookupCollector(
                    provider: provider,
                    budget: LookupBudget(limit: LookupSettings.budget(defaults))
                ))
                continue
            }
            if source.id == SourcesModel.contactsId {
                // Contacts has no status to satisfy: it reads what the address book already
                // wrote into the database, so there is nothing to grant and nothing to open.
                collectors.append(ContactsCollector(store: store))
                continue
            }
            guard sources.statuses[source.id] == .ready else { continue }
            guard let collector = SourcesModel.fileCollector(source.id, userNames: sources.userNames) else { continue }
            collectors.append(collector)
        }
        return SignalCollector(store: store, collectors: collectors)
    }

    // MARK: - Agents

    /// The switch, the scope, the token and the note permission that `ties-mcp` obeys (MCP
    /// design §5), kept in `agent.json` beside the database rather than in `UserDefaults`: the
    /// server is a separate process that never sees the app's defaults.
    ///
    /// Read once here and written through by Settings › Agents. The server re-reads the file
    /// before every call, so what this pane saves reaches an agent that is already running —
    /// there is nothing here that needs the app, or the agent, restarted.
    ///
    /// Loaded as a default value rather than in `init` because that is all it takes: with no
    /// file yet this is an off switch and a token held only in memory, and nothing is written
    /// until the pane saves. That is "generated on first need" — a launch that never opens the
    /// pane leaves no `agent.json` behind, and one that has a file keeps the token in it rather
    /// than minting a new one over the config the user has already pasted into their agent.
    var agentSettings = AppModel.loadAgentSettings()

    /// The trail the server appends a line to per call and Settings › Agents reads back. A
    /// value rather than a connection: a path and two file operations.
    let agentAudit = AgentAudit(url: AgentAudit.defaultURL(beside: Store.defaultURL))

    /// The server inside this app bundle, or `nil` when this build has none — `make mcp` is
    /// what puts it in `Contents/MacOS`, and until it does there is no command for an agent's
    /// config file to name.
    var mcpExecutableURL: URL? { Bundle.main.url(forAuxiliaryExecutable: "ties-mcp") }

    /// Writes the settings out, answering with why it couldn't rather than failing quietly: a
    /// privacy switch that says one thing while the file says another is the worst outcome
    /// this pane has. Called by every control as it is touched — a settings pane has no
    /// "done", and the next call an agent makes is what reads the file.
    @discardableResult
    func saveAgentSettings() -> String? {
        do {
            try agentSettings.save(to: AppModel.agentSettingsURL)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Replaces the token, which is what revoking one means: `AgentSettings.accepts(token:)`
    /// compares against exactly this string, so an agent still holding the old one is refused
    /// on its very next call.
    ///
    /// The old token comes back if the file could not be written. What the server accepts is
    /// whatever is in `agent.json`, so a new token this app is holding and that file is not is
    /// a token nothing accepts — the pane would show a revocation that did not happen and hand
    /// out a config no agent can use.
    @discardableResult
    func revokeAgentToken() -> String? {
        let previous = agentSettings.token
        agentSettings.token = AgentSettings.newToken()
        guard let failure = saveAgentSettings() else { return nil }
        agentSettings.token = previous
        return failure
    }

    /// Forgets the switch, the scope, the token and the trail — the agent half of "Delete
    /// Everything". The questions in that trail are the user's own questions about their
    /// friends, so they go with the rows they were asked about.
    private func forgetAgents() {
        try? FileManager.default.removeItem(at: AppModel.agentSettingsURL)
        try? agentAudit.clear()
        agentSettings = AgentSettings(token: AgentSettings.newToken())
    }

    private static var agentSettingsURL: URL { AgentSettings.defaultURL(beside: Store.defaultURL) }

    /// What `agent.json` says, or — with no file, or one that cannot be read — an off switch
    /// and a token nothing has been given yet.
    private static func loadAgentSettings() -> AgentSettings {
        AgentSettings.load(from: agentSettingsURL) ?? AgentSettings(token: AgentSettings.newToken())
    }

    /// The cheap local pass that runs in front of Select, over the file sources that can answer
    /// "who do you actually talk to" (triage design §3), or `nil` when none of them can.
    ///
    /// Only the sources the user has switched on *and* that this Mac will let us open: a locked
    /// store or an app that isn't installed has nothing to sweep, and a pass over no sources is
    /// a progress spinner in front of a screen for no reason. Nil rather than an empty service
    /// so the caller can skip the wait rather than stage it.
    ///
    /// Mail is not here. It conforms to `SourceCollector` like the other two but not to
    /// `TriageSource`: its index is a per-person read rather than one indexed sweep, and §3 is
    /// explicit that triage may not walk the address book person by person.
    func makeTriageService() -> TriageService? {
        var triageSources: [any TriageSource] = []
        for source in SourcesModel.all where source.id != SourcesModel.contactsId {
            guard sources.isEnabled(source.id), sources.statuses[source.id] == .ready else { continue }
            guard let collector = SourcesModel.fileCollector(source.id, userNames: sources.userNames) else { continue }
            guard let triageSource = collector as? any TriageSource else { continue }
            triageSources.append(triageSource)
        }
        guard !triageSources.isEmpty else { return nil }
        return TriageService(store: store, sources: triageSources)
    }
}
