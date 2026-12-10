import Perception
import SwiftUI
import UIKit

/// Console destinations. The Library is one page (built-in / hot /
/// mine switch inside it); the Player and the Calibration page are
/// Console screens.
enum PianoPage: Hashable {
    case library
    case queue
    case dot
    case tutorial
    case player
    case calibration
}

/// Registers the Console page destinations on the enclosing
/// NavigationStack — each tab owns its own stack, so each tab root
/// that can push a page applies this.
extension View {
    func pianoPageDestinations() -> some View {
        navigationDestination(for: PianoPage.self) { page in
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
}

/// A full-width block button (acceptance fix ⑤): a real Button so
/// the press is real. Kinds: primary = amber fill, white text;
/// secondary = card fill, hairline border; danger = red text, red
/// border; ghost = amber text, amber border.
struct PianoBlockButton: View {
    enum Kind {
        case primary
        case secondary
        case danger
        case ghost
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
                    if let border = borderColor {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(border, lineWidth: 1)
                    }
                }
        }
        .buttonStyle(PianoPressButtonStyle(mode: kind == .primary ? .filled : .plain, pressedScale: 0.96))
        .disabled(disabled)
    }

    private var foreground: Color {
        switch kind {
        case .primary: .white
        case .secondary: .primary
        case .danger: .red
        case .ghost: StageTheme.amber
        }
    }

    private var background: Color {
        switch kind {
        case .primary: StageTheme.amber
        case .secondary: StageTheme.cardBackground
        case .danger, .ghost: .clear
        }
    }

    private var borderColor: Color? {
        switch kind {
        case .primary: nil
        case .secondary: StageTheme.cardBorder
        case .danger: .red
        case .ghost: StageTheme.amber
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
//  drawing both stacked them into a double arrow, fix ⑦). The
/// whole frame is the tap area (build 12 whole-row rule).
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
        .contentShape(Rectangle())
        // The row is also used inside ScrollView NavigationLinks,
        // where a bare Text would take the accent colour — pin the
        // title to primary here so it reads the same everywhere.
        .foregroundStyle(.primary)
    }
}

/// The Console Play page (v3, build 12): status capsules, a
/// read-only now-playing card, the 15-key grid, speed boxes, and
/// the Enter the Game button. The button jumps to the game and
/// does NOT start playback — only the dot's start/pause gesture
/// starts playback. The queue is its own tab now (alphabetical, no
/// shuffle); the log, calibration, import and library live on
/// their own pages; Clear Play Queue is gone entirely (build 12).
/// No service switch, no version line, no refresh button.
@available(iOS 17.4, *)
struct PianoRootView: View {
    @ObservedObject private var store = PianoStore.shared
    @ObservedObject private var preview = PreviewStore.shared
    @State private var appeared = false

    var body: some View {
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
                playHeader
                nowPlayingCard
                StageKeyGrid(keyHeight: 56)
                StageSpeedBoxes()
                PianoBlockButton(kind: .primary, title: String(localized: "Enter the Game")) {
                    store.enterGame()
                }
                // Breathing room so the floating tab bar never
                // covers the last row.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .modifier(StageRowStagger(index: 0, appeared: appeared))
        }
        .background(StageBackground())
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) {
            if preview.current != nil {
                ConsoleMusicBar()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .pianoPageDestinations()
        .onAppear { appeared = true }
    }

    // MARK: - Play header: title + connection pills

    private var playHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("演奏")
                .font(.largeTitle.weight(.bold))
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

    private func connectionPill(dot: Color, label: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(verbatim: label)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(StageTheme.cardBackground, in: Capsule())
        .overlay {
            Capsule().strokeBorder(StageTheme.cardBorder, lineWidth: 1)
        }
    }

    // MARK: - Now-playing card: status only, no transport

    /// The current song, its progress and the next song, read live
    /// from the same snapshot the PiP page uses. Read-only: this
    /// card never starts, pauses or skips anything.
    private var nowPlayingCard: some View {
        let snap = store.nowPlayingSnapshot()
        return StageCard {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: snap.title)
                    .font(.headline)
                    .lineLimit(1)
                if !snap.meta.isEmpty {
                    Text(verbatim: snap.meta)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if snap.durationMs > 0, let position = snap.positionMs {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(StageTheme.keyFill)
                            Capsule().fill(StageTheme.amber)
                                .frame(width: proxy.size.width * CGFloat(snap.fraction ?? 0))
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text(verbatim: (snap.state == "paused" ? "\(String(localized: "Paused")) · " : "") + timeText(position))
                        Spacer()
                        Text(verbatim: timeText(snap.durationMs))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if snap.state == "idle" && store.queue.entries.isEmpty {
                    Text("The play queue is empty — add a few songs from the library.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(verbatim: snap.state == "paused"
                        ? String(localized: "Paused")
                        : snap.state == "playing"
                        ? String(localized: "Playing Now")
                        : String(localized: "Not Playing"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func timeText(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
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
}

/// The Calibration page (Console): the saved key grid as the hero,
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
