import SwiftUI

/// The Picture in Picture page (Console): the switch, and the live
/// card the floating window shows — the song, its progress and the
/// next song, refreshed by the store's polling. The card stays dark
/// even in light mode: it is the video frame, not a page card.
@available(iOS 17.4, *)
struct PianoPiPView: View {
    @ObservedObject private var store = PianoStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StageCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("画中画")
                                .font(.headline)
                            Text("开启后，切到游戏里，角落的小窗实时显示歌名、进度和下一首；没在播放就显示「未在播放」。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle(isOn: $store.pipEnabled) {
                            Text(verbatim: String(localized: "Picture in Picture"))
                        }
                        .labelsHidden()
                        .disabled(!store.pipSupported)
                    }
                }
                liveCard
                // Breathing room so the floating tab bar never
                // covers the last card.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("画中画")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var liveCard: some View {
        let snap = store.nowPlayingSnapshot()
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: snap.title)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
            if snap.durationMs > 0, let position = snap.positionMs {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color(red: 0.961, green: 0.620, blue: 0.043))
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
                .foregroundStyle(.white.opacity(0.7))
            } else {
                Text(verbatim: snap.state == "paused"
                    ? String(localized: "Paused")
                    : snap.state == "playing"
                    ? String(localized: "Playing Now")
                    : String(localized: "Not Playing"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
            }
            if let next = snap.nextName {
                Text(verbatim: "\(String(localized: "Next Song"))：\(next)")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(red: 0.11, green: 0.11, blue: 0.12),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }

    private func timeText(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// The Log page (Console): the app-wide log, reached from Settings.
/// The summary line is data (how much evidence there is), not an
/// explanation.
@available(iOS 17.4, *)
struct PianoLogView: View {
    @State private var logText = ""
    @State private var logSummary = ""

    var body: some View {
        // The two actions are pinned at the top, outside the
        // ScrollView: they used to sit after the log text inside
        // it, so a long log pushed them down out of reach (Grace,
        // 2026-12-10 — the red-circled buttons in her screenshot).
        // The log text scrolls underneath them.
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ShareLink(item: AppLog.shared.fileURL) {
                    Text(String(localized: "Export Log"))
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
                    refresh()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    StageCard {
                        HStack(spacing: 8) {
                            Text("日志")
                                .font(.headline)
                            Text(verbatim: logSummary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                    Text(logText.isEmpty ? String(localized: "The log is empty.") : logText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Breathing room so the floating tab bar never
                    // covers the last row.
                    Color.clear.frame(height: 60)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .background(StageBackground())
        .navigationTitle("日志")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
    }

    private func refresh() {
        logText = AppLog.shared.text()
        let stats = AppLog.shared.stats
        logSummary = String(
            format: String(localized: "%lld entries, %lld bytes"),
            stats.lines, stats.bytes)
    }
}
