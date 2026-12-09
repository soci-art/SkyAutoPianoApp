import Perception
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Pages the native home pushes. The four library pages are simple
/// native lists over the same data sources in this batch; batch 2
/// fleshes them out (batch-1 staging decision, see NATIVE-PLAN §6).
enum PianoPage: Hashable {
    case builtin
    case hot
    case mine
    case queue
    case dot
    case tutorial
}

/// A big filled block button, the redesign's one button shape:
/// primary blue, secondary dark gray, danger red; the whole block
/// is the tap target, fill included in the press treatment.
///
/// Seventh press-feedback round (build 7, Apple UI Craft
/// `references/interaction/05-press-feedback-states.md`): the
/// zero-distance drag gesture that drove the press state in
/// build 6 is GONE. It stole the touch — taps stopped firing
/// (mode switch, log buttons) and a scroll started on a button
/// stopped working — which is exactly what that reference
/// forbids: a button's press state comes only from `Button` +
/// `ButtonStyle` and `configuration.isPressed`, never from a
/// custom gesture; the system then gives scroll arbitration,
/// press-cancel on slide-off, and accessibility for free. The
/// 0.22s minimum-life pulse is gone too: a tap is visible
/// because the RELEASE springs back with a whisper of overshoot
/// (0.30s, bounce 0.28), not because the pressed look is held.
/// Press-in is a fast critically damped spring (0.14s, bounce
/// 0); scale is 0.96. Blue and red dim lightly (−0.06); the
/// dark secondary fill cannot dim visibly, so it LIGHTENS
/// instead (+0.22) — the one luminance change the reference's
/// composition budget allows. Reduce Motion drops the shrink,
/// keeping the brighten/dim. Visual only, no haptics (Grace).
struct PianoBlockButton: View {
    enum Kind {
        case primary
        case secondary
        case danger
    }

    let kind: Kind
    let title: String
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PianoBlockButtonStyle(kind: kind))
        .disabled(disabled)
        // No clear row background: the button stays embedded in
        // its section card, so the card's four rounded corners
        // survive (acceptance fix ② — a clear row behind the
        // button made the card's bottom corners come out square).
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
    }

    private var background: Color {
        switch kind {
        case .primary: .blue
        case .secondary: Color(white: 0.17)
        case .danger: .red
        }
    }
}

/// The block buttons' press style: `isPressed` only, asymmetric
/// springs per Apple UI Craft (press-in 0.14s bounce 0, press-out
/// 0.30s bounce 0.28), scale 0.96, one luminance change.
private struct PianoBlockButtonStyle: ButtonStyle {
    let kind: PianoBlockButton.Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pressIn: Animation { .spring(duration: 0.14, bounce: 0) }
    private var pressOut: Animation { .spring(duration: 0.30, bounce: 0.28) }

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .brightness(pressed ? brightnessDelta : 0)
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1, anchor: .center)
            .animation(
                reduceMotion ? nil : (pressed ? pressIn : pressOut),
                value: pressed)
    }

    private var brightnessDelta: Double {
        switch kind {
        case .primary, .danger: -0.06
        case .secondary: 0.22
        }
    }
}

/// The one press feel for the piano UI's own controls.
///
/// Seventh round (build 7, Apple UI Craft
/// `references/interaction/05-press-feedback-states.md`): the
/// 0.22s minimum-life pulse and the zero-distance drag gesture
/// second witness are BOTH gone. The gesture stole taps and
/// blocked List scrolling (1.0.2(6) on Grace's device: mode
/// switch dead, log buttons dead, scroll dead on buttons), and
/// the pulse was a workaround for a problem the reference
/// solves properly: asymmetric springs — press-in fast and
/// critically damped (0.14s, bounce 0), press-out with a
/// whisper of overshoot (0.30s, bounce 0.28) — so a quick tap
/// is visible in the RELEASE pop, with the button uncovered.
/// The look rides `configuration.isPressed` only, the single
/// signal a `ButtonStyle` receives; the system then gives
/// scroll arbitration, press-cancel on slide-off, and
/// accessibility for free. Filled controls dim lightly
/// (−0.06) and shrink as one piece (fill included, scale
/// 0.96); plain rows fade deep (opacity 0.45) and shrink a
/// hair (0.97). The feedback is VISUAL only (Grace,
/// 2026-12-09: "not vibration, visual"). With Reduce Motion
/// on, the shrink goes away and only the dim / fade remains.
/// NavigationLink rows are deliberately NOT on this style: a
/// custom style suppresses the list's own press highlight, which
/// is the system's feedback for rows — the links keep the native
/// one (that suppression was half of why the rows felt dead).
struct PianoPressButtonStyle: ButtonStyle {
    enum Mode {
        case filled
        case plain
    }

