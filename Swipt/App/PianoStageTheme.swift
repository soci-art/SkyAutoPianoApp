import SwiftUI

/// Stage （演奏台） design tokens — the approved redesign direction:
/// deep navy-to-black stage, amber key-light, white primary buttons,
/// dark cards with hairline borders. Visuals only; no behaviour lives here.
enum StageTheme {
    static let navy = Color(red: 0.078, green: 0.078, blue: 0.157) // #141428
    static let cardBackground = Color(red: 0.086, green: 0.086, blue: 0.102) // #16161a
    static let cardBorder = Color(red: 0.149, green: 0.149, blue: 0.165) // #26262a
    static let keyFill = Color(red: 0.11, green: 0.11, blue: 0.118) // #1c1c1e
    static let sheetBackground = Color(red: 0.11, green: 0.11, blue: 0.118) // #1c1c1e
    static let amber = Color(red: 1.0, green: 0.843, blue: 0.039) // #ffd60a
}

/// The dark stage backdrop: deep navy at the top melting into black.
struct StageBackground: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: StageTheme.navy, location: 0),
                .init(color: .black, location: 0.46),
                .init(color: .black, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

/// A dark card: rounded 24, hairline border. The building block of every
/// Stage screen.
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
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
            }
    }
}

/// The 15-key grid, lit amber in sync with the preview player.
/// `keyLights` is 1 while a key sounds, fading to 0.35 as afterglow.
struct StageKeyGrid: View {
    @ObservedObject private var preview = PreviewStore.shared

    var keyHeight: CGFloat = 56

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
            spacing: 8
        ) {
            ForEach(0 ..< 15, id: \.self) { key in
                let light = preview.keyLights.indices.contains(key) ? preview.keyLights[key] : 0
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
                        .foregroundStyle(light > 0 ? .black : .secondary)
                }
                .frame(height: keyHeight)
            }
        }
    }
}

/// The conductor strip: one big white transport button, the song in the
/// middle (crossfades on change), next/stop on the right. Two kinds:
/// `.game` drives in-game playback, `.preview` drives the trial player.
struct StageConductor: View {
    enum Kind {
        case game
        case preview
    }

    let kind: Kind

    @ObservedObject private var store = PianoStore.shared
    @ObservedObject private var preview = PreviewStore.shared

    private var gameTitle: String {
        store.player.song.isEmpty ? String(localized: "Not Playing") : store.player.song
    }

    private var gameLine: String {
        if store.player.song.isEmpty {
            return String(localized: "Tap start to play in the game")
        }
        return String(
            localized: "Speed \(store.player.speed.formatted(.number.precision(.fractionLength(1))))× · Song \(store.player.queueIndex) of \(store.player.queueTotal)"
        )
    }

    private var previewLine: String {
        guard let current = preview.current else { return "" }
        let seconds = current.durationMs / 1000
        let duration = current.durationMs > 0
            ? "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
            : ""
        if current.author.isEmpty {
            return duration
        }
        return duration.isEmpty ? current.author : "\(current.author) · \(duration)"
    }

    var body: some View {
        HStack(spacing: 12) {
            bigButton
            middle
            switch kind {
            case .game:
                gameControls
            case .preview:
                previewControls
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var bigButton: some View {
        switch kind {
        case .game:
            // player.state is a plain String ("playing" /
            // "paused" / ...), not an enum.
            let playing = store.player.state == "playing"
            Button {
                store.playOrPauseResume()
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white, in: Circle())
            }
            .buttonStyle(PianoPressButtonStyle(mode: .filled, pressedScale: 0.92))
        case .preview:
            Button {
                preview.toggle()
            } label: {
                Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white, in: Circle())
            }
            .buttonStyle(PianoPressButtonStyle(mode: .filled, pressedScale: 0.92))
            .disabled(preview.current == nil)
        }
    }

    @ViewBuilder
    private var middle: some View {
        switch kind {
        case .game:
            NavigationLink(value: PianoPage.player) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: gameTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .id(gameTitle)
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: gameTitle)
                    Text(verbatim: gameLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
        case .preview:
            NavigationLink(value: PianoPage.player) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preview.current?.title ?? String(localized: "Not Playing"))
                        .font(.headline)
                        .lineLimit(1)
                        .id(preview.current?.title ?? "")
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: preview.current?.title ?? "")
                    if !previewLine.isEmpty {
                        Text(verbatim: previewLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(.primary)
            }
            .buttonStyle(PianoPressButtonStyle(mode: .plain))
        }
    }

    @ViewBuilder
    private var gameControls: some View {
        // The same "active playback" rule the old Home used:
        // playing or paused.
        let active = store.player.state == "playing" || store.player.state == "paused"
        Button {
            store.next()
        } label: {
            Image(systemName: "forward.fill")
                .font(.title3.weight(.bold))
                .foregroundStyle(StageTheme.amber)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.92))
        .disabled(!active)

        Button {
            store.stopPlayback()
        } label: {
            Image(systemName: "stop.fill")
                .font(.body.weight(.bold))
                .foregroundStyle(.red)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.92))
        .disabled(!active)
    }

    @ViewBuilder
    private var previewControls: some View {
        Button {
            StagePreviewQueue.preview(offset: 1)
        } label: {
            Image(systemName: "forward.fill")
                .font(.title3.weight(.bold))
                .foregroundStyle(StageTheme.amber)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.92))
        .disabled(StagePreviewQueue.entry(after: preview.current?.title, offset: 1) == nil)
    }
}

/// The three speed preset boxes (Slow 0.8× / Normal 1.0× / Fast 1.25×).
/// Selected is amber with black text; unselected is a dark card.
struct StageSpeedBoxes: View {
    @ObservedObject private var store = PianoStore.shared

    private var speedBinding: Binding<Double> {
        Binding(
            get: { store.speed },
            set: { store.setSpeed($0) }
        )
    }

    var body: some View {
        HStack(spacing: 12) {
            speedBox(title: String(localized: "Slow 0.8×"), value: 0.8)
            speedBox(title: String(localized: "Normal Speed 1.0×"), value: 1.0)
            speedBox(title: String(localized: "Fast 1.25×"), value: 1.25)
        }
    }

    private func speedBox(title: String, value: Double) -> some View {
        let selected = store.speed == value
        return Button {
            speedBinding.wrappedValue = value
        } label: {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? .black : .primary)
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
/// Library conductor so "next" means the same thing in both places.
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
                        .foregroundStyle(found.contains(key) ? .black : .secondary)
                }
                .frame(height: keyHeight)
            }
        }
    }
}

/// The top line of a queue row, shared by the Home sheet and the Queue
/// page: number, name + meta, a Now Playing capsule, and the preview
/// button. Rows are display-only — no tap-to-play anywhere.
struct StageQueueEntryTopRow: View {
    let index: Int
    let entry: PianoQueueEntry
    let isCurrent: Bool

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
                Text("Now Playing")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.22), in: Capsule())
            }
            PianoPreviewButton(source: .queue(entry.previewID)) {
                store.previewQueueEntry(at: index, previewID: entry.previewID)
            }
        }
        // The row is also used inside ScrollView Buttons, where a
        // bare Text would take the accent colour — pin the name to
        // primary here so it reads the same everywhere.
        .foregroundStyle(.primary)
    }
}
