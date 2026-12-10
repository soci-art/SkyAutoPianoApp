import Combine
import Foundation
import SwiftUI

/// In-app download of the newest release's IPA (2026-12-05). iOS
/// gives an app no way to install an IPA, so this deliberately stops
/// at "downloaded, now hand it over": the file lands in the caches
/// directory under the release asset's own name — which the Settings
/// cache size already counts and Clear Cache already wipes — and the
/// sheet ends with the system share panel so the user can pass the
/// file to their signing tool. Installing stays with the signer.
@MainActor
final class UpdateDownloader: ObservableObject {
    static let shared = UpdateDownloader()

    typealias UpdateInfo = AppUpdateChecker.UpdateInfo

    enum State: Equatable {
        case idle
        case downloading(info: UpdateInfo, received: Int64, total: Int64)
        case completed(info: UpdateInfo, fileURL: URL)
        case failed(info: UpdateInfo, message: String)
    }

    @Published private(set) var state: State = .idle
    @Published var isSheetPresented = false

    private var task: Task<Void, Never>?
    private var currentAttempt: UUID?
    private var currentDownloadTask: URLSessionDownloadTask?
    private var lastProgressAt: ContinuousClock.Instant?
    private var lastProgressPercent = -1

    var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// Start (or restart) the download for a detected update and
    /// present the progress sheet. The sheet flag flips a beat later
    /// so it never races the dismissal of the alert that asked for it.
    func begin(_ info: UpdateInfo) {
        AppLogLine("Update", "download begin: \(info.version) (\(info.build ?? "-"))")
        // A-L8: starting again must stop the download already in
        // flight — the old code only cancelled the Task, not the
        // URLSessionDownloadTask, so the old download ran on in
        // the background and its staging file was left behind.
        currentDownloadTask?.cancel()
        currentDownloadTask = nil
        task?.cancel()
        let attempt = UUID()
        currentAttempt = attempt
        lastProgressAt = nil
        lastProgressPercent = -1
        state = .downloading(info: info, received: 0, total: info.ipaSize ?? -1)
        task = Task { await run(attempt: attempt, info: info) }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            if currentAttempt == attempt {
                isSheetPresented = true
            }
        }
    }

    func cancel() {
        currentAttempt = nil
        task?.cancel()
        task = nil
        currentDownloadTask?.cancel()
        currentDownloadTask = nil
        state = .idle
        isSheetPresented = false
    }

    /// The sheet went away on its own (Done button or swipe): a
    /// download still in flight is cancelled with it, and a finished
    /// state is cleared so the next round starts clean.
    func sheetDismissed() {
        if isDownloading {
            cancel()
        } else {
            currentAttempt = nil
            task = nil
            state = .idle
        }
    }

    private func run(attempt: UUID, info: UpdateInfo) async {
        guard let direct = info.ipaDownloadURL, let fileName = info.ipaName else {
            guard attempt == currentAttempt else { return }
            AppLogLine("Update", "download \(info.version): no install package in the release")
            state = .failed(
                info: info,
                message: String(localized: "No install package was found for this version. Download it from the release page instead.")
            )
            return
        }
        // Grace's fixed acceleration order, the same as the update
        // check: her own proxy domain first, gh-proxy.com second,
        // the direct GitHub URL only as the fallback.
        let directString = direct.absoluteString
        let sources = AppUpdateChecker.acceleratedVariants(of: directString)
            .compactMap { URL(string: $0) }
        var failureMessage = String(localized: "Check your connection and try again.")
        for (index, source) in sources.enumerated() {
            guard attempt == currentAttempt, !Task.isCancelled else { return }
            // A classic delegate-driven download task, not the async
            // API: the async API's per-task progress delegate never
            // delivered a single progress callback on device (build 5
            // acceptance — the sheet sat on its spinner fallback), so
            // progress here rides the delegate queue, where didWriteData
            // is guaranteed, behind a continuation.
            let staging = FileManager.default.temporaryDirectory
                .appendingPathComponent("update-\(attempt.uuidString)-\(index).ipa")
            let delegate = DownloadSessionDelegate(stagingURL: staging) { [weak self] received, expected in
                Task { @MainActor [weak self] in
                    self?.noteProgress(attempt: attempt, received: received, expected: expected)
                }
            }
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            let downloadTask = session.downloadTask(with: source)
            currentDownloadTask = downloadTask
            defer {
                if currentDownloadTask == downloadTask { currentDownloadTask = nil }
                session.invalidateAndCancel()
            }
            do {
                let response = try await delegate.perform(downloadTask)
                guard attempt == currentAttempt, !Task.isCancelled else { return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    try? FileManager.default.removeItem(at: staging)
                    failureMessage = String(localized: "The server didn't return the file. Try again later.")
                    continue
                }
                // A file from an earlier round with the same name
                // (same version re-downloaded) is replaced.
                let destination = AppDirectory.caches.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: staging, to: destination)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: destination.path))?[.size] as? NSNumber
                // A-M4: verify the size against the release API's
                // ipaSize before calling the download complete —
                // the gh-proxy cache has served a stale attachment
                // under the same name before (2026-12-01), and a
                // wrong-size file must never reach the share sheet.
                // A mismatch drops this source and tries the next
                // one instead of failing outright. When the release
                // API gave no size at all there is nothing to
                // compare against, so the file is accepted and the
                // gap is logged.
                let expectedSize = info.ipaSize
                let actualSize = bytes?.int64Value
                AppLogLine("Update", "downloaded \(fileName) (\(actualSize ?? -1) bytes, expected \(expectedSize ?? -1)) from source \(index + 1)")
                if let expectedSize, let actualSize, actualSize != expectedSize {
                    try? FileManager.default.removeItem(at: destination)
                    AppLogLine("Update", "download \(info.version) rejected from source \(index + 1): size mismatch, expected \(expectedSize), got \(actualSize)")
                    failureMessage = String(localized: "The downloaded file didn't match the release. Trying another source…")
                    continue
                }
                state = .completed(info: info, fileURL: destination)
                return
            } catch {
                guard attempt == currentAttempt, !Task.isCancelled else { return }
                try? FileManager.default.removeItem(at: staging)
                let description = (error as NSError).localizedDescription
                if !description.isEmpty {
                    failureMessage = description
                }
                continue
            }
        }
        guard attempt == currentAttempt, !Task.isCancelled else { return }
        AppLogLine("Update", "download \(info.version) failed on all sources: \(failureMessage)")
        state = .failed(info: info, message: failureMessage)
    }

    private func noteProgress(attempt: UUID, received: Int64, expected: Int64) {
        guard attempt == currentAttempt,
              case .downloading(let info, _, let previousTotal) = state else {
            return
        }
        // The task's own expected length wins; until it reports one,
        // keep the size the release API gave (or -1 = unknown).
        let total = expected > 0 ? expected : previousTotal
        // didWriteData fires far more often than the bar can move:
        // publish on a percent change, or at most every ~120 ms.
        let percent = total > 0 ? Int(Double(received) / Double(total) * 100) : -1
        let now = ContinuousClock.now
        if percent == lastProgressPercent,
           let last = lastProgressAt,
           last.duration(to: now) < .milliseconds(120) {
            return
        }
        lastProgressPercent = percent
        lastProgressAt = now
        state = .downloading(info: info, received: received, total: total)
    }
}

