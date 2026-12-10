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
    case play
    case queue
    case library
    case settings
}

struct HomeView: View {
    @State private var selection: HomeTab = .play
    private let homeRequest = HomeRequest.shared
    @ObservedObject private var store = PianoStore.shared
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
                case .home: selection = .play
                case .settings: selection = .settings
                }
            }
            // Engine reports and the recognition sheet hang on the
            // root, so they surface no matter which tab raised them
            // (build 12: the Play page no longer owns them).
            .alert($store.report)
            .alert(
                String(localized: "Before You Play"),
                isPresented: Binding(
                    get: { store.dndReminderPending },
                    set: { if !$0 { store.dismissDNDReminder() } }
                )
            ) {
                Button(String(localized: "OK"), role: .cancel) { store.dismissDNDReminder() }
            } message: {
                Text("Turn on Focus (Do Not Disturb) before playing, so notification banners cannot cover the keys and make you tap out of the game.")
            }
            .sheet(isPresented: Binding(
                get: { store.recognizeText != nil },
                set: { if !$0 { store.recognizeText = nil } }
            )) {
                recognizeSheet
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
                    // A-M9 (D3): "later" means the next cold
                    // launch, not never.
                    updateChecker.snoozeUntilNextLaunch()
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
                    await updateChecker.checkAutomatically(launch: true)
                    // The store starts once, here — not on the Play
                    // page's appear. Tab switches used to stop its
                    // polling (the Play page disappeared), which
                    // also starved the PiP window on the Settings
                    // tab; polling now runs across all four tabs.
                    await PianoStore.shared.start()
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
                    Tab(String(localized: "Play"), systemImage: "pianokeys", value: HomeTab.play) {
                        NavigationStackCompat {
                            homeView
                        }
                    }
                    Tab(String(localized: "Queue"), systemImage: "list.bullet", value: HomeTab.queue) {
                        NavigationStackCompat {
                            PianoQueueListView()
                        }
                    }
                    Tab(String(localized: "Library"), systemImage: "music.note", value: HomeTab.library) {
                        NavigationStackCompat {
                            PianoLibraryView()
                        }
                    }
                    Tab(String(localized: "Settings"), systemImage: "gearshape", value: HomeTab.settings) {
                        NavigationStackCompat {
                            SettingsView()
                        }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
            } else {
                TabView(selection: $selection) {
                    NavigationStackCompat {
                        homeView
                    }
                    .tabItem { Label(String(localized: "Play"), systemImage: "pianokeys") }
                    .tag(HomeTab.play)
                    NavigationStackCompat {
                        PianoQueueListView()
                    }
                    .tabItem { Label(String(localized: "Queue"), systemImage: "list.bullet") }
                    .tag(HomeTab.queue)
                    NavigationStackCompat {
                        PianoLibraryView()
                    }
                    .tabItem { Label(String(localized: "Library"), systemImage: "music.note") }
                    .tag(HomeTab.library)
                    NavigationStackCompat {
                        SettingsView()
                    }
                    .tabItem { Label(String(localized: "Settings"), systemImage: "gearshape") }
                    .tag(HomeTab.settings)
                }
            }
        }
        .onChangeCompat(of: scenePhase == .active, initial: true) { active in
            guard Platform.isSupported, active != isProbing else { return }
            isProbing = active
            if active {
                Platform.shared.device.startProbing()
                PianoStore.shared.refreshVPNInstalled()
            } else {
                Platform.shared.device.stopProbing()
            }
        }
        #else
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let page = $0 { selection = page } })) {
                Label(String(localized: "Play"), systemImage: "pianokeys")
                    .tag(HomeTab.play)
                Label(String(localized: "Queue"), systemImage: "list.bullet")
                    .tag(HomeTab.queue)
                Label(String(localized: "Library"), systemImage: "music.note")
                    .tag(HomeTab.library)
                Label(String(localized: "Settings"), systemImage: "gearshape")
                    .tag(HomeTab.settings)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            NavigationStack {
                switch selection {
                case .play, .queue, .library:
                    ContentUnavailableView("Not Available on Mac", systemImage: "desktopcomputer")
                        .navigationTitle(String(localized: "Play"))
                case .settings:
                    SettingsView()
                }
            }
            .id(selection)
        }
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var homeView: some View {
        if #available(iOS 17.4, *), Platform.isSupported {
            PianoHomeView()
        } else {
            PlatformUnsupportedView(title: "Home")
        }
    }

    /// The recognition result sheet: the actions sit at the top
    /// (acceptance fix ⑳) — the save / discard choices are the
    /// first thing on the page, the result text reads below them.
    private var recognizeSheet: some View {
        NavigationStackCompat {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let fit = store.pendingFit {
                        let missing = (1 ... 15).filter { !store.pendingFoundKeys.contains($0) }
                        Text("识别结果")
                            .font(.title2.weight(.bold))
                        StageKeyStateGrid(
                            found: Set(store.pendingFoundKeys),
                            missing: Set(missing)
                        )
                        StageCard {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("Coordinates")
                                        .font(.headline)
                                    Spacer()
                                    Text(verbatim: fit.summary)
                                        .font(.system(.body, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text(
                                    verbatim: String(
                                        format: String(localized: "Found %lld of 15 keys · Missing %lld: %@"),
                                        store.pendingFoundKeys.count,
                                        missing.count,
                                        missing.map(String.init).joined(separator: "、")
                                    )
                                )
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                        }
                        PianoBlockButton(kind: .primary, title: String(localized: "Save the Recognized Positions")) {
                            store.savePendingCalibration()
                        }
                        HStack(spacing: 12) {
                            PianoBlockButton(kind: .secondary, title: String(localized: "Recognize Again")) {
                                store.recognize()
                            }
                            PianoBlockButton(kind: .danger, title: String(localized: "Discard This Recognition")) {
                                store.discardPendingCalibration()
                            }
                        }
                    }
                    Text(verbatim: store.recognizeText ?? "")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(20)
            }
            .background(StageBackground())
            .navigationTitle("Recognition Result")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "OK")) {
                        store.recognizeText = nil
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
    #endif
}
