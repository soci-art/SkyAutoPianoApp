import Perception
import SwiftUI

@Perceptible
final class HomeRequest {
    enum Pending: Equatable {
        case home
        case settings
    }

    static let shared = HomeRequest()
    var pending: Pending?
}

enum HomeTab: Hashable {
    case home
    case settings
}

struct HomeView: View {
    @State private var selection: HomeTab = .home
    private let homeRequest = HomeRequest.shared
    @ObservedObject private var updateChecker = AppUpdateChecker.shared
    @ObservedObject private var updateDownloader = UpdateDownloader.shared
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @State private var isProbing = false
    @State private var isSettingUp = AutomatedSetupView.isRequested
    #endif

    var body: some View {
        layout
            // Stage is a dark-only design (approved 2026-12-10):
            // pin dark so the navy stage and dark cards never mix
            // with light system chrome.
            .preferredColorScheme(.dark)
            .modifier(ErrorAlertPresenter())
            #if os(iOS)
            .background {
                if AutomatedSetupView.isRequested, !isSettingUp {
                    Color.clear
                        .accessibilityElement()
                        .accessibilityIdentifier("setup-finished")
                }
            }
            #endif
            .onChangeCompat(of: homeRequest.pending, initial: true) { pending in
                guard let pending else { return }
                homeRequest.pending = nil
                switch pending {
                case .home: selection = .home
                case .settings: selection = .settings
                }
            }
            // Automatic update reminder (1.0.1 build 2): the checker
            // runs on launch and on each return to the foreground
            // (throttled inside), and a found update surfaces here
            // once per remote version+build.
            .alert(
                String(localized: "Update Available"),
                isPresented: Binding(
                    get: { updateChecker.pendingUpdate != nil },
                    set: { if !$0 { updateChecker.pendingUpdate = nil } }
                ),
                presenting: updateChecker.pendingUpdate
            ) { info in
                Button(String(localized: "Download New Version")) {
                    updateChecker.pendingUpdate = nil
                    updateDownloader.begin(info)
                }
                Button(String(localized: "Open Page")) {
                    openURL(info.pageURL)
                    updateChecker.pendingUpdate = nil
                }
                Button(String(localized: "Remind Me Later"), role: .cancel) {
                    updateChecker.pendingUpdate = nil
                }
            } message: { info in
                Text(String(
                    format: String(localized: "A new version %@ is available. You have %@."),
                    info.display,
                    updateChecker.currentDisplay
                ))
            }
            // The in-app download sheet hangs on the root so both
            // update alerts (this reminder and the Settings manual
            // check) can open it.
            .sheet(isPresented: $updateDownloader.isSheetPresented, onDismiss: { updateDownloader.sheetDismissed() }) {
                UpdateDownloadView()
            }
            #if os(iOS)
            .task {
                if Platform.isSupported {
                    await updateChecker.checkAutomatically()
                }
            }
            .onChangeCompat(of: scenePhase == .active) { active in
                if active, Platform.isSupported {
                    Task { await updateChecker.checkAutomatically() }
                }
            }
            #endif
    }

    @ViewBuilder
    private var layout: some View {
        #if os(iOS)
        WithPerceptionTracking {
            if Platform.isSupported, isSettingUp {
                AutomatedSetupView { isSettingUp = false }
            } else if #available(iOS 18, *) {
                TabView(selection: $selection) {
                    Tab("Home", systemImage: "pianokeys", value: HomeTab.home) {
                        homeView
                    }
                    Tab("Settings", systemImage: "gearshape", value: HomeTab.settings) {
                        NavigationStackCompat {
                            SettingsView()
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
            } else {
                TabView(selection: $selection) {
                    homeView
                        .tabItem { Label("Home", systemImage: "pianokeys") }
                        .tag(HomeTab.home)
                    NavigationStackCompat {
                        SettingsView()
                    }
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                    .tag(HomeTab.settings)
                }
            }
        }
        .onChangeCompat(of: scenePhase == .active, initial: true) { active in
            guard Platform.isSupported, active != isProbing else { return }
            isProbing = active
            if active {
                Platform.shared.device.startProbing()
            } else {
                Platform.shared.device.stopProbing()
            }
        }
        #else
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let page = $0 { selection = page } })) {
                Label("Home", systemImage: "pianokeys")
                    .tag(HomeTab.home)
                Label("Settings", systemImage: "gearshape")
                    .tag(HomeTab.settings)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            NavigationStack {
                switch selection {
                case .home:
                    ContentUnavailableView("Not Available on Mac", systemImage: "desktopcomputer")
                        .navigationTitle("Home")
                case .settings:
                    SettingsView()
                }
            }
            .id(selection)
        }
        #endif
    }

    #if os(iOS)
    // No NavigationStackCompat around the home tab: the native piano
    // home hosts its own navigation stack as the tab root and must
    // not sit inside another stack (see PianoHomeView).
    @ViewBuilder
    private var homeView: some View {
        if #available(iOS 17.4, *), Platform.isSupported {
            PianoHomeView()
        } else {
            PlatformUnsupportedView(title: "Home")
        }
    }
    #endif
}
