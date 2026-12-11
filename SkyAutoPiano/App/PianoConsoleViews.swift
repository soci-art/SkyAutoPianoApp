import SwiftUI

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
