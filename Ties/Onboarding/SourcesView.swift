import SwiftUI
import TiesCore

/// Third screen of setup: which of this Mac's own sources Ties may read.
///
/// Nothing here blocks the wizard. Continue is always available, a source that is off simply
/// contributes nothing, and a source locked behind Full Disk Access says so and offers the one
/// place that can unlock it (spec §3, §6).
///
/// Statuses are re-checked while the step is on screen, because Full Disk Access is granted in
/// System Settings — another app, another window — and the rows have to notice by themselves when
/// the user comes back.
///
/// Continue runs the triage pass before moving on (triage design §3): a few seconds of reading
/// this Mac's own chat stores for two numbers per person, so that the next screen can sort the
/// address book by who the user actually talks to instead of by the alphabet.
struct SourcesView: View {
    @Environment(AppModel.self) private var model
    @Environment(WizardState.self) private var state

    /// How often the rows re-check themselves while this step is up.
    private static let recheckInterval = Duration.seconds(3)

    /// The triage pass in flight, kept so leaving the step stops it.
    @State private var triageTask: Task<Void, Never>?

    private var sources: SourcesModel { model.sources }

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)

            Image(systemName: "tray.full")
                .font(.system(size: 52))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)

            Text("Your Mac already knows who these people are.")
                .font(.title3)
                .multilineTextAlignment(.center)

            rows

            if sources.needsAccess {
                accessPrompt
            }

            Spacer(minLength: 0)

            if triageTask == nil {
                PrimaryButton("Continue", action: triageThenContinue)
            } else {
                triageCaption
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
        .animation(.snappy, value: sources.needsAccess)
        .animation(.snappy, value: triageTask == nil)
        .task { await recheckWhileVisible() }
        .onDisappear(perform: cancelTriage)
    }

    /// What the wait looks like: one line, no bar. Triage is one indexed sweep per store and has
    /// no per-person progress to report — a determinate bar would have to invent one.
    private var triageCaption: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Looking at who you talk to…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .transition(.opacity)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(SourcesModel.all) { source in
                SourceRow(
                    source: source,
                    icon: sources.icon(for: source),
                    status: sources.statuses[source.id] ?? .ready,
                    enabled: binding(for: source)
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .frame(maxWidth: 420)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    /// The one button, and the one line saying what to do with it. Both only when something the
    /// user has asked for is actually locked.
    private var accessPrompt: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { sources.openPrivacySettings() } label: {
                    Label("Open Privacy Settings", systemImage: "lock.open")
                }
                .controlSize(.large)
                .help("Open Full Disk Access in System Settings")

                Button { sources.revealApp() } label: {
                    Label("Show This Copy", systemImage: "folder")
                }
                .controlSize(.large)
                .help("Reveal the running copy of Ties, so you add the right one")
            }

            Text("Drag this copy into Full Disk Access, switch it on, then quit and reopen Ties.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // The usual reason a grant "does not work": the copy in the list is a different build
            // from the one running. Naming the path is faster than any explanation.
            Text(sources.appLocation)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .transition(.opacity)
    }

    /// Reads and writes one row's switch through the model, which persists it as it is flipped.
    private func binding(for source: SourcesModel.Source) -> Binding<Bool> {
        Binding(
            get: { model.sources.isEnabled(source.id) },
            set: { model.sources.setEnabled(source.id, $0) }
        )
    }

    /// Checks on arrival and every few seconds after, until the step is left — `.task` cancels
    /// this the moment the screen goes, so nothing keeps opening files behind the wizard.
    private func recheckWhileVisible() async {
        while !Task.isCancelled {
            await sources.refresh()
            do {
                try await Task.sleep(for: SourcesView.recheckInterval)
            } catch {
                return
            }
        }
    }

    // MARK: - Triage

    /// Sweeps the chat stores for recency and counts, then moves on.
    ///
    /// Nothing about it can stop the wizard. With every file source off or locked there is no
    /// service to build and Continue behaves exactly as it always did; a sweep that throws —
    /// Full Disk Access withdrawn between the status check and the read — still advances, because
    /// the next screen degrades to Thin and Silent by itself rather than needing to be told.
    ///
    /// `triaged` records what the pass actually wrote, not that it was attempted. A sweep that
    /// threw, or that matched nobody, has told Select nothing, and Select's "these tiers come
    /// from the contact cards alone" line exists for exactly that case: setting the flag on the
    /// attempt would suppress the caption precisely when it is true.
    private func triageThenContinue() {
        guard triageTask == nil else { return }
        guard let service = model.makeTriageService() else {
            state.triaged = false
            state.next()
            return
        }
        state.triaged = false
        let store = model.store
        triageTask = model.track {
            // The ids off the main actor with the rest of the reading: `allPeople()` carries a
            // thumbnail per row, and at a few thousand contacts that is felt where the window is
            // drawn.
            let ids = await Task.detached { (try? store.allPeople().map(\.id)) ?? [] }.value
            let written = (try? await service.run(personIds: ids)) ?? 0
            guard !Task.isCancelled else { return }
            triageTask = nil
            state.triaged = written > 0
            state.next()
        }
    }

    /// Leaving the step — by the dots, by Cancel, or by the Continue that started it — stops the
    /// sweep. It holds a temporary copy of each store open, and nobody is waiting on it any more.
    private func cancelTriage() {
        triageTask?.cancel()
        triageTask = nil
    }
}
