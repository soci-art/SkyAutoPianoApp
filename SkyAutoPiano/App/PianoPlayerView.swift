import SwiftUI

/// The Player (Stage): the conductor strip expanded — big song
/// title, big key grid, progress bar, prev / play / next, speed
/// boxes, and the next song in the queue. Preview only; the game
/// transport lives in the conductor on Home.
@available(iOS 17.4, *)
struct PianoPlayerView: View {
    @ObservedObject private var preview = PreviewStore.shared

    private var subtitle: String {
        guard let song = preview.current else { return "" }
        var parts: [String] = []
        if !song.author.isEmpty { parts.append(song.author) }
        if song.noteCount > 0 { parts.append("\(song.noteCount) 音") }
        parts.append(pianoTimeText(song.durationMs))
        return parts.joined(separator: " · ")
    }

    private var nextEntry: (index: Int, entry: PianoQueueEntry)? {
        StagePreviewQueue.entry(after: preview.current?.title, offset: 1)
    }

    private var prevEntry: (index: Int, entry: PianoQueueEntry)? {
        StagePreviewQueue.entry(after: preview.current?.title, offset: -1)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: preview.current?.title ?? String(localized: "Not Playing"))
                        .font(.largeTitle.weight(.bold))
                        .lineLimit(2)
                        .id(preview.current?.title ?? "")
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.2), value: preview.current?.title ?? "")
                    if !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                StageKeyGrid(keyHeight: 64)

                PianoPlayerProgressBar()

                HStack(spacing: 24) {
                    Spacer()
                    Button {
                        StagePreviewQueue.preview(offset: -1)
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(StageTheme.amber)
                            .frame(width: 56, height: 56)
                    }
                    .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.92))
                    .disabled(prevEntry == nil)

                    Button {
                        preview.toggle()
                    } label: {
                        Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 76, height: 76)
                            .background(StageTheme.amber, in: Circle())
                    }
                    .buttonStyle(PianoPressButtonStyle(mode: .filled, pressedScale: 0.95))
                    .disabled(preview.current == nil)

                    Button {
                        StagePreviewQueue.preview(offset: 1)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(StageTheme.amber)
                            .frame(width: 56, height: 56)
                    }
                    .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.92))
                    .disabled(nextEntry == nil)
                    Spacer()
                }

                StageSpeedBoxes()

                if let next = nextEntry {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("接下来")
                            .font(.headline)
                        // A-L1: this row used to be a Button wrapping
                        // StageQueueEntryTopRow, which itself holds
                        // a PianoPreviewButton — tapping the round
                        // button while previewing fired BOTH the
                        // pause (toggle) and the outer preview
                        // (restart from the top). The outer Button
                        // is gone: the row is display-only like the
                        // queue page's rows, and only the round
                        // button inside is tappable.
                        StageQueueEntryTopRow(
                            index: next.index,
                            entry: next.entry,
                            isCurrent: false,
                            isPreviewCurrent: preview.current?.source == .queue(next.entry.previewID),
                            isPreviewPlaying: preview.isPlaying && preview.current?.source == .queue(next.entry.previewID)
                        )
                        .contentShape(Rectangle())
                    }
                }

                // Breathing room so the floating tab bar never
                // covers the last row.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("正在试听")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The Player's progress bar, on its own (build 15): it is the
/// only view that reads the preview position, so it observes the
/// progress object directly — a 5 Hz publish re-runs this small
/// bar and nothing else, instead of the whole Player page.
private struct PianoPlayerProgressBar: View {
    @ObservedObject private var preview = PreviewStore.shared
    @ObservedObject private var progress = PreviewStore.shared.progress

    var body: some View {
        let duration = max(1, preview.current?.durationMs ?? 0)
        let fraction = min(1, max(0, progress.positionMs / Double(duration)))
        return VStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(StageTheme.keyFill)
                    Capsule().fill(StageTheme.amber)
                        .frame(width: proxy.size.width * fraction)
                }
            }
            .frame(height: 5)
            HStack {
                Text(verbatim: pianoTimeText(Int(progress.positionMs)))
                Spacer()
                Text(verbatim: pianoTimeText(preview.current?.durationMs ?? 0))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

private func pianoTimeText(_ ms: Int) -> String {
    let total = max(0, ms / 1000)
    return "\(total / 60):\(String(format: "%02d", total % 60))"
}