    var mode: Mode = .filled
    var pressedScale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        PianoPressBody(configuration: configuration, mode: mode, pressedScale: pressedScale)
    }
}

private struct PianoPressBody: View {
    let configuration: ButtonStyleConfiguration
    let mode: PianoPressButtonStyle.Mode
    let pressedScale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The look tracks the finger and nothing else. No pulse, no
    /// gesture witness: the release pop makes the tap visible.
    private var active: Bool { configuration.isPressed }

    private var pressIn: Animation { .spring(duration: 0.14, bounce: 0) }
    private var pressOut: Animation { .spring(duration: 0.30, bounce: 0.28) }

    var body: some View {
        configuration.label
            .brightness(mode == .filled && active ? -0.06 : 0)
            .opacity(mode == .plain && active ? 0.45 : 1)
            .scaleEffect(scale, anchor: .center)
            .animation(
                reduceMotion ? nil : (active ? pressIn : pressOut),
                value: active)
    }

    private var scale: CGFloat {
        guard active, !reduceMotion else { return 1 }
        return mode == .filled ? pressedScale : 0.97
    }
}

/// A library entry row: coloured glyph square, title, gray value.
struct PianoEntryRow: View {
    let glyph: String
    let color: Color
    let title: String
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: glyph)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(verbatim: title)
            Spacer()
            if let value {
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
            }
            // No hand-drawn chevron: the NavigationLink wrapping
            // this row adds the system one (acceptance fix ⑦ —
            // drawing both stacked them into a double arrow).
        }
    }
}

/// The native piano home (NATIVE-PLAN §2): preview card, the dot /
/// tutorial entries directly under it, connection status,
/// calibration, import, library entries, playback, speed,
/// picture-in-picture, anti-mistouch and the app log.
/// No service switch, no version line, no refresh button.
@available(iOS 17.4, *)
struct PianoRootView: View {
    @ObservedObject private var store = PianoStore.shared
    @ObservedObject private var preview = PreviewStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var clearAlert: AlertState?
    @State private var fileImporterPresented = false
    @State private var logPresented = false
    @State private var logText = ""
    @State private var logSummary = ""

