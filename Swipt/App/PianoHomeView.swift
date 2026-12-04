import Perception
import SwiftUI

/// The home tab *is* the piano (spec item 12). Since the full
/// native pass (NATIVE-PLAN §5) the tab renders the native
/// PianoRootView; the bundled package is still installed on first
/// launch — it carries the engine (extension + service) — but its
/// embedded interface is no longer presented anywhere in the app.
/// While the first-launch bundled install is still running, a placeholder
/// stands in; the install is kicked off from AppLaunch and retried here.
@available(iOS 17.4, *)
struct PianoHomeView: View {
    private let swiplets = SwipletStore.shared

    var body: some View {
        WithPerceptionTracking {
            Group {
                if swiplets.interfaces[SwipletStore.bundledID] != nil {
                    PianoRootView()
                } else {
                    VStack(spacing: 16) {
                        ContentUnavailableViewCompat {
                            Label("SkyAutoPiano", systemImage: "pianokeys")
                        } description: {
                            Text("Preparing the built-in piano…")
                        }
                        // If the first-launch install failed, the page
                        // must not sit here forever with no way out.
                        Text(verbatim: "如果长时间停在这一步，点重试；还是不行就重启应用。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button {
                            Task { await swiplets.installBundledSwipletIfNeeded() }
                        } label: {
                            Text(verbatim: "重试")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            }
            .onAppear {
                SwipletHost.shared.prepare(swiplets.interfaces)
            }
            .onChange(of: swiplets.interfaces) {
                SwipletHost.shared.prepare(swiplets.interfaces)
            }
            .task {
                await swiplets.installBundledSwipletIfNeeded()
            }
        }
    }
}
