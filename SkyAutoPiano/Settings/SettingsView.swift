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
    @ObservedObject private var piano = PianoStore.shared
    @Environment(\.openURL) private var openURL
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
        #if os(iOS)
        iOSBody
        #else
        macBody
        #endif
    }

    #if os(iOS)
    /// Stage direction: one dark card per section, big title in
    /// content, no nav bar on the tab root. The PiP switch and the
    /// anti-mistouch switch moved here from Home, where the Stage
    /// mockup puts them.
    private var iOSBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("设置")
                    .font(.largeTitle.weight(.bold))
                if Platform.isSupported {
                    pairingCard
                    pipCard
                    antiMistouchCard
                }
                calibrationCard
                appCard
                if Platform.isSupported {
                    moreCard
                }
                aboutCard
                projectCard
                opensourceCard
                appInfoCard
                Text("SkyAutoPiano 是独立的第三方工具，与《光遇》及其运营方无关。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                // Breathing room so the floating tab bar never
                // covers the last card.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .toolbar(.hidden, for: .navigationBar)
        .fileImporter(isPresented: $isPickingPairingFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                importPairingFile(url)
            }
        }
    }

    /// One navigation row inside a stage card: icon + title,
    /// value on the right, system chevron (a NavigationLink in a
    /// ScrollView draws none by itself). Press feedback comes
    /// from the plain press style. The whole frame is the tap area
    /// (build 12 whole-row rule).
    private func stageNavRow<Destination: View>(
        color: Color,
        systemImage: String,
        symbolSize: CGFloat = 15,
        title: Text,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                SettingsRowLabel(color: color, systemImage: systemImage, symbolSize: symbolSize, title: title)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain))
    }

    /// A navigation row with a value on the right (version, log
    /// summary), same whole-frame tap area.
    private func stageNavRowWithValue<Destination: View>(
        color: Color,
        systemImage: String,
        symbolSize: CGFloat = 15,
        title: Text,
        value: String,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                SettingsRowLabel(color: color, systemImage: systemImage, symbolSize: symbolSize, title: title)
                Spacer()
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain))
    }

    private var pairingCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("配对与连接")
                    .font(.headline)
                // The loopback tunnel's own status row: the Play
                // page's pill used to be the only place it showed.
                WithPerceptionTracking {
                    let device = Platform.shared.device
                    HStack(spacing: 12) {
                        SettingsRowLabel(color: .green, systemImage: "network", title: Text("LocalDevVPN"))
                        Spacer()
                        HStack(spacing: 6) {
                            Circle().fill(vpnColor(device.tunnelFound)).frame(width: 8, height: 8)
                            Text(verbatim: vpnText(device.tunnelFound))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                // Pairing & connection (NATIVE-PLAN §2 item 28):
                // the first-run setup gate is gone, so the two
                // pairing actions live here now — wireless pairing
                // pushes its flow page, importing a pairing file
                // runs the same PairingStore.save path
                // PairingSetupView used.
                WithPerceptionTracking {
                    let pairing = PairingStore.shared
                    HStack(spacing: 12) {
                        SettingsRowLabel(color: .blue, systemImage: "link", title: Text("Pairing File"))
                        Spacer()
                        Text(verbatim: pairing.isPaired
                            ? (pairing.device?.name ?? String(localized: "Paired"))
                            : String(localized: "Not Paired"))
                            .foregroundStyle(.secondary)
                    }
                }
                stageNavRow(color: .blue, systemImage: "wifi", title: Text("Wireless Pairing")) {
                    PairingSettingsView()
                }
                Button {
                    isPickingPairingFile = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel(color: .teal, systemImage: "doc.badge.plus", title: Text("Import Pairing File"))
                        Spacer()
                    }
                    .foregroundStyle(.primary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }
        }
    }

    private func vpnColor(_ found: Bool?) -> Color {
        switch found {
        case true: .green
        case false: piano.vpnInstalled ? .orange : .gray
        case nil: .gray
        }
    }

    private func vpnText(_ found: Bool?) -> String {
        switch found {
        case true: String(localized: "Connected")
        case false: piano.vpnInstalled ? String(localized: "Not Connected") : String(localized: "Not Installed")
        case nil: String(localized: "Checking…")
        }
    }

    /// The PiP switch, moved here from Home (Stage mockup):
    /// while the switch is on, the floating window shows the
    /// song, progress and next song live. The live card itself
    /// lives on its own page, one tap below.
    private var pipCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("画中画")
                            .font(.headline)
                        Text("开启后，切到游戏里，角落的小窗实时显示歌名、进度和下一首；没在播放就显示「未在播放」。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle(isOn: $piano.pipEnabled) {
                        Text(verbatim: String(localized: "Picture in Picture"))
                    }
                    .labelsHidden()
                    .disabled(!piano.pipSupported)
                }
                stageNavRow(color: .purple, systemImage: "pip", title: Text("实时画面")) {
                    PianoPiPView()
                }
            }
        }
    }

    /// The anti-mistouch switch, moved here from Home (Stage
    /// mockup): a banner or leaving the game pauses playback at
    /// once so nothing is tapped by mistake.
    private var antiMistouchCard: some View {
        StageCard {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("通知防误触")
                        .font(.headline)
                    Text("通知横幅来了、或离开游戏时，立刻暂停播放，免得误触。第一次开始播放时会提醒开专注模式（只提醒一次）。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(isOn: Binding(get: { piano.autoSwipe }, set: { piano.setAutoSwipe($0) })) {
                    Text(verbatim: String(localized: "Swipe the Banner Away and Resume"))
                }
                .labelsHidden()
            }
        }
    }

    // 1.0.3(2): the tutorial and Assistive Dot rows were deleted
    // here (Grace, 2026-12-10) — only calibration remains.
    private var calibrationCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                // The calibration screen has no home card any more
                // (Console has no home cards) — it is reached here.
                stageNavRow(color: .purple, systemImage: "keyboard", title: Text("键位校准")) {
                    PianoCalibrationView()
                }
            }
        }
    }

    private var appCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                stageNavRowWithValue(color: .gray, systemImage: "app", title: Text("App"), value: versionDisplay) {
                    AppSettingsView()
                }
                stageNavRowWithValue(color: .gray, systemImage: "doc.text", title: Text("日志"), value: logSummaryValue) {
                    PianoLogView()
                }
            }
        }
    }

    /// The log's size line, read live each time Settings renders.
    private var logSummaryValue: String {
        let stats = AppLog.shared.stats
        return String(
            format: String(localized: "%lld entries, %lld bytes"),
            stats.lines, stats.bytes)
    }

    private var moreCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                // D5 (Grace, 2026-12-11): the tutorial page is
                // gone entirely, entry included — the tutorial
                // told users to build a "stop" shortcut that
                // Shortcuts cannot offer (stop is not exposed).
                stageNavRow(color: .green, systemImage: "arrow.clockwise.circle", title: Text("Background Service")) {
                    BackgroundView()
                }
                stageNavRow(color: .orange, systemImage: "lock.open", title: Text("Automatic Unlock")) {
                    AutoUnlockView()
                }
                WithPerceptionTracking {
                    stageNavRow(color: .purple, systemImage: "terminal", title: Text("More Features")) {
                        DeveloperView()
                    }
                    .badge(DeveloperSettings.shared.isPublishing ? Text(verbatim: "") : nil)
                }
            }
        }
    }

    private var aboutCard: some View {
        StageCard {
            VStack(spacing: 6) {
                Image(systemName: "pianokeys")
                    .font(.system(size: 44))
                Text(verbatim: "SkyAutoPiano")
                    .font(.title3.bold())
                Text(verbatim: versionDisplay)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("《光遇》15 键自动弹琴：自动识别琴键位置，内置曲库，支持播放列表、变速与热门歌曲。")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    private var projectCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("项目")
                    .font(.headline)
                Button {
                    openURL(Self.appRepository)
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel(color: Color(white: 0.22), systemImage: "chevron.left.forwardslash.chevron.right", symbolSize: 11, title: Text("GitHub 仓库 SkyAutoPianoApp"))
                        Spacer()
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    // C1 (1.0.4): the whole row is the tap area —
                    // this HStack+Spacer row had no contentShape,
                    // so taps on the blank middle fell through.
                    .contentShape(Rectangle())
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }
        }
    }

    private var opensourceCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("开源与致谢")
                    .font(.headline)
                Button {
                    openURL(Self.sourceCode)
                } label: {
                    HStack(spacing: 12) {
                        SettingsRowLabel(color: .teal, systemImage: "chevron.left.forwardslash.chevron.right", symbolSize: 11, title: Text("查看开源代码"))
                        Spacer()
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(.primary)
                    // C2 (1.0.4): same whole-row fix as C1.
                    .contentShape(Rectangle())
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
                stageNavRow(color: .gray, systemImage: "doc.text", title: Text("开源许可证 GPL-3.0")) {
                    LicenseView()
                }
                stageNavRow(color: .orange, systemImage: "music.note.list", symbolSize: 13, title: Text("曲库来源说明")) {
                    LibrarySourceView()
                }
            }
        }
    }

    private var appInfoCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("应用信息")
                    .font(.headline)
                HStack {
                    Text("版本")
                    Spacer()
                    Text(verbatim: versionDisplay)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("应用标识")
                    Spacer()
                    Text(verbatim: bundleID)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    #endif

    #if os(macOS)
    private var macBody: some View {
        Form {
            Section {
                NavigationLink {
                    AppSettingsView()
                } label: {
                    SettingsRowLabel(color: .gray, systemImage: "app", title: Text("App"))
                }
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
                    Text("《光遇》15 键自动弹琴：自动识别琴键位置，内置曲库，支持播放列表、变速与热门歌曲。")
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
                    SettingsRowLabel(color: .teal, systemImage: "chevron.left.forwardslash.chevron.right", symbolSize: 11, title: Text("查看开源代码"))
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
        .formStyle(.grouped)
        .unboundedFormWidth()
        .navigationTitle("Settings")
    }
    #endif

    #if os(iOS)
    /// The import path PairingSetupView used during setup:
    /// read the picked file, validate and store it via
    /// PairingStore.save; failures go through the global presenter.
    private func importPairingFile(_ url: URL) {
        Task {
            do {
                try PairingStore.shared.save(try await url.pickedFileContents())
                AppLogLine("Pairing", "pairing file imported: \(url.lastPathComponent)")
            } catch {
                AppLogLine("Pairing", "pairing file import failed: \(error.localizedDescription)")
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
        #if os(iOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StageCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Version")
                            .font(.headline)
                        HStack {
                            Label("Current Version", systemImage: "number")
                            Spacer()
                            Text(verbatim: versionDisplay)
                                .foregroundStyle(.secondary)
                        }
                        // The installed engine version, read live
                        // from the swiplet store (build 10): the
                        // bundled copy replaces the installed one
                        // only when its marker is strictly newer,
                        // so this is the version actually running.
                        WithPerceptionTracking {
                            let engine = SwipletStore.shared.versions[SwipletStore.bundledID]
                            HStack {
                                Label("引擎", systemImage: "cpu")
                                Spacer()
                                Text(verbatim: engine ?? "—")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        PianoBlockButton(
                            kind: .secondary,
                            title: isCheckingUpdate ? String(localized: "Checking for Updates…") : String(localized: "Check for Updates"),
                            disabled: isCheckingUpdate
                        ) {
                            Task { await checkForUpdates() }
                        }
                    }
                }
                StageCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Cache")
                            .font(.headline)
                        HStack {
                            Label("Cache Size", systemImage: "internaldrive")
                            Spacer()
                            if let cacheSize {
                                Text(cacheSize.formatted(.byteCount(style: .file)))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let cacheSize, cacheSize > 0 {
                            PianoBlockButton(kind: .danger, title: String(localized: "Clear Cache")) {
                                Task { await clearCache() }
                            }
                        }
                    }
                }
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("App")
        .navigationBarTitleDisplayMode(.inline)
        .alert($alert)
        .task {
            cacheSize = await Task.detached(priority: .utility) { AppDirectory.cacheSize() }.value
        }
        #else
        Form {
            Section("Version") {
                LabeledContentCompat {
                    Text(verbatim: versionDisplay)
                } label: {
                    Label("Current Version", systemImage: "number")
                }
                WithPerceptionTracking {
                    let engine = SwipletStore.shared.versions[SwipletStore.bundledID]
                    LabeledContentCompat {
                        Text(verbatim: engine ?? "—")
                    } label: {
                        Label("引擎", systemImage: "cpu")
                    }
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
        .formStyle(.grouped)
        .unboundedFormWidth()
        .navigationTitle("App")
        .alert($alert)
        .task {
            cacheSize = await Task.detached(priority: .utility) { AppDirectory.cacheSize() }.value
        }
        #endif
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
                    AlertState.Action(label: String(localized: "Download New Version"), role: nil, isDefault: true) {
                        UpdateDownloader.shared.begin(info)
                    },
                    AlertState.Action(label: String(localized: "Open Page"), role: nil) {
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
}
