import Perception
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

/// Settings-app style row icon: a coloured rounded square with a
/// white symbol (0.4.0 design pass, matching the piano pages).
private struct SettingsIcon: View {
    let color: Color
    let systemImage: String
    var size: CGFloat = 15

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct SettingsRowLabel: View {
    let color: Color
    let systemImage: String
    var symbolSize: CGFloat = 15
    let title: Text

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(color: color, systemImage: systemImage, size: symbolSize)
            title
        }
    }
}

struct SettingsView: View {
    private static let sourceCode = URL(string: "https://github.com/swipt-automation/swipt")!
    private static let appRepository = URL(string: "https://github.com/soci-art/SkyAutoPianoApp")!

    #if os(iOS)
    @State private var isPickingPairingFile = false
    #endif

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    private var versionDisplay: String {
        appBuild.isEmpty ? appVersion : "\(appVersion)(\(appBuild))"
    }

    private var bundleID: String {
        Bundle.main.bundleIdentifier ?? ""
    }

    var body: some View {
        Form {
            #if os(iOS)
            if Platform.isSupported {
                // Pairing & connection (NATIVE-PLAN §2 item 28): the
                // first-run setup gate is gone, so the two pairing
                // actions live here now — wireless pairing pushes its
                // flow page, importing a pairing file runs the same
                // PairingStore.save path PairingSetupView used.
                Section("Pairing & Connection") {
                    WithPerceptionTracking {
                        let pairing = PairingStore.shared
                        LabeledContentCompat {
                            Text(verbatim: pairing.isPaired
                                ? (pairing.device?.name ?? String(localized: "Paired"))
                                : String(localized: "Not Paired"))
                        } label: {
                            SettingsRowLabel(color: .blue, systemImage: "link", title: Text("Pairing File"))
                        }
                    }
                    NavigationLink {
                        PairingSettingsView()
                    } label: {
                        SettingsRowLabel(color: .blue, systemImage: "wifi", title: Text("Wireless Pairing"))
                    }
                    Button {
                        isPickingPairingFile = true
                    } label: {
                        SettingsRowLabel(color: .teal, systemImage: "doc.badge.plus", title: Text("Import Pairing File"))
                    }
                    .formRowButtonStyleCompat()
                }
                .fileImporter(isPresented: $isPickingPairingFile, allowedContentTypes: [.item]) { result in
                    if case .success(let url) = result {
                        importPairingFile(url)
                    }
                }
            }
            #endif
            Section {
                NavigationLink {
                    AppSettingsView()
                } label: {
                    SettingsRowLabel(color: .gray, systemImage: "app", title: Text("App"))
                }
                #if os(iOS)
                if Platform.isSupported {
                    NavigationLink {
                        TutorialSetupView(onFinish: {})
                    } label: {
                        SettingsRowLabel(color: .blue, systemImage: "book", title: Text("教程设置"))
                    }
                    NavigationLink {
                        BackgroundView()
                    } label: {
                        SettingsRowLabel(color: .green, systemImage: "arrow.clockwise.circle", symbolSize: 13, title: Text("Background Service"))
                    }
                    NavigationLink {
                        AutoUnlockView()
                    } label: {
                        SettingsRowLabel(color: .orange, systemImage: "lock.open", title: Text("Automatic Unlock"))
                    }
                    WithPerceptionTracking {
                        NavigationLink {
                            DeveloperView()
                        } label: {
                            SettingsRowLabel(color: .purple, systemImage: "terminal", title: Text("More Features"))
                        }
                        .badge(DeveloperSettings.shared.isPublishing ? Text(verbatim: "") : nil)
                    }
                }
                #endif
            }
            // About page (spec item 20, wording approved 2026-11-11):
            // header, project links, open-source credits, app info and
            // the disclaimer. Every row except the app-info pair jumps
            // somewhere. No library song counts here (spec item 21).
            Section {
                VStack(spacing: 6) {
                    Image(systemName: "pianokeys")
                        .font(.system(size: 44))
                    Text(verbatim: "SkyAutoPiano")
                        .font(.title3.bold())
                    Text(verbatim: versionDisplay)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("《光遇》15 键自动弹琴：自动识别琴键位置，内置曲库，支持播放列表、随机播放、变速与热门歌曲。")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            Section("项目") {
                Link(destination: Self.appRepository) {
                    SettingsRowLabel(color: Color(white: 0.22), systemImage: "chevron.left.forwardslash.chevron.right", symbolSize: 11, title: Text("GitHub 仓库 SkyAutoPianoApp"))
                }
                .formRowButtonStyleCompat()
                .formRowButtonStyleCompat()
            }
            Section("开源与致谢") {
                Link(destination: Self.sourceCode) {
                    SettingsRowLabel(color: .teal, systemImage: "chevron.left.forwardslash.chevron.right", symbolSize: 11, title: Text("基于 Swipt 开源代码构建"))
                }
                .formRowButtonStyleCompat()
                NavigationLink {
                    LicenseView()
                } label: {
                    SettingsRowLabel(color: .gray, systemImage: "doc.text", title: Text("开源许可证 GPL-3.0"))
                }
                NavigationLink {
                    LibrarySourceView()
                } label: {
                    SettingsRowLabel(color: .orange, systemImage: "music.note.list", symbolSize: 13, title: Text("曲库来源说明"))
                }
            }
            Section("应用信息") {
                LabeledContent("版本") {
                    Text(verbatim: versionDisplay)
                }
                LabeledContent("应用标识") {
                    Text(verbatim: bundleID)
                }
            }
            Section {
                Text("SkyAutoPiano 是独立的第三方工具，与《光遇》及其运营方无关。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .unboundedFormWidth()
        #endif
        .navigationTitle("Settings")
    }

    #if os(iOS)
    /// The import path PairingSetupView used during setup:
    /// read the picked file, validate and store it via
    /// PairingStore.save; failures go through the global presenter.
    private func importPairingFile(_ url: URL) {
        Task {
            do {
                try PairingStore.shared.save(try await url.pickedFileContents())
            } catch {
                ErrorAlert.shared.report(String(localized: "Couldn’t Import the Pairing File"), error: error)
            }
        }
    }
    #endif
}

/// Full GPL-3.0 text, read from the LICENSE file at the repository
/// root (it ships inside the app resources with the source tree).
private struct LicenseView: View {
    private var text: String {
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: nil),
           let contents = try? String(contentsOf: url, encoding: .utf8) {
            return contents
        }
        return "许可证全文见 GitHub 仓库根目录的 LICENSE 文件（GNU 通用公共许可证第三版）。"
    }

    var body: some View {
        ScrollView {
            Text(verbatim: text)
                .font(.system(.caption, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle("GPL-3.0")
    }
}

/// Where the built-in sheets come from and how they were converted.
private struct LibrarySourceView: View {
    var body: some View {
        Form {
            Section {
                Text("内置曲库的曲谱来自公开的 Sky Studio 曲谱分享（GitHub 上的 SkyAutoMusic 曲谱库），均为玩家自制或转录的曲谱。")
                Text("收录时统一转成应用的曲谱格式，只保留未加密的曲谱；歌名、作者按曲谱文件里写明的信息标注。")
                Text("曲谱版权归原作者所有；如需撤下某首，请到 GitHub 仓库提 Issue 说明。")
            }
        }
        .navigationTitle("曲库来源说明")
    }
}

private struct AppSettingsView: View {
    @State private var language = AppLanguage.selected
    @State private var cacheSize: Int64?
    @State private var alert: AlertState?
    @State private var isCheckingUpdate = false
    @Environment(\.openURL) private var openURL

    private var versionDisplay: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? version : "\(version)(\(build))"
    }

    var body: some View {
        Form {
            Section {
                Picker(selection: $language) {
                    Text(verbatim: AppLanguage.systemDefaultName(in: language)).tag(String?.none)
                    ForEach(AppLanguage.available, id: \.self) { code in
                        Text(verbatim: AppLanguage.name(of: code)).tag(String?.some(code))
                    }
                } label: {
                    Label("Language", systemImage: "globe")
                }
                .onChangeCompat(of: language) { language in
                    AppLanguage.select(language)
                    #if os(macOS)
                    let actions = [
                        AlertState.Action(label: String(localized: "Later"), role: .cancel) {},
                        AlertState.Action(label: String(localized: "Restart"), role: nil, isDefault: true, perform: relaunch),
                    ]
                    #else
                    let actions = [AlertState.Action(label: String(localized: "OK"), role: .cancel, isDefault: true) {}]
                    #endif
                    alert = AlertState(
                        title: String(localized: "Restart Required"),
                        message: String(localized: "The new language takes effect after you restart the app."),
                        actions: actions
                    )
                }
            }
            Section("Version") {
                LabeledContentCompat {
                    Text(verbatim: versionDisplay)
                } label: {
                    Label("Current Version", systemImage: "number")
                }
                Button {
                    Task { await checkForUpdates() }
                } label: {
                    Label {
                        Text(isCheckingUpdate ? String(localized: "Checking for Updates…") : String(localized: "Check for Updates"))
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
                .disabled(isCheckingUpdate)
                .formRowButtonStyleCompat()
            }
            Section("Cache") {
                LabeledContentCompat {
                    if let cacheSize {
                        Text(cacheSize.formatted(.byteCount(style: .file)))
                    }
                } label: {
                    Label("Cache Size", systemImage: "internaldrive")
                }
                if let cacheSize, cacheSize > 0 {
                    Button(role: .destructive) {
                        Task { await clearCache() }
                    } label: {
                        Label {
                            Text("Clear Cache")
                        } icon: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .formRowButtonStyleCompat()
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        .unboundedFormWidth()
        #else
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle("App")
        .alert($alert)
        .task {
            cacheSize = await Task.detached(priority: .utility) { AppDirectory.cacheSize() }.value
        }
    }

    private func checkForUpdates() async {
        isCheckingUpdate = true
        let outcome = await AppUpdateChecker.shared.checkManually()
        isCheckingUpdate = false
        switch outcome {
        case .update(let info):
            alert = AlertState(
                title: String(localized: "Update Available"),
                message: String(
                    format: String(localized: "A new version %@ is available. You have %@."),
                    info.display,
                    AppUpdateChecker.shared.currentDisplay
                ),
                actions: [
                    AlertState.Action(label: String(localized: "Go to Update"), role: nil, isDefault: true) {
                        openURL(info.pageURL)
                    },
                    AlertState.Action(label: String(localized: "OK"), role: .cancel) {},
                ]
            )
        case .latest:
            alert = AlertState(
                title: String(localized: "You're Up to Date"),
                message: String(
                    format: String(localized: "You have the latest version (%@)."),
                    AppUpdateChecker.shared.currentDisplay
                )
            )
        case .failed:
            alert = AlertState(
                title: String(localized: "Update Check Failed"),
                message: String(localized: "Couldn't reach the update source. Check your connection and try again.")
            )
        }
    }

    private func clearCache() async {
        cacheSize = nil
        do {
            try await Task.detached(priority: .userInitiated) { try AppDirectory.clearCaches() }.value
        } catch {
            alert = AlertState(String(localized: "Couldn’t Clear the Cache"), error: error)
        }
        cacheSize = await Task.detached(priority: .utility) { AppDirectory.cacheSize() }.value
    }

    #if os(macOS)
    private func relaunch() {
        Task {
            do {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
                NSApp.terminate(nil)
            } catch {
                alert = AlertState(String(localized: "Couldn’t Restart the App"), error: error)
            }
        }
    }
    #endif
}
