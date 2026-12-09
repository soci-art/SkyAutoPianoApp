import Perception
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Stage destinations. The Library is one page now (built-in / hot /
/// mine switch inside it); the Player and the Calibration page are
/// new Stage screens.
enum PianoPage: Hashable {
    case library
    case queue
    case dot
    case tutorial
    case player
    case calibration
}

/// A full-width block button (acceptance fix ⑤): a real Button so
/// the press is real. Kinds: primary = white on the Stage (black
/// text), secondary = dark card, danger = red text on a dark card.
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
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(foreground)
                .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    if kind == .secondary || kind == .danger {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(PianoPressButtonStyle(mode: kind == .primary ? .filled : .plain, pressedScale: 0.96))
        .disabled(disabled)
    }

    private var foreground: Color {
        switch kind {
        case .primary: .black
        case .secondary: .primary
        case .danger: .red
        }
    }

    private var background: Color {
        switch kind {
        case .primary: .white
        case .secondary, .danger: StageTheme.cardBackground
        }
    }
}

/// A ButtonStyle that dims the label on press. The luminance delta
/// is the feedback (acceptance fix ⑥): filled buttons brighten
/// (+0.06) and the white primary darkens slightly (−0.06) so the
/// press reads on both light and dark fills. Plain buttons dim to
/// 0.45 opacity.
struct PianoBlockButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The press feedback for every button in the app (Apple UI Craft):
/// Button + ButtonStyle with `configuration.isPressed` the only
/// signal — never a custom gesture on a button (build 6's
/// zero-distance drag claimed the touch, broke taps and List
/// scrolling). Visual only, no vibration. Asymmetric springs: the
/// press lands fast (0.14s, no bounce), the release pops back
/// (0.30s, bounce 0.28) — the release pop is what makes a tap
/// visible. Reduce Motion drops the scale and keeps the luminance
/// change.
struct PianoPressButtonStyle: ButtonStyle {
    enum Mode {
        case filled
        case plain
    }

    var mode: Mode = .filled
    var pressedScale: CGFloat = 0.96

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        PianoPressBody(
            configuration: configuration,
            mode: mode,
            pressedScale: pressedScale,
            reduceMotion: reduceMotion
        )
    }
}

private struct PianoPressBody: View {
    let configuration: ButtonStyle.Configuration
    let mode: PianoPressButtonStyle.Mode
    let pressedScale: CGFloat
    let reduceMotion: Bool

    var body: some View {
        configuration.label
            .scaleEffect(scale)
            .brightness(brightness)
            .opacity(mode == .plain && configuration.isPressed ? 0.45 : 1)
            .animation(animation, value: configuration.isPressed)
    }

    private var scale: CGFloat {
        if reduceMotion { return 1 }
        return configuration.isPressed ? pressedScale : 1
    }

    private var brightness: Double {
        switch mode {
        case .filled: configuration.isPressed ? -0.06 : 0
        case .plain: 0
        }
    }

    private var animation: Animation {
        if reduceMotion {
            return .easeOut(duration: 0.12)
        }
        return configuration.isPressed
            ? .spring(duration: 0.14, bounce: 0)
            : .spring(duration: 0.3, bounce: 0.28)
    }
}

/// One navigation row: a coloured glyph tile, a title, an optional
/// value, and the system chevron (the NavigationLink adds it —
//  drawing both stacked them into a double arrow, fix ⑦).
struct PianoEntryRow: View {
    let glyph: String
    let color: Color
    let title: String
    var value: String?

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: glyph)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(color, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(verbatim: title)
                .font(.body)
            Spacer()
            if let value {
                Text(verbatim: value)
                    .foregroundStyle(.secondary)
            }
            // No hand-drawn chevron: the NavigationLink wrapping
            // this row adds the system one (acceptance fix ⑦ —
            // drawing both stacked them into a double arrow).
        }
        // The row is also used inside ScrollView NavigationLinks,
        // where a bare Text would take the accent colour — pin the
        // title to primary here so it reads the same everywhere.
        .foregroundStyle(.primary)
    }
}

