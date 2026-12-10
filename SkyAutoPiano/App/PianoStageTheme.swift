import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Console （指挥台） design tokens — the v3 redesign direction
/// (Grace, 2026-12-10): warm paper in light mode, charcoal in
/// dark mode, amber accent. Both modes follow the system
/// appearance — nothing here pins a colour scheme. Visuals only;
/// no behaviour lives here.
enum StageTheme {
    #if os(iOS)
    /// A colour that resolves light in light mode and dark in
    /// dark mode, tracking the system appearance live.
    ///
    /// `nonisolated` is load-bearing, not style: the provider
    /// closure UIKit gets here runs on whatever thread resolves
    /// the colour — including SwiftUI's async renderer thread —
    /// and this module defaults to @MainActor isolation. A
    /// MainActor-isolated provider trips
    /// `_swift_task_checkIsolatedSwift` → `dispatch_assert_queue_fail`
    /// (EXC_BREAKPOINT/SIGTRAP) off the main thread, which is
    /// exactly the 2026-12-10 09:11:52 crash
    /// (Swipt-2026-12-10-091152.ips). The closure only reads its
    /// `traits` parameter and the captured plain tuples, so it is
    /// safe on any thread.
    nonisolated private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
    #else
    nonisolated private static func dynamic(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(red: light.0, green: light.1, blue: light.2)
    }
    #endif

    /// Screen background: warm paper #f7f4ec / charcoal #141210.
    static let background = dynamic(light: (0.969, 0.957, 0.925), dark: (0.078, 0.071, 0.063))
    /// Card fill: #fffdf7 / #221e1a.
    static let cardBackground = dynamic(light: (1.0, 0.992, 0.969), dark: (0.133, 0.118, 0.102))
    /// Hairline border: #e3dccb / #38322b.
    static let cardBorder = dynamic(light: (0.890, 0.863, 0.796), dark: (0.220, 0.196, 0.169))
    /// Unlit key fill: #efe9db / #2a251f.
    static let keyFill = dynamic(light: (0.937, 0.914, 0.859), dark: (0.165, 0.145, 0.122))
    /// Sheet fill: same as the card fill.
    static let sheetBackground = cardBackground
    /// Amber accent: #d97706 / #f59e0b. Dark enough in light mode
    /// and bright enough in dark mode to take white text.
    static let amber = dynamic(light: (0.851, 0.467, 0.024), dark: (0.961, 0.620, 0.043))
    /// OK green: #2e7d32 / #7dd87d.
    static let ok = dynamic(light: (0.180, 0.490, 0.196), dark: (0.490, 0.847, 0.490))
}

/// The Console backdrop: the warm paper / charcoal background,
/// flat, following the system appearance.
struct StageBackground: View {
    var body: some View {
        StageTheme.background
            .ignoresSafeArea()
    }
}

/// A Console card: rounded 18, hairline border. The building block
/// of every Console screen.
struct StageCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .background(
                StageTheme.cardBackground,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
            }
    }
}

/// The 15-key grid, lit amber in sync with the preview player.
/// `levels` is 1 while a key sounds, fading to 0.35 as afterglow.
/// The grid observes the lights object only — never the whole
/// preview store — so a light tick can't re-render a page
/// (build 14).
struct StageKeyGrid: View {
    @ObservedObject private var lights = PreviewStore.shared.lights

    var keyHeight: CGFloat = 56

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
            spacing: 8
        ) {
            ForEach(0 ..< 15, id: \.self) { key in
                let light = lights.levels.indices.contains(key) ? lights.levels[key] : 0
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            light > 0
                                ? StageTheme.amber.opacity(0.35 + 0.65 * light)
                                : StageTheme.keyFill
                        )
                        .shadow(
                            color: light >= 1 ? StageTheme.amber.opacity(0.8) : .clear,
                            radius: 8
                        )
                    Text(verbatim: "\(key + 1)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(light > 0 ? .white : .secondary)
                }
                .frame(height: keyHeight)
            }
        }
    }
}

/// The music-bar mini player (Console): a floating pill above the
/// tab bar while a song is previewing — play/pause, the song, a
/// 15-key mini grid lit in sync, and a 试听 tag. Tapping the pill
/// opens the full Player; the round button only toggles preview.
/// Preview only — it never drives in-game playback.
struct ConsoleMusicBar: View {
    @ObservedObject private var preview = PreviewStore.shared

    var body: some View {
        if let current = preview.current {
            // A-M10: the play/pause button used to sit INSIDE the
            // NavigationLink, so its tap also fired the link and
            // navigated to the Player. The button now rides as an
            // overlay on top of the link: taps on the round button
            // hit the button, taps anywhere else on the pill hit
            // the link. A clear spacer keeps the button's place in
            // the row's layout.
            NavigationLink(value: PianoPage.player) {
                HStack(spacing: 10) {
                    Color.clear
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: current.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        ConsoleMiniKeys()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String(localized: "Preview"))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(StageTheme.amber)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .overlay {
                            Capsule().strokeBorder(StageTheme.amber, lineWidth: 1)
                        }
                }
                .padding(12)
                .background(
                    StageTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
            .overlay(alignment: .leading) {
                Button {
                    preview.toggle()
                } label: {
                    Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(StageTheme.amber, in: Circle())
                }
                .buttonStyle(PianoPressButtonStyle(mode: .filled, pressedScale: 0.92))
                .padding(.leading, 12)
            }
        }
    }
}

/// 15 mini key cells for the music bar, lit amber in sync with the
/// preview player. Observes the lights object only (see
/// StageKeyGrid): a light tick must not re-render the bar's
/// parent page.
private struct ConsoleMiniKeys: View {
    @ObservedObject private var lights = PreviewStore.shared.lights

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0 ..< 15, id: \.self) { key in
                let light = lights.levels.indices.contains(key) ? lights.levels[key] : 0
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(light > 0 ? StageTheme.amber.opacity(0.35 + 0.65 * light) : StageTheme.keyFill)
                    .frame(maxWidth: .infinity)
                    .frame(height: 14)
            }
        }
    }
}

