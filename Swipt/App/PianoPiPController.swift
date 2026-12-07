#if os(iOS)
import AVFoundation
import AVKit
import Combine
import CoreMedia
import CoreVideo
import Foundation
import UIKit

/// Picture in picture (build 8, §2 item 16 made real): while the
/// switch is on, a small floating window follows the player — the
/// current song's name, its progress and the next song — for as
/// long as the app sits in the background (in the game). The
/// switch alone decides whether the window exists; the playback
/// state only decides what it shows: playing walks the progress,
/// paused freezes it under a "Paused" line, and idle shows the
/// head of the queue as what plays next.
///
/// The window is an AVPictureInPictureController over an
/// AVSampleBufferDisplayLayer: the card is drawn with
/// CoreGraphics into sample buffers. The card is designed for the
/// small end of the PiP size range — a wide, short 2.35:1 frame
/// at 640×272, one line for the title, a thin progress bar, one
/// small line for the next song.
///
/// Progress has no engine field to read: status.json carries the
/// state, the song, its 1-based queue position and how many notes
/// the service has already submitted (notesPlayed), but no clock.
/// The position shown is therefore derived — the song-time of the
/// notesPlayed-th note of the queue entry (its notes ride in
/// queue.json; library-referenced entries resolve through the
/// preview store's index / mysongs.json), over the song-time of
/// the last note. PianoStore's polling is the primary source;
/// this controller also re-reads the same status.json on its own
/// one-second tick, because PianoStore stops polling while the
/// settings tab is up and the window must not go stale then.
///
/// All work is confined to the main actor: PianoStore creates the
/// controller on first start and it lives for the app's lifetime.
@available(iOS 17.4, *)
@MainActor
final class PianoPiPController: NSObject {
    /// What one frame shows. Equatable so an unchanged card is
    /// not re-rendered while paused or idle.
    private struct Content: Equatable {
        var title: String
        var statusLine: String
        var fraction: Double?
        var nextName: String?
    }

    /// The queue.json entry shape this controller needs (the same
    /// file PianoStore reads; notes are flat [timeMs, key, ...]).
    private struct QueueFileEntry: Decodable {
        var name: String
        var notes: [Int]?
        var noteCount: Int?
        var bid: Int?
        var mid: String?
    }

    /// Progress facts of the song on the card, resolved once per
    /// song (and per queue file stamp).
    private struct ResolvedSong {
        var key: String
        var totalNotes: Int
        var durationMs: Int
        /// Song-times of the notes in order, when the entry's
        /// notes are at hand; nil for count/duration-only entries.
        var noteTimes: [Int]?
    }

    private static let frameSize = CGSize(width: 640, height: 272)

    private weak var store: PianoStore?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []

    private var hostView: PiPHostView?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    private var tickTimer: Timer?
    /// Owns the display layer's render clock. A sample-buffer layer
    /// without a timebase never reports itself ready for media data
    /// and hands the system no timeline, which is a PiP that fails
    /// to start with an empty card.
    private var timebase: CMTimebase?
    private var layerObservation: NSKeyValueObservation?
    private var startAttempts = 0
    /// One surfaced start failure per prepare cycle is enough;
    /// the dialog waits in the app for the user's return.
    private var diagnosticSurfaced = false

    private var lastContent: Content?
    private var resolvedSong: ResolvedSong?
    private var queueCacheStamp = ""
    private var queueCache: [QueueFileEntry] = []

    /// Read by the sample-buffer playback delegate, which is not
    /// actor-isolated; refreshed on every content build.
    nonisolated(unsafe) private var pausedForDelegate = true