    var body: some View {
        NavigationStackCompat {
            List {
                if store.serviceFailed {
                    Section {
                        Label(String(localized: "The piano service ran into a problem. Restarting the app may fix it."), systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }
                previewSection
                entriesSection
                connectionSection
                calibrationSection
                importSection
                librarySection
                playbackSection
                speedSection
                pipSection
                antiMistouchSection
                logSection
                Section {
                    // Breathing room so the floating tab bar never
                    // covers the last rows.
                    Color.clear.frame(height: 60)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .navigationTitle(Text(verbatim: "SkyAutoPiano"))
            // Acceptance fix ⑨: the system document picker, JSON
            // files only. Cancelling it never calls the handler and
            // shows nothing — no form first, no "cancelled" report
            // after.
            .fileImporter(
                isPresented: $fileImporterPresented,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false,
                onCompletion: handlePickedFile)
            .sheet(isPresented: $logPresented) {
                NavigationStack {
                    ScrollView {
                        Text(logText.isEmpty ? String(localized: "The log is empty.") : logText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .navigationTitle(Text(verbatim: String(localized: "Log")))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { logPresented = false }
                        }
                    }
                }
            }
            .navigationDestination(for: PianoPage.self) { page in
                switch page {
                case .builtin: PianoBuiltinListView()
                case .hot: PianoHotListView()
                case .mine: PianoMineListView()
                case .queue: PianoQueueListView()
                case .dot: PianoDotView()
                case .tutorial: PianoTutorialView()
                }
            }
        }
        .alert($store.report)
        .alert($clearAlert)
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
        .onAppear {
            Task { await store.start() }
        }
        .onDisappear {
            store.stop()
        }
        .onChangeCompat(of: scenePhase == .active) { active in
            if active {
                store.refreshVPNInstalled()
            }
        }
    }

    /// A file came back from the system picker: read its bytes
    /// (the URL is security-scoped) and hand them to the engine.
    private func handlePickedFile(_ result: Result<[URL], Error>) {
        switch result {
        case let .failure(error):
            store.reportImportReadFailure(error)
        case let .success(urls):
            guard let url = urls.first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                store.importFileData(name: url.lastPathComponent, data: data)
            } catch {
                store.reportImportReadFailure(error)
            }
        }
    }

    // MARK: - Preview card (§2 item 3, §4)

    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Preview")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.blue, in: Capsule())
                    Spacer()
                }
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: preview.current?.title ?? "")
                            .font(.title3.weight(.bold))
                            .lineLimit(2)
                        Text(verbatim: previewSubtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        preview.toggle()
                    } label: {
                        Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 62, height: 62)
                            .background(.blue, in: Circle())
                    }
                    .buttonStyle(PianoPressButtonStyle(pressedScale: 0.95))
                    .disabled(preview.current == nil)
                }
                keyGrid
                progressBar
                if preview.current == nil {
                    Text("Tap the preview button beside a song in the library to preview it here.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            // Semantic card colour (acceptance fix ①): the card
            // used to be a hardcoded near-black while its title and
            // meta followed the system, so light mode rendered
            // dark text on a dark card. Every surface in this card
            // is now a semantic colour and adapts both ways.
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            // Acceptance fix ⑩: no horizontal row insets — the
            // card must span the section's full width so its edges
            // line up with the cards below (the old 16pt insets
            // stacked on top of the list's own margin and left the
            // card visibly narrower than every other card).
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var previewSubtitle: String {
        guard let song = preview.current else { return "" }
        var parts: [String] = []
        if !song.author.isEmpty { parts.append(song.author) }
        if song.noteCount > 0 { parts.append("\(song.noteCount) 音") }
        parts.append(timeText(song.durationMs))
        return parts.joined(separator: " · ")
    }

    private var keyGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
            ForEach(0 ..< 15, id: \.self) { key in
                let light = preview.keyLights[key]
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(light > 0 ? Color.blue.opacity(0.35 + 0.65 * light) : Color(uiColor: .tertiarySystemFill))
                        .shadow(color: light >= 1 ? .blue.opacity(0.8) : .clear, radius: 8)
                    Text(verbatim: "\(key + 1)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(light > 0 ? .white : .secondary)
                }
                .frame(height: 46)
            }
        }
    }

    private var progressBar: some View {
        let duration = max(1, preview.current?.durationMs ?? 0)
        let fraction = min(1, max(0, preview.positionMs / Double(duration)))
        return VStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(uiColor: .secondarySystemFill))
                    Capsule().fill(Color.blue)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 5)
            HStack {
                Text(verbatim: timeText(Int(preview.positionMs)))
                Spacer()
                Text(verbatim: timeText(preview.current?.durationMs ?? 0))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func timeText(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    // MARK: - Connection (§2 item 27: status only, no buttons)

    private var connectionSection: some View {
        Section("Connection") {
            // One tracked row per WithPerceptionTracking: it is an
            // opaque view, so wrapping two rows would collapse them
            // into a single cell.
            WithPerceptionTracking {
                let device = Platform.shared.device
                HStack(spacing: 10) {
                    Circle().fill(vpnColor(device.tunnelFound)).frame(width: 10, height: 10)
                    Text(verbatim: "LocalDevVPN")
                    Spacer()
                    Text(verbatim: vpnText(device.tunnelFound))
                        .foregroundStyle(.secondary)
                }
            }
            WithPerceptionTracking {
                let pairing = PairingStore.shared
                HStack(spacing: 10) {
                    Circle().fill(pairing.isPaired ? Color.green : Color.orange).frame(width: 10, height: 10)
                    Text("Pairing File")
                    Spacer()
                    Text(verbatim: pairingText(pairing))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func vpnColor(_ found: Bool?) -> Color {
        switch found {
        case true: .green
        case false: store.vpnInstalled ? .orange : .gray
        case nil: .gray
        }
    }

    private func vpnText(_ found: Bool?) -> String {
        switch found {
        case true: String(localized: "Connected")
        case false: store.vpnInstalled ? String(localized: "Not Connected") : String(localized: "Not Installed")
        case nil: String(localized: "Checking…")
        }
    }

    private func pairingText(_ pairing: PairingStore) -> String {
        guard pairing.isPaired else { return String(localized: "Not Paired") }
        let name = pairing.device?.name ?? ""
        return name.isEmpty ? String(localized: "Paired") : "\(String(localized: "Paired")) · \(name)"
    }

    // MARK: - Calibration (§2 items 4–6)

    /// Calibration completeness (acceptance fix ⑫, Grace's
    /// rule): only a calibration whose recognition truly
    /// measured all 15 keys may read as recognized. A saved
    /// calibration without a completeness record (pre-0.4.5)
    /// is unverified — never silently "complete".
    private enum CalCompleteness {
        case none
        case unverified
        case incomplete
        case complete
    }

    private var calCompleteness: CalCompleteness {
        guard store.calibrated else { return .none }
        guard let found = store.calFound else { return .unverified }
        return found >= 15 ? .complete : .incomplete
    }

    private var calStatusText: String {
        switch calCompleteness {
        case .none:
            return String(localized: "Not Recognized (Default Positions in Use)")
        case .unverified:
            return String(localized: "Saved · Completeness Not Verified")
        case .incomplete:
            return String(format: String(localized: "Incomplete · %lld Keys Missing"), store.calMissing.count)
        case .complete:
            return String(format: String(localized: "Recognized · %@"), store.calText)
        }
    }

    private var calDetailText: String? {
        switch calCompleteness {
        case .none:
            return String(localized: "Recognize once before playing for the first time.")
        case .unverified:
            return String(localized: "This calibration was saved before completeness was recorded. Recognize once more to check all 15 keys.")
        case .incomplete:
            return String(format: String(localized: "Not Recognized: Keys %@"),
                          store.calMissing.map(String.init).joined(separator: "、"))
        case .complete:
            return nil
        }
    }

    private var calibrationSection: some View {
        Section("Key Calibration") {
            HStack(spacing: 10) {
                Circle().fill(calCompleteness == .complete ? Color.green : Color.orange).frame(width: 10, height: 10)
                Text("Calibration Status")
                Spacer()
                Text(verbatim: calStatusText)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let detail = calDetailText {
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            PianoBlockButton(kind: .primary, title: String(localized: "Recognize Key Positions"), disabled: store.isBusy) {
                store.recognize()
            }
        }
    }

    private var recognizeSheet: some View {
        NavigationStackCompat {
            Form {
                // The actions sit at the top (acceptance fix ⑳):
                // the save / discard choices are the first thing on
                // the page, the result text reads below them.
                if let fit = store.pendingFit {
                    Section {
                        LabeledContentCompat {
                            Text(verbatim: fit.summary)
                        } label: {
                            Text("Coordinates")
                        }
                        Button {
                            store.savePendingCalibration()
                        } label: {
                            Text("Save the Recognized Positions")
                                .fontWeight(.semibold)
                        }
                        .buttonStyle(PianoPressButtonStyle(mode: .plain))
                        Button(role: .destructive) {
                            store.discardPendingCalibration()
                        } label: {
                            Text("Discard This Recognition")
                        }
                        .buttonStyle(PianoPressButtonStyle(mode: .plain))
                    }
                }
                Section {
                    Text(verbatim: store.recognizeText ?? "")
                }
            }
            .navigationTitle("Recognition Result")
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

    // MARK: - Import (§2 items 7–8)

    private var importSection: some View {
        Section("Import Sheets") {
            PianoBlockButton(kind: .primary, title: String(localized: "Import from Clipboard (Sky Studio JSON)"), disabled: store.isBusy) {
                store.importFromClipboard()
            }
            PianoBlockButton(kind: .secondary, title: String(localized: "Import from a Local File"), disabled: store.isBusy) {
                fileImporterPresented = true
            }
        }
    }

    // MARK: - Library entries (§2 items 9–11, 14)

    private var librarySection: some View {
        Section("Library") {
            NavigationLink(value: PianoPage.builtin) {
                PianoEntryRow(glyph: "乐", color: .blue, title: String(localized: "Built-in Library"))
            }
            NavigationLink(value: PianoPage.hot) {
                PianoEntryRow(glyph: "热", color: Color(red: 1, green: 0.22, blue: 0.37), title: String(localized: "Hot Songs"))
            }
            NavigationLink(value: PianoPage.mine) {
                PianoEntryRow(
                    glyph: "我", color: Color(red: 0.75, green: 0.35, blue: 0.95),
                    title: String(localized: "My Library"),
                    value: String(format: String(localized: "%lld Songs"), store.mineTotal))
            }
        }
    }

    // MARK: - Playback (§2 items 2, 12, 13)

    private var playbackSection: some View {
        Section("Playback") {
            HStack(spacing: 10) {
                Circle().fill(gameDotColor).frame(width: 10, height: 10)
                Text(verbatim: gameStatusText)
                    .lineLimit(2)
            }
            NavigationLink(value: PianoPage.queue) {
                PianoEntryRow(
                    glyph: "列", color: .green, title: String(localized: "Play Queue"),
                    value: queueEntryValue)
            }
            PianoBlockButton(kind: .primary, title: transportTitle) {
                store.playOrPauseResume()
            }
            HStack(spacing: 12) {
                PianoBlockButton(kind: .secondary, title: String(localized: "Next Song"), disabled: !isActivePlayback) {
                    store.next()
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Stop"), disabled: !isActivePlayback) {
                    store.stopPlayback()
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowSeparator(.hidden)
            // Play mode (acceptance fix ③+⑤): two boxes, the mode
            // is a playback state only — switching never rebuilds
            // the queue. Selected is the blue box, the other is the
            // semantic light box.
            HStack(spacing: 12) {
                modeBox(title: String(localized: "Sequential Play"), selected: store.queue.mode != "shuffle") {
                    store.setPlayMode("normal")
                }
                modeBox(title: String(localized: "Shuffle Play"), selected: store.queue.mode == "shuffle") {
                    store.setPlayMode("shuffle")
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowSeparator(.hidden)
            PianoBlockButton(kind: .danger, title: String(localized: "Clear Play Queue"), disabled: store.queue.entries.isEmpty) {
                clearAlert = AlertState(
                    title: String(localized: "Clear Play Queue"),
                    message: String(localized: "Clear the Play Queue?"),
                    actions: [
                        AlertState.Action(label: String(localized: "Cancel"), role: .cancel) {},
                        AlertState.Action(label: String(localized: "Clear Play Queue"), role: .destructive) {
                            store.clearQueue()
                        },
                    ])
            }
        }
    }

    private var isActivePlayback: Bool {
        store.player.state == "playing" || store.player.state == "paused"
    }

    private var transportTitle: String {
        switch store.player.state {
        case "playing": String(localized: "Pause")
        case "paused": String(localized: "Resume")
        default: String(localized: "Start Playing")
        }
    }

    private var gameDotColor: Color {
        switch store.player.state {
        case "playing": .green
        case "paused": .orange
        default: .gray
        }
    }

    private var gameStatusText: String {
        let player = store.player
        switch player.state {
        case "playing", "paused":
            let head = player.state == "playing"
                ? String(localized: "Playing in the Game")
                : String(localized: "Paused")
            return "\(head) · 《\(player.song)》 · \(String(format: String(localized: "Song %lld of %lld"), player.queueIndex, player.queueTotal))"
        default:
            return String(localized: "Not Playing")
        }
    }

    private var queueEntryValue: String {
        if isActivePlayback {
            return String(localized: "Now Playing")
        }
        return String(format: String(localized: "%lld Songs"), store.queue.entries.count)
    }

    /// One box of the play-mode pair: blue with white text when
    /// selected, a semantic filled box with a hairline border
    /// when not.
    private func modeBox(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? .white : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    selected ? Color.blue : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    if !selected {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PianoPressButtonStyle())
    }

    // MARK: - Speed (§2 item 15)

    private var speedSection: some View {
        Section("Speed") {
            // Three boxes, the play-mode pair's shape — NOT the
            // system's segmented Picker: inside this list the
            // segmented control redrew its labels ghosted and
            // offset whenever the selection changed (Grace's
            // 2026-12-08 screenshot: the Normal segment showed
            // its title three times, stacked). The boxes are the
            // app's own controls, so the whole class of glitch
            // goes away, and a custom speed simply leaves all
            // three unselected.
            HStack(spacing: 12) {
                speedBox(title: String(localized: "Slow 0.8×"), value: 0.8)
                speedBox(title: String(localized: "Normal Speed 1.0×"), value: 1.0)
                speedBox(title: String(localized: "Fast 1.25×"), value: 1.25)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowSeparator(.hidden)
            Stepper(value: speedBinding, in: 0.5 ... 2.0, step: 0.05) {
                Text(verbatim: "\(String(localized: "Custom Speed")) \(String(format: "%.2f", store.speed))×")
            }
            Text("Speed takes effect from the next song.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// One speed preset box: selected exactly when the current
    /// speed is that preset (the same equality the old segmented
    /// binding used — preset speeds are stored as these very
    /// literals).
    private func speedBox(title: String, value: Double) -> some View {
        modeBox(title: title, selected: store.speed == value) {
            store.setSpeed(value)
        }
    }

    private var speedBinding: Binding<Double> {
        Binding(get: { store.speed }, set: { store.setSpeed($0) })
    }

    // MARK: - Picture in picture (§2 item 16, remembered)

    private var pipSection: some View {
        Section("Picture in Picture") {
            Text("When you switch to the game, a small floating window keeps the song name, progress and next song in a corner of the screen.")
                .font(.subheadline)
            Toggle(isOn: $store.pipEnabled) {
                Text(verbatim: String(localized: "Picture in Picture"))
            }
            .disabled(!store.pipSupported)
        }
    }

    // MARK: - Anti-mistouch (§2 item 17, remembered)

    private var antiMistouchSection: some View {
        Section("Notification Anti-Mistouch") {
            Text("If a notification banner arrives or you leave the game while playing, playback pauses at once so nothing is tapped by mistake. The first time you start playing, you will be reminded to turn on Focus mode (once only).")
                .font(.subheadline)
            Toggle(isOn: Binding(get: { store.autoSwipe }, set: { store.setAutoSwipe($0) })) {
                Text(verbatim: String(localized: "Swipe the Banner Away and Resume"))
            }
        }
    }

    // MARK: - App log (Grace, 2026-12-07: one log for everything)

    /// View / export / clear for the app-wide log (AppLog). The
    /// summary line is data (how much evidence there is), not an
    /// explanation.
    private var logSection: some View {
        Section("Log") {
            Text(logSummary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                logText = AppLog.shared.text()
                logPresented = true
            } label: {
                Text("View Log")
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
            ShareLink(item: AppLog.shared.fileURL) {
                Text("Export Log")
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
            Button(role: .destructive) {
                AppLog.shared.clear()
                refreshLogSummary()
            } label: {
                Text("Clear Log")
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
        }
        .onAppear { refreshLogSummary() }
    }

    private func refreshLogSummary() {
        let stats = AppLog.shared.stats
        logSummary = String(
            format: String(localized: "%lld entries, %lld bytes"),
            stats.lines, stats.bytes)
    }

    // MARK: - Dot / tutorial entries (§2 items 19–22)

    private var entriesSection: some View {
        Section {
            NavigationLink(value: PianoPage.dot) {
                PianoEntryRow(glyph: "点", color: .orange, title: String(localized: "Assistive Dot"))
            }
            NavigationLink(value: PianoPage.tutorial) {
                PianoEntryRow(glyph: "教", color: .teal, title: String(localized: "Tutorial"))
            }
        }
    }
}