/// The speed boxes (Slow 0.8× / Normal 1.0× / Fast 1.25× /
/// Custom). Selected is amber with white text; unselected is a
/// card with a hairline border. Tapping Custom reveals the custom
/// stepper below; the stepper also shows whenever the current
/// speed is off-preset.
struct StageSpeedBoxes: View {
    @ObservedObject private var store = PianoStore.shared
    @State private var showCustom = false

    private var isCustom: Bool { ![0.8, 1.0, 1.25].contains(store.speed) }

    private var speedBinding: Binding<Double> {
        Binding(
            get: { store.speed },
            set: { store.setSpeed($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                speedBox(title: String(localized: "Slow 0.8×"), value: 0.8)
                speedBox(title: String(localized: "Normal Speed 1.0×"), value: 1.0)
                speedBox(title: String(localized: "Fast 1.25×"), value: 1.25)
                customBox
            }
            if isCustom || showCustom {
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
            }
        }
    }

    private func speedBox(title: String, value: Double) -> some View {
        let selected = store.speed == value
        return Button {
            showCustom = false
            speedBinding.wrappedValue = value
        } label: {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? .white : .primary)
                .background(
                    selected ? StageTheme.amber : StageTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Color.clear : StageTheme.cardBorder, lineWidth: 1)
                }
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.96))
    }

    private var customBox: some View {
        Button {
            showCustom.toggle()
        } label: {
            Text(verbatim: String(localized: "Custom"))
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(isCustom ? .white : .primary)
                .background(
                    isCustom ? StageTheme.amber : StageTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isCustom ? Color.clear : StageTheme.cardBorder, lineWidth: 1)
                }
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.96))
    }
}

/// Rows stagger in on first appearance: 30ms apart, a short spring,
/// capped at 12 rows so a long list doesn't keep delaying.
/// Reduce Motion drops the movement and keeps a quick fade.
struct StageRowStagger: ViewModifier {
    let index: Int
    let appeared: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared || reduceMotion ? 0 : 10)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.2)
                    : .spring(duration: 0.3, bounce: 0).delay(Double(min(index, 12)) * 0.03),
                value: appeared
            )
    }
}

/// Preview the queue song `offset` away from the song with `title`
/// (by name; the queue is unique by name). Used by the Player and the
/// music bar so "next" means the same thing in both places.
enum StagePreviewQueue {
    @MainActor
    static func entry(after title: String?, offset: Int) -> (index: Int, entry: PianoQueueEntry)? {
        let entries = PianoStore.shared.queue.entries
        guard !entries.isEmpty else { return nil }
        let current = title.flatMap { name in entries.firstIndex(where: { $0.name == name }) } ?? -1
        let target = current + offset
        guard entries.indices.contains(target) else { return nil }
        return (target, entries[target])
    }

    @MainActor
    static func preview(offset: Int) {
        guard let (index, entry) = entry(after: PreviewStore.shared.current?.title, offset: offset) else {
            return
        }
        PianoStore.shared.previewQueueEntry(at: index, previewID: entry.previewID)
    }
}

/// A static 15-key grid: found keys lit amber, missing keys dashed,
/// the rest neutral. Used by the Calibration and Recognition screens.
struct StageKeyStateGrid: View {
    let found: Set<Int>
    let missing: Set<Int>

    var keyHeight: CGFloat = 56

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
            spacing: 8
        ) {
            ForEach(1 ... 15, id: \.self) { key in
                ZStack {
                    if found.contains(key) {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(StageTheme.amber)
                            .shadow(color: StageTheme.amber.opacity(0.6), radius: 8)
                    } else if missing.contains(key) {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                            .foregroundStyle(.secondary)
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(StageTheme.keyFill)
                    }
                    Text(verbatim: "\(key)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(found.contains(key) ? .white : .secondary)
                }
                .frame(height: keyHeight)
            }
        }
    }
}

/// The top line of a queue row, shared by the Queue page and the
/// Player: number, name + meta, a Now Playing capsule, and the
/// preview button. Rows are display-only — no tap-to-play anywhere.
/// `isPreviewCurrent` / `isPreviewPlaying` arrive as plain values
/// from the parent (see PianoPreviewButton): the button never
/// observes the store, so a progress tick can't re-render every
/// queue row (build 13).
struct StageQueueEntryTopRow: View {
    let index: Int
    let entry: PianoQueueEntry
    let isCurrent: Bool
    let isPreviewCurrent: Bool
    let isPreviewPlaying: Bool

    @ObservedObject private var store = PianoStore.shared

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.name)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                Text(verbatim: entry.meta)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isCurrent {
                Text(String(localized: "Now Playing"))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(StageTheme.ok)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(StageTheme.ok.opacity(0.18), in: Capsule())
            }
            PianoPreviewButton(source: .queue(entry.previewID), isCurrent: isPreviewCurrent, isPlaying: isPreviewPlaying) {
                store.previewQueueEntry(at: index, previewID: entry.previewID)
            }
        }
        // The row is also used inside ScrollView Buttons, where a
        // bare Text would take the accent colour — pin the name to
        // primary here so it reads the same everywhere.
        .foregroundStyle(.primary)
    }
}