    init(store: PianoStore) {
        self.store = store
        super.init()
        // Every callback below is delivered on the main queue
        // (main-runloop timer, main-queue observers, .receive(on:
        // .main)), so assumeIsolated is the codebase's way in
        // (ContinuedTask does the same).
        store.$pipEnabled
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if enabled {
                        self.prepareIfNeeded()
                    } else {
                        self.teardown()
                    }
                }
            }
            .store(in: &cancellables)
        store.$player
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            .store(in: &cancellables)
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appWillResignActive() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        })
        observers.append(center.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareIfNeeded() }
        })
        if store.pipEnabled {
            prepareIfNeeded()
        }
    }

    // MARK: - Lifecycle

    /// Builds the layer, host view and PiP controller and puts a
    /// first frame up, so the window can start the moment the app
    /// leaves for the game. Silent when PiP is unavailable.
    private func prepareIfNeeded() {
        guard store?.pipEnabled == true, pipController == nil else { return }
        diagnosticSurfaced = false
        AppLogLine("PiP", "prepare begin")
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            AppLogLine("PiP", "prepare aborted: PiP not supported on this device")
            return
        }
        // The audio background mode (Info.plist) plus an active
        // .playback session is what lets PiP start at all; the
        // preview player uses the same category, so the two never
        // fight over it. The session is never deactivated here.
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            AppLogLine("PiP", "audio session .playback active")
        } catch {
            AppLogLine("PiP", "audio session setup failed: \(error.localizedDescription)")
        }
        guard let window = Self.keyWindow() else {
            AppLogLine("PiP", "prepare aborted: no key window")
            return
        }
        // The host view sits ON SCREEN, topmost in the window
        // (build 10 fix, Grace's device verdict on builds 8–9:
        // the window never appeared). It used to be parked at
        // the very back of the window, fully covered by the app's
        // full-screen content: the system's automatic
        // inline-to-PiP hand-off only fires for a source that is
        // genuinely on screen, and the manual start raced the
        // background suspension from behind the same cover. The
        // card therefore shows as a small live preview in the
        // corner while the switch is on — that visible card is
        // what the system morphs into the floating window when
        // the app leaves for the game.
        let host = PiPHostView(frame: CGRect(
            x: window.bounds.width - 132, y: window.bounds.height - 155,
            width: 120, height: 51))
        host.isUserInteractionEnabled = false
        host.layer.cornerRadius = 10
        host.layer.masksToBounds = true
        window.addSubview(host)
        let layer = host.sampleLayer
        layer.videoGravity = .resizeAspect
        // The layer needs a render clock of its own: without one it
        // does not become ready for media data, the controller has no
        // timeline to give the system, and PiP fails to start with an
        // empty card. The buffers carry host-clock timestamps, so the
        // timebase runs on the host clock too.
        var created: CMTimebase?
        if CMTimebaseCreateWithSourceClock(
            allocator: kCFAllocatorDefault,
            sourceClock: CMClockGetHostTimeClock(),
            timebaseOut: &created) == noErr, let created {
            CMTimebaseSetTime(created, time: CMClockGetTime(CMClockGetHostTimeClock()))
            CMTimebaseSetRate(created, rate: 1)
            layer.controlTimebase = created
            timebase = created
        }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // Let the system hand the card to PiP on its own when the app
        // leaves the foreground; the background notification below
        // asks explicitly as well, and whichever answers first wins.
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        hostView = host
        displayLayer = layer
        pipController = controller
        // The layer's own status and error are the deepest signal
        // this line has (Grace, 2026-12-07: the start failure's
        // generic wording gave no cause) — every change lands in
        // the app log.
        layerObservation = layer.observe(\.status, options: [.new]) { observedLayer, _ in
            let statusText: String
            switch observedLayer.status {
            case .unknown: statusText = "unknown"
            case .rendering: statusText = "rendering"
            case .failed: statusText = "failed"
            @unknown default: statusText = "other"
            }
            var errorText = "-"
            if let layerError = observedLayer.error {
                let nsError = layerError as NSError
                errorText = "\(layerError.localizedDescription) (\(nsError.domain) \(nsError.code))"
            }
            AppLogLine("PiP", "layer status -> \(statusText), error \(errorText)")
        }
        AppLogLine("PiP", "prepared: timebase \(timebase == nil ? "MISSING" : "set"), layer status \(layer.status.rawValue)")
        refresh(pushAlways: true)
        startTicking()
    }

    private func teardown() {
        AppLogLine("PiP", "teardown")
        layerObservation?.invalidate()
        layerObservation = nil
        tickTimer?.invalidate()
        tickTimer = nil
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
        pipController = nil
        displayLayer?.controlTimebase = nil
        displayLayer = nil
        timebase = nil
        startAttempts = 0
        hostView?.removeFromSuperview()
        hostView = nil
        lastContent = nil
        resolvedSong = nil
    }

    /// The start ask begins as the app resigns active, not only
    /// once it is fully in the background: the backgrounding
    /// transition is when the system performs the PiP hand-off,
    /// and an app with no audio actually playing can be
    /// suspended soon after — the ask must already be in flight.
    private func appWillResignActive() {
        guard store?.pipEnabled == true else { return }
        AppLogLine("PiP", "willResignActive")
        if pipController == nil {
            prepareIfNeeded()
        }
        startAttempts = 0
        startWhenReady()
    }

    private func appDidEnterBackground() {
        guard store?.pipEnabled == true else { return }
        AppLogLine("PiP", "didEnterBackground")
        if pipController == nil {
            prepareIfNeeded()
        }
        // A session that the system idled in the background blocks
        // PiP; re-activate before the start attempt (silent on
        // failure — the start check below is what decides).
        try? AVAudioSession.sharedInstance().setActive(true)
        startAttempts = 0
        startWhenReady()
    }

    /// The controller answers isPictureInPicturePossible false for a
    /// moment after the app leaves the foreground: the scene is
    /// still changing state and the layer's first frame may not be
    /// up yet. Asking once is how PiP ends up silently not opening,
    /// so the ask is retried for a few seconds.
    private func startWhenReady() {
        guard store?.pipEnabled == true,
              let controller = pipController,
              !controller.isPictureInPictureActive else { return }
        refresh(pushAlways: true)
        AppLogLine("PiP", "start check \(startAttempts): possible=\(controller.isPictureInPicturePossible), layer status \(displayLayer?.status.rawValue ?? -1)")
        if controller.isPictureInPicturePossible {
            AppLogLine("PiP", "calling startPictureInPicture")
            controller.startPictureInPicture()
            return
        }
        guard startAttempts < 10 else {
            AppLogLine("PiP", "start gave up: possible stayed false for 10 checks")
            // Ten asks over five seconds and the system still
            // says it cannot start: say so, once, instead of
            // another silent no-show (builds 8–9 swallowed every
            // failure, which is why two rounds shipped blind).
            if !diagnosticSurfaced {
                diagnosticSurfaced = true
                store?.surfacePiPProblem(String(localized: "The floating window could not be started. Turn the switch off and on, then try again; if it still does not appear, tell the developer what this dialog says."))
            }
            return
        }
        startAttempts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.startWhenReady() }
        }
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    // MARK: - Refresh

    private func startTicking() {
        guard tickTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        guard store?.pipEnabled == true else { return }
        if pipController == nil {
            prepareIfNeeded()
            return
        }
        refresh(pushAlways: false)
    }

    /// Rebuilds the card from the freshest status. While playing
    /// a frame goes up on every call (the one-second tick); while
    /// paused or idle only a changed card is pushed.
    private func refresh(pushAlways: Bool) {
        let status = readStatus()
        pausedForDelegate = status.state != "playing"
        let content = buildContent(status: status)
        if pushAlways || status.state == "playing" || content != lastContent {
            pushFrame(content)
            lastContent = content
        }
    }

    private func readStatus() -> PianoPlayerStatus {
        if let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID),
           let data = try? Data(contentsOf: directory.appendingPathComponent("status.json")),
           let status = try? JSONDecoder().decode(PianoPlayerStatus.self, from: data) {
            return status
        }
        return store?.player ?? PianoPlayerStatus()
    }

    // MARK: - Content

    private func buildContent(status: PianoPlayerStatus) -> Content {
        let entries = readQueueEntries()
        switch status.state {
        case "playing", "paused":
            // status.queueIndex is 1-based; the entry must also
            // answer to the status song name, else fall back to a
            // name lookup (the queue may have been edited).
            var entryIndex: Int?
            let byIndex = status.queueIndex - 1
            if entries.indices.contains(byIndex),
               status.song.isEmpty || entries[byIndex].name == status.song {
                entryIndex = byIndex
            } else if let found = entries.firstIndex(where: { $0.name == status.song }) {
                entryIndex = found
            }
            let entry = entryIndex.map { entries[$0] }
            let resolved = entry.map { resolve(entry: $0, status: status) }
            let total = resolved?.totalNotes ?? 0
            let duration = resolved?.durationMs ?? 0
            var position: Int?
            if let times = resolved?.noteTimes, !times.isEmpty {
                position = status.notesPlayed > 0
                    ? times[min(status.notesPlayed, times.count) - 1]
                    : 0
            } else if total > 0, duration > 0 {
                position = duration * min(status.notesPlayed, total) / total
            }
            var fraction: Double?
            if total > 0 {
                fraction = min(1, Double(status.notesPlayed) / Double(total))
            } else if let position, duration > 0 {
                fraction = min(1, Double(position) / Double(duration))
            }
            var statusLine = ""
            if let position, duration > 0 {
                statusLine = "\(Self.formatTime(position)) / \(Self.formatTime(duration))"
            }
            if status.state == "paused" {
                let paused = String(localized: "Paused")
                statusLine = statusLine.isEmpty ? paused : "\(paused) · \(statusLine)"
            }
            // The engine reports the real next song (in shuffle
            // mode its bag's pick, which the alphabetical list
            // cannot show); fall back to the list's next entry
            // when the field is absent or stale.
            let nextName: String? = {
                if status.nextIndex >= 1, entries.indices.contains(status.nextIndex - 1) {
                    return entries[status.nextIndex - 1].name
                }
                return entryIndex.flatMap { index in
                    entries.indices.contains(index + 1) ? entries[index + 1].name : nil
                }
            }()
            return Content(
                title: status.song.isEmpty ? (entry?.name ?? "SkyAutoPiano") : status.song,
                statusLine: statusLine,
                fraction: fraction,
                nextName: nextName)
        default:
            // Idle: the head of the queue is what plays next; the
            // line under it says so. No queue, no song — the card
            // still stands with the app name.
            if let head = entries.first {
                return Content(
                    title: head.name,
                    statusLine: String(localized: "Ready to Play"),
                    fraction: nil,
                    nextName: entries.count > 1 ? entries[1].name : nil)
            }
            return Content(
                title: "SkyAutoPiano",
                statusLine: String(localized: "Ready to Play"),
                fraction: nil,
                nextName: nil)
        }
    }

    private func resolve(entry: QueueFileEntry, status: PianoPlayerStatus) -> ResolvedSong {
        let key = "\(status.queueIndex)|\(status.song)|\(queueCacheStamp)"
        if let resolvedSong, resolvedSong.key == key {
            return resolvedSong
        }
        var total = entry.noteCount ?? 0
        var duration = 0
        var noteTimes: [Int]?
        if let notes = entry.notes, !notes.isEmpty {
            var times: [Int] = []
            times.reserveCapacity(notes.count / 2)
            var index = 0
            while index + 1 < notes.count {
                times.append(notes[index])
                index += 2
            }
            noteTimes = times
            duration = times.max() ?? 0
            if total == 0 { total = times.count }
        } else if let bid = entry.bid,
                  let libraryEntry = PreviewStore.shared.library.first(where: { $0.i == bid }) {
            total = libraryEntry.c
            duration = libraryEntry.d
        } else if let mid = entry.mid, let notes = mySongNotes(id: mid) {
            var times: [Int] = []
            var index = 0
            while index + 1 < notes.count {
                times.append(notes[index])
                index += 2
            }
            noteTimes = times
            duration = times.max() ?? 0
            if total == 0 { total = times.count }
        }
        let resolved = ResolvedSong(key: key, totalNotes: total, durationMs: duration, noteTimes: noteTimes)
        resolvedSong = resolved
        return resolved
    }

    private func mySongNotes(id: String) -> [Int]? {
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID),
              let data = try? Data(contentsOf: directory.appendingPathComponent("mysongs.json")),
              let songs = try? JSONDecoder().decode([PianoMySongFile].self, from: data) else {
            return nil
        }
        return songs.first(where: { $0.id == id })?.notes
    }

    /// queue.json, re-read only when the file changes (it can be
    /// megabytes with inline notes; the service does not rewrite
    /// it during playback).
    private func readQueueEntries() -> [QueueFileEntry] {
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID) else {
            return queueCache
        }
        let url = directory.appendingPathComponent("queue.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(attributes?[.size] as? NSNumber ?? 0)"
        if stamp == queueCacheStamp {
            return queueCache
        }
        queueCacheStamp = stamp
        resolvedSong = nil
        if let data = try? Data(contentsOf: url),
           let entries = try? JSONDecoder().decode([QueueFileEntry].self, from: data) {
            queueCache = entries
        }
        return queueCache
    }

    private static func formatTime(_ ms: Int) -> String {
        let seconds = max(0, ms) / 1000
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }

    // MARK: - Rendering

    private func pushFrame(_ content: Content) {
        guard let layer = displayLayer, let image = Self.render(content) else { return }
        if layer.status == .failed {
            // A failed layer is flushed back to a working state,
            // then given the current frame.
            layer.flush()
            if let sample = Self.sampleBuffer(from: image) {
                layer.enqueue(sample)
            }
            return
        }
        // A layer that is momentarily not taking data drops this
        // frame and that is all. The build-9 code flushed here
        // instead, which also throws away the layer's format
        // description — during a PiP start that resets the very
        // readiness the system is waiting to see.
        guard layer.isReadyForMoreMediaData,
              let sample = Self.sampleBuffer(from: image) else { return }
        layer.enqueue(sample)
    }

    /// The card, drawn for the small window: dark card, one title
    /// line, one status line, a thin progress bar, one next-song
    /// line (left out when there is no next song).
    private static func render(_ content: Content) -> CGImage? {
        let size = frameSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1).setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: paragraph,
            ]
            NSAttributedString(string: content.title, attributes: titleAttributes)
                .draw(in: CGRect(x: 28, y: 38, width: 584, height: 40))
            let lineAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .regular),
                .foregroundColor: UIColor.white.withAlphaComponent(0.62),
                .paragraphStyle: paragraph,
            ]
            if !content.statusLine.isEmpty {
                NSAttributedString(string: content.statusLine, attributes: lineAttributes)
                    .draw(in: CGRect(x: 28, y: 90, width: 584, height: 30))
            }
            if let fraction = content.fraction {
                let track = CGRect(x: 28, y: 146, width: 584, height: 6)
                UIColor.white.withAlphaComponent(0.22).setFill()
                UIBezierPath(roundedRect: track, cornerRadius: 3).fill()
                let filledWidth = max(6, track.width * CGFloat(min(1, max(0, fraction))))
                UIColor.systemBlue.setFill()
                UIBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY, width: filledWidth, height: track.height), cornerRadius: 3).fill()
            }
            if let nextName = content.nextName {
                let text = String(format: String(localized: "Next: %@"), nextName)
                NSAttributedString(string: text, attributes: lineAttributes)
                    .draw(in: CGRect(x: 28, y: 176, width: 584, height: 30))
            }
        }
        return image.cgImage
    }

    private static func sampleBuffer(from image: CGImage) -> CMSampleBuffer? {
        let width = image.width
        let height = image.height
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
            let buffer = pixelBuffer else {
            return nil
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(
                data: baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer,
            formatDescriptionOut: &formatDescription) == noErr,
            let format = formatDescription else {
            return nil
        }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard withUnsafePointer(to: &timing, { pointer in
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                sampleTiming: pointer, sampleBufferOut: &sample)
        }) == noErr,
            let sample else {
            return nil
        }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            for dictionary in attachments {
                dictionary.setObject(kCFBooleanTrue, forKey: kCMSampleAttachmentKey_DisplayImmediately as NSString)
            }
        }
        return sample
    }
}

