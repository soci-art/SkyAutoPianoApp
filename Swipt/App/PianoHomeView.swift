import Perception
import SwiftUI

/// The home tab *is* the piano (spec item 12): the bundled swiplet's
/// interface is embedded directly as the tab's root view rather than being
/// reached through a list. The surface is deliberately neither pushed nor
/// presented — pushing a view that hosts its own NavigationStack onto
/// another NavigationStack hangs the main thread on iOS 27.2 (see
/// SwipletPresentation), and the modal route stays reserved for
/// notification deep links. As a tab root the surface avoids both paths;
/// its own in-page navigation lives entirely inside the surface.
/// While the first-launch bundled install is still running, a placeholder
/// stands in; the install is kicked off from AppLaunch and retried here.
@available(iOS 17.4, *)
struct PianoHomeView: View {
    private let swiplets = SwipletStore.shared

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let entry = swiplets.interfaces[SwipletStore.bundledID] {
                    SwipletInterface(name: SwipletStore.bundledID, entry: entry)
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
