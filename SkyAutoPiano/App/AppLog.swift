import Foundation
import os

/// The app-wide log (Grace, 2026-12-07: no special zones —
/// everything is recorded). Playback, picture in picture,
/// recognition, calibration, imports, pairing, updates and
/// engine errors all land in one timestamped file in the app's
/// Documents folder. The home list's Log section views it,
/// exports it through the share sheet, and clears it.
///
/// Why it exists: the picture-in-picture line shipped two
/// rounds blind because the one error that mattered was
/// swallowed. Now every step on every line leaves a line here,
/// and the user can send the file back as evidence instead of
/// answering questions one at a time.
///
/// nonisolated on purpose: the project defaults types to the
/// main actor, which made `shared` and `log` main-actor
/// isolated and broke every nonisolated caller (builds #25–#26,
/// 2026-12-07). The class is safe off the main actor: all
/// stored state is immutable `let`, and every file write runs
/// on its own serial queue. The date formatter is only ever
/// touched on that same queue — DateFormatter is not
/// thread-safe, so the timestamp is formatted inside the
/// queued block, never on the caller's thread.
nonisolated final class AppLog: @unchecked Sendable {
    static let shared = AppLog()

    /// The exported file: SkyAutoPiano-log.txt in Documents.
    let fileURL: URL

    private let queue = DispatchQueue(label: "io.skyautopiano.app.log")
    private let maxBytes = 512 * 1024
    private let formatter: DateFormatter
    /// A-L5: the settings summary used to re-read and re-split
    /// the whole file on every render. The stats are now cached
    /// on the log queue and invalidated by the next append /
    /// trim / clear, so a render reuses the last computation.
    private var cachedStats: (lines: Int, bytes: Int)?
    /// A-L14: once the file is over the cap, every append used
    /// to trigger a full read + rewrite (~1 MB of file IO per
    /// second from the PiP tick). Trims now run at most once a
    /// minute, or immediately when the file has doubled past the
    /// cap; a failed trim backs off the same way instead of
    /// retrying on every line.
    private var lastTrimAttempt: Date?

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        fileURL = documents.appendingPathComponent("SkyAutoPiano-log.txt")
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    }

    func log(_ category: String, _ message: String) {
        let stamp = Date()
        queue.async { [self] in
            append("\(formatter.string(from: stamp)) [\(category)] \(message)\n")
        }
    }

    private func append(_ line: String) {
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
        cachedStats = nil
        trimIfNeeded()
    }

    /// Past the cap, the oldest lines go: keep the newest ~60%
    /// and drop the partial first line so the file always starts
    /// on a line boundary.
    private func trimIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
              size.intValue > maxBytes else { return }
        // A-L14 throttle: at most one trim attempt a minute
        // unless the file has doubled past the cap.
        let now = Date()
        if let last = lastTrimAttempt, now.timeIntervalSince(last) < 60, size.intValue < maxBytes * 2 {
            return
        }
        lastTrimAttempt = now
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            // Read failed: back off (the throttle above) instead
            // of retrying on every line; the file grows slowly
            // (~2 short lines a second) until a trim succeeds.
            AppDirectory.logger.error("log trim failed: could not read the log file")
            return
        }
        var kept = String(text.suffix(maxBytes * 3 / 5))
        if let newline = kept.firstIndex(of: "\n") {
            kept = String(kept[kept.index(after: newline)...])
        }
        try? kept.write(to: fileURL, atomically: true, encoding: .utf8)
        cachedStats = nil
    }

    /// The whole log, oldest first; empty when nothing has been
    /// recorded yet.
    func text() -> String {
        queue.sync {
            (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        }
    }

    func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: fileURL)
            cachedStats = nil
        }
        log("Log", "log cleared")
    }

    /// (line count, byte size) for the settings summary row.
    /// A-L5: cached — see cachedStats.
    var stats: (lines: Int, bytes: Int) {
        queue.sync {
            if let cached = cachedStats {
                return cached
            }
            let content = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
            let result: (lines: Int, bytes: Int) = content.isEmpty
                ? (lines: 0, bytes: 0)
                : (lines: content.split(separator: "\n").count, bytes: content.utf8.count)
            cachedStats = result
            return result
        }
    }
}

/// One-line call site: AppLogLine("PiP", "...").
/// nonisolated on purpose: the PiP delegate callbacks are
/// nonisolated, and the project defaults global functions to
/// the main actor — without this word those five calls fail
/// the build (build #25, 2026-12-07). The body is safe: AppLog
/// is @unchecked Sendable and serializes on its own queue.
nonisolated func AppLogLine(_ category: String, _ message: String) {
    AppLog.shared.log(category, message)
}