/// Delegate for one download attempt: a classic delegate-queue
/// download task bridged into async/await with a continuation. A
/// fresh instance (and session) is made for every source attempt, so
/// callbacks from an abandoned source die with their session.
private final class DownloadSessionDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let stagingURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URLResponse, Error>?
    private var resumed = false

    init(stagingURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.stagingURL = stagingURL
        self.onProgress = onProgress
    }

    /// Store the continuation first, then start the task, so a fast
    /// finish can never land before anyone is waiting for it.
    func perform(_ task: URLSessionDownloadTask) async throws -> URLResponse {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            self.continuation = continuation
            lock.unlock()
            task.resume()
        }
    }

    private func resume(returning response: URLResponse) {
        lock.lock()
        guard !resumed, let continuation else { lock.unlock(); return }
        resumed = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(returning: response)
    }

    private func resume(throwing error: Error) {
        lock.lock()
        guard !resumed, let continuation else { lock.unlock(); return }
        resumed = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(throwing: error)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // The system deletes the temporary file the moment this
        // method returns, so move it onto the staging path first.
        do {
            try FileManager.default.moveItem(at: location, to: stagingURL)
        } catch {
            resume(throwing: error)
            return
        }
        if let response = downloadTask.response {
            resume(returning: response)
        } else {
            resume(throwing: URLError(.badServerResponse))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        // Success already resumed in didFinishDownloadingTo (this is
        // then called with a nil error and ignored); failures and
        // cancellation land here.
        if let error {
            resume(throwing: error)
        }
    }
}

/// The one download sheet, presented from the app root so both the
/// Settings manual check and the automatic reminder can open it.
struct UpdateDownloadView: View {
    private typealias UpdateInfo = AppUpdateChecker.UpdateInfo

    @ObservedObject private var downloader = UpdateDownloader.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                content
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(String(localized: "Download New Version"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(iOS)
        .presentationDetents([.medium])
        .interactiveDismissDisabled(downloader.isDownloading)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch downloader.state {
        case .idle:
            ProgressView()
        case .downloading(let info, let received, let total):
            downloading(info: info, received: received, total: total)
        case .completed(_, let fileURL):
            completed(fileURL: fileURL)
        case .failed(let info, let message):
            failed(info: info, message: message)
        }
    }

    @ViewBuilder
    private func downloading(info: UpdateInfo, received: Int64, total: Int64) -> some View {
        if let name = info.ipaName {
            Text(verbatim: name)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        if total > 0 {
            ProgressView(value: Double(received), total: Double(total))
            HStack {
                Text(verbatim: "\(Int((Double(received) / Double(total) * 100).rounded()))%")
                Spacer()
                Text(verbatim: "\(received.formatted(.byteCount(style: .file))) / \(total.formatted(.byteCount(style: .file)))")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else {
            ProgressView()
            Text(verbatim: received.formatted(.byteCount(style: .file)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        Button(String(localized: "Cancel"), role: .cancel) {
            downloader.cancel()
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func completed(fileURL: URL) -> some View {
        Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 44))
            .foregroundStyle(.green)
        Text("Download Complete")
            .font(.headline)
        Text("Downloaded. Tap Share to send it to your signing tool to install.")
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        ShareLink(item: fileURL) {
            Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.borderedProminent)
        Button(String(localized: "Done")) {
            dismiss()
        }
        .buttonStyle(.bordered)
    }

    @ViewBuilder
    private func failed(info: UpdateInfo, message: String) -> some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 44))
            .foregroundStyle(.orange)
        Text("Download Failed")
            .font(.headline)
        Text(message)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        Button(String(localized: "Retry")) {
            downloader.begin(info)
        }
        .buttonStyle(.borderedProminent)
        Button(String(localized: "Done")) {
            dismiss()
        }
        .buttonStyle(.bordered)
    }
}
