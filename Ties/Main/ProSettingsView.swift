import SwiftUI
import TiesPro

/// Settings › Pro: ProKit's activation screen (status, key, Buy, Restore, Deactivate) and one
/// sentence on what Pro is for. Ties has no language setting of its own, so the screen follows
/// the system's language, English or Arabic.
struct ProSettingsView: View {
    @EnvironmentObject private var pro: Pro

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ProActivationView(pro: pro)
            Text("Everything Ties does today stays free. Ties Pro adds extras that work for you, on this Mac, with your own keys. One key works on up to three Macs.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
