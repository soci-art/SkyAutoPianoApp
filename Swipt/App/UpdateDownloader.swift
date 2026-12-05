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

    var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }

    /// Start (or restart) the download for a detected update and
    /// present the progress sheet. The sheet flag flips a beat later
    /// so it never races the dismissal of the alert that asked for it.
    func begin(_ info: UpdateInfo) {
        task?.cancel()
        let attempt = UUID()
        currentAttempt = attempt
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
            state = .failed(
                info: info,
                message: String(localized: "No install package was found for this version. Download it from the release page instead.")
            )
            return
        }
        // The same fallback order as the update check itself: GitHub
        // direct first, then the two mirrors with the asset URL
        // rewritten through them.
        let directString = direct.absoluteString
        let sources = [directString, "https://ghfast.top/" + directString, "https://gh-proxy.com/" + directString]
            .compactMap { URL(string: $0) }
        var failureMessage = String(localized: "Check your connection and try again.")
        for source in sources {
            guard attempt == currentAttempt, !Task.isCancelled else { return }
            let delegate = DownloadProgressDelegate(attempt: attempt) { [weak self] attempt, received, expected in
                Task { @MainActor [weak self] in
                    self?.noteProgress(attempt: attempt, received: received, expected: expected)
                }
            }
            do {
                let (temporaryURL, response) = try await URLSession.shared.download(from: source, delegate: delegate)
                guard attempt == currentAttempt, !Task.isCancelled else { return }
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    failureMessage = String(localized: "The server didn't return the file. Try again later.")
                    continue
                }
                // The downloaded file only survives while this call
                // is on the stack, so move it into the caches
                // directory before anything else can suspend. A file
                // from an earlier round with the same name (same
                // version re-downloaded) is replaced.
                let destination = AppDirectory.caches.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporaryURL, to: destination)
                state = .completed(info: info, fileURL: destination)
                return
            } catch {
                guard attempt == currentAttempt, !Task.isCancelled else { return }
                let description = (error as NSError).localizedDescription
                if !description.isEmpty {
                    failureMessage = description
                }
                continue
            }
        }
        guard attempt == currentAttempt, !Task.isCancelled else { return }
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
        state = .downloading(info: info, received: received, total: total)
    }
}

/// Per-attempt progress reporter for the async download API. A fresh
/// instance is made for every source attempt, so progress callbacks
/// from an abandoned source carry an old attempt id and the
/// downloader ignores them.
private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate {
    private let attempt: UUID
    private let onProgress: @Sendable (UUID, Int64, Int64) -> Void

    init(attempt: UUID, onProgress: @escaping @Sendable (UUID, Int64, Int64) -> Void) {
        self.attempt = attempt
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(attempt, totalBytesWritten, totalBytesExpectedToWrite)
    }

    // Required by URLSessionDownloadDelegate. The async download API
    // hands the same temporary location to its caller, which moves the
    // file out before returning, so nothing is needed here.
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {}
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