/// The layer's host: a small, inert view sitting topmost in the
/// key window's corner while the switch is on — the system's
/// inline-to-PiP hand-off needs the display layer genuinely on
/// screen (build 10 fix). Its 120×51 frame keeps the same wide,
/// short aspect as the rendered frames.
private final class PiPHostView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    var sampleLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

// MARK: - PiP delegates

@available(iOS 17.4, *)
extension PianoPiPController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        // Builds 8–9 swallowed this error, so two rounds shipped
        // blind. Now the failure is surfaced once, in plain
        // words, with the system's own reason attached — it
        // waits in the app for the user to come back to.
        let reason = error.localizedDescription
        let nsError = error as NSError
        AppLogLine("PiP", "failedToStart: \(reason) (\(nsError.domain) \(nsError.code))")
        Task { @MainActor in
            guard !self.diagnosticSurfaced else { return }
            self.diagnosticSurfaced = true
            self.store?.surfacePiPProblem(
                String(format: String(localized: "The floating window could not be started. System reason: %@"), reason))
        }
    }

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        AppLogLine("PiP", "willStart")
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        AppLogLine("PiP", "didStart")
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        AppLogLine("PiP", "willStop")
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        AppLogLine("PiP", "didStop")
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureExitWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}

@available(iOS 17.4, *)
extension PianoPiPController: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool
    ) {
        Task { @MainActor in
            let state = PianoStore.shared.player.state
            if playing, state == "paused" {
                PianoStore.shared.playOrPauseResume()
            } else if !playing, state == "playing" {
                PianoStore.shared.playOrPauseResume()
            }
        }
    }

    nonisolated func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        // The card is a live display, not a seekable video: an
        // infinite range is the convention for that, and a
        // finite one hands the system a year-long scrubber to
        // reason about instead.
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        pausedForDelegate
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
#endif