/// The native piano home, Stage direction: a dark stage with the
/// 15-key grid as the hero, the conductor strip under it, the queue
/// as a bottom sheet you pull up, and the remaining sections as
/// dark cards below the sheet. No service switch, no version line,
/// no refresh button. The PiP switch and the anti-mistouch switch
/// moved to Settings (where the Stage mockup puts them).
@available(iOS 17.4, *)
struct PianoRootView: View {
    @ObservedObject private var store = PianoStore.shared
    @ObservedObject private var preview = PreviewStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var fileImporterPresented = false
    @State private var logPresented = false
    @State private var logText = ""
    @State private var logSummary = ""
    @State private var queueSheetExpanded = false
    @State private var appeared = false
    @State private var clearQueueAlert: AlertState?

    var body: some View {
        NavigationStackCompat {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if store.serviceFailed {
                        StageCard {
                            Label(
                                String(localized: "The piano service ran into a problem. Restarting the app may fix it."),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                        }
                    }
                    stageHeader
                    stageHero
                    queueSheet
                    calibrationCard
                    importCard
                    libraryCard
                    entriesCard
                    // Breathing room so the floating tab bar never
                    // covers the last card.
                    Color.clear.frame(height: 60)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .modifier(StageRowStagger(index: 0, appeared: appeared))
            }
            .background(StageBackground())
            .toolbar(.hidden, for: .navigationBar)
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
                    .background(StageBackground())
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
                case .library: PianoLibraryView()
                case .queue: PianoQueueListView()
                case .dot: PianoDotView()
                case .tutorial: PianoTutorialView()
                case .player: PianoPlayerView()
                case .calibration: PianoCalibrationView()
                }
            }
        }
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
        .onAppear {
            appeared = true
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

    // MARK: - Stage header: state title + connection pills

    private var stageHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: stageTitle)
                .font(.largeTitle.weight(.bold))
                .id(stageTitle)
                .transition(.opacity)
                .animation(.easeOut(duration: 0.2), value: stageTitle)
            HStack(spacing: 8) {
                WithPerceptionTracking {
                    let device = Platform.shared.device
                    connectionPill(
                        dot: vpnColor(device.tunnelFound),
                        label: "LocalDevVPN · \(vpnText(device.tunnelFound))"
                    )
                }
                WithPerceptionTracking {
                    let pairing = PairingStore.shared
                    connectionPill(
                        dot: pairing.isPaired ? Color.green : Color.orange,
                        label: pairingText(pairing)
                    )
                }
            }
        }
    }

    private var stageTitle: String {
        switch store.player.state {
        case "playing": String(localized: "Playing Now")
        case "paused": String(localized: "Paused")
        default: "SkyAutoPiano"
        }
    }

    private func connectionPill(dot: Color, label: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(verbatim: label)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    // MARK: - Stage hero: key grid, conductor, speed

    private var stageHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            StageKeyGrid(keyHeight: 56)
            StageConductor(kind: .game)
            StageSpeedBoxes()
            HStack(spacing: 8) {
                Stepper(value: speedBinding, in: 0.5 ... 2.0, step: 0.05) {
                    Text(verbatim: "\(String(localized: "Custom Speed")) \(String(format: "%.2f", store.speed))×")
                        .font(.subheadline)
                }
                Spacer()
                Text("Speed takes effect from the next song.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if preview.current == nil {
                Text("Tap the preview button beside a song in the library to preview it here.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var speedBinding: Binding<Double> {
        Binding(get: { store.speed }, set: { store.setSpeed($0) })
    }

    // MARK: - Queue sheet: pull it up, log at the bottom

    private var queueSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            // The grabber: tap toggles, a vertical flick expands
            // or collapses with an Apple spring. The drag is
            // high-priority so it wins over the outer scroll.
            HStack {
                Spacer()
                Capsule()
                    .fill(Color.white.opacity(0.3))
                    .frame(width: 40, height: 5)
                Spacer()
            }
            .frame(height: 28)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .onEnded { value in
                        let predicted = value.predictedEndTranslation.height
                        if predicted < -60 || value.translation.height < -40 {
                            queueSheetExpanded = true
                        } else if predicted > 60 || value.translation.height > 40 {
                            queueSheetExpanded = false
                        }
                    }
            )
            .onTapGesture { queueSheetExpanded.toggle() }

            HStack(spacing: 8) {
                Text("播放列表")
                    .font(.title2.weight(.bold))
                Text(verbatim: "\(store.queue.entries.count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                NavigationLink(value: PianoPage.queue) {
                    Text(verbatim: queueSheetHint)
                        .font(.subheadline)
                        .foregroundStyle(StageTheme.amber)
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }

            let entries = store.queue.entries
            if entries.isEmpty {
                Text("The play queue is empty — add a few songs from the library.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                let shown = queueSheetExpanded ? entries : Array(entries.prefix(3))
                ForEach(Array(shown.enumerated()), id: \.offset) { index, entry in
                    StageQueueEntryTopRow(
                        index: index,
                        entry: entry,
                        isCurrent: isCurrentQueueIndex(index)
                    )
                    .transition(.opacity)
                }
                if !queueSheetExpanded, entries.count > 3 {
                    Text(String(format: String(localized: "%lld more — pull up to see all"), entries.count - 3))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            // Clearing lives on Home only (acceptance fix ⑰,
            // 2026-12-06): the queue page must not carry it.
            PianoBlockButton(kind: .danger, title: String(localized: "Clear Play Queue"), disabled: store.queue.entries.isEmpty) {
                clearQueueAlert = AlertState(
                    title: String(localized: "Clear Play Queue"),
                    message: String(localized: "Clear the Play Queue?"),
                    actions: [
                        AlertState.Action(label: String(localized: "Cancel"), role: .cancel) {},
                        AlertState.Action(label: String(localized: "Clear Play Queue"), role: .destructive) {
                            store.clearQueue()
                        },
                    ])
            }

            Divider().background(StageTheme.cardBorder)
            logSectionContent
        }
        .padding(16)
        .background(
            StageTheme.sheetBackground,
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .animation(.spring(duration: 0.3, bounce: 0.2), value: queueSheetExpanded)
        .alert($clearQueueAlert)
    }

    private var queueSheetHint: String {
        queueSheetExpanded ? String(localized: "All ›") : String(localized: "Pull up to see all ›")
    }

    private func isCurrentQueueIndex(_ index: Int) -> Bool {
        (store.player.state == "playing" || store.player.state == "paused")
            && store.player.queueIndex == index + 1
    }

    // MARK: - App log (Grace, 2026-12-07: one log for everything)

    /// View / export / clear for the app-wide log (AppLog), at the
    /// bottom of the queue sheet. The summary line is data (how
    /// much evidence there is), not an explanation.
    private var logSectionContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("日志")
                    .font(.headline)
                Text(verbatim: logSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            HStack(spacing: 12) {
                PianoBlockButton(kind: .secondary, title: String(localized: "View Log")) {
                    logText = AppLog.shared.text()
                    logPresented = true
                }
                ShareLink(item: AppLog.shared.fileURL) {
                    Text("Export Log")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(.primary)
                        .background(
                            StageTheme.cardBackground,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
                        }
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.96))
                PianoBlockButton(kind: .secondary, title: String(localized: "Clear Log")) {
                    AppLog.shared.clear()
                    refreshLogSummary()
                }
            }
        }
        .onAppear { refreshLogSummary() }
    }

    private func refreshLogSummary() {
        let stats = AppLog.shared.stats
        logSummary = String(
            format: String(localized: "%lld entries, %lld bytes"),
            stats.lines, stats.bytes)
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

    private var calibrationCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Circle().fill(calCompleteness == .complete ? Color.green : Color.orange).frame(width: 10, height: 10)
                    Text("Calibration Status")
                        .font(.headline)
                    Spacer()
                    Text(verbatim: calStatusText)
                        .font(.subheadline)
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
                NavigationLink(value: PianoPage.calibration) {
                    PianoEntryRow(glyph: "校", color: .purple, title: String(localized: "View Calibration Details"))
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }
        }
    }

    private var recognizeSheet: some View {
        NavigationStackCompat {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // The actions sit at the top (acceptance fix ⑳):
                    // the save / discard choices are the first thing
                    // on the page, the result text reads below them.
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

    // MARK: - Import (§2 items 7–8)

    private var importCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Import Sheets")
                    .font(.headline)
                PianoBlockButton(kind: .primary, title: String(localized: "Import from Clipboard (Sky Studio JSON)"), disabled: store.isBusy) {
                    store.importFromClipboard()
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Import from a Local File"), disabled: store.isBusy) {
                    fileImporterPresented = true
                }
            }
        }
    }

    // MARK: - Library entries (§2 items 9–11, 14)

    private var libraryCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Library")
                    .font(.headline)
                NavigationLink(value: PianoPage.library) {
                    PianoEntryRow(
                        glyph: "库", color: .blue, title: String(localized: "Song Library"),
                        value: preview.library.isEmpty ? nil : String(format: String(localized: "%lld Songs"), preview.library.count))
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }
        }
    }

    // MARK: - Dot / tutorial entries (§2 items 19–22)

    private var entriesCard: some View {
        StageCard {
            VStack(alignment: .leading, spacing: 12) {
                NavigationLink(value: PianoPage.dot) {
                    PianoEntryRow(glyph: "点", color: .orange, title: String(localized: "Assistive Dot"))
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
                NavigationLink(value: PianoPage.tutorial) {
                    PianoEntryRow(glyph: "教", color: .teal, title: String(localized: "Tutorial"))
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
            }
        }
    }

    // MARK: - Connection (§2 item 27: status only, no buttons)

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
}

/// The Calibration page (Stage): the saved key grid as the hero,
/// the saved coordinates below it, and re-recognize / verify.
/// Saving happens in the recognition sheet — the sheet is where
/// the new positions are reviewed before they are kept.
@available(iOS 17.4, *)
struct PianoCalibrationView: View {
    @ObservedObject private var store = PianoStore.shared

    private var foundSet: Set<Int> {
        Set(store.calFile?.foundKeys ?? [])
    }

    private var missingSet: Set<Int> {
        guard store.calFile?.foundKeys != nil else { return [] }
        return Set(store.calMissing)
    }

    private var statusText: String {
        guard store.calibrated else { return String(localized: "Not Recognized (Default Positions in Use)") }
        guard let found = store.calFound else { return String(localized: "Saved · Completeness Not Verified") }
        if found >= 15 { return String(format: String(localized: "Recognized · %@"), store.calText) }
        return String(format: String(localized: "Incomplete · %lld Keys Missing"), store.calMissing.count)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StageKeyStateGrid(found: foundSet, missing: missingSet)
                StageCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("校准状态")
                                .font(.headline)
                            Spacer()
                            Text(verbatim: statusText)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let file = store.calFile {
                            HStack(spacing: 12) {
                                coordBox(label: "X0", value: Int(file.x0.rounded()))
                                coordBox(label: "Y0", value: Int(file.y0.rounded()))
                                coordBox(label: "DX", value: Int(file.dx.rounded()))
                                coordBox(label: "DY", value: Int(file.dy.rounded()))
                            }
                        } else {
                            Text("Recognize once before playing for the first time.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        if !missingSet.isEmpty {
                            Text(
                                verbatim: String(
                                    format: String(localized: "Not Recognized: Keys %@"),
                                    missingSet.sorted().map(String.init).joined(separator: "、")
                                )
                            )
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
                PianoBlockButton(kind: .primary, title: String(localized: "Recognize Key Positions"), disabled: store.isBusy) {
                    store.recognize()
                }
                // Verification is the same recognition pass: the
                // engine test-taps keys 1 → 15 and reports which
                // it truly measured, so re-running it is the
                // verify step. Saving happens in the result sheet.
                PianoBlockButton(kind: .secondary, title: String(localized: "Verify"), disabled: store.isBusy) {
                    store.recognize()
                }
                // Breathing room so the floating tab bar never
                // covers the last button.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("键位校准")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func coordBox(label: String, value: Int) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: label)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            Text(verbatim: "\(value)")
                .font(.title3.weight(.bold))
                .foregroundStyle(StageTheme.amber)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(StageTheme.keyFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
