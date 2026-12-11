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
/// current song's name and its progress — for as long as the app
/// sits in the background (in the game). The switch alone decides
/// whether the window exists; the playback state only decides
/// what it shows: playing walks the progress, paused freezes it
/// under a "Paused" line, and idle shows "Not Playing" — the
/// content is live, re-read and re-pushed every second (Grace,
/// 2026-12-08; 1.0.4(2): no next-song line, idle reads Not
/// Playing instead of the queue head).
///
/// The window is an AVPictureInPictureController over an
/// AVSampleBufferDisplayLayer: the card is drawn with
/// CoreGraphics into sample buffers. The card is designed for the
/// small end of the PiP size range — a wide, short 2.35:1 frame
/// at 640×272: a centered title, a time row (elapsed left, total
/// right), a thin progress bar.
///
/// Progress has no engine field to read: status.json carries the
/// state, the song and its 1-based queue position, but no clock.
/// The position shown is therefore a wall clock kept here: the
/// controller records when the current song started playing,
/// freezes the count while paused, and resets it when the song
/// changes. The song's total length still comes from its queue
/// entry (its notes ride in queue.json; library-referenced
/// entries resolve through the preview store's index /
/// mysongs.json). PianoStore's polling is the primary source;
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
        /// Left half of the time row: the elapsed time, or
        /// "已暂停 · elapsed" while paused. Empty when there is
        /// no time to show (idle).
        var elapsed: String
        /// Right half of the time row: the song's total length.
        /// Empty when the length is unknown.
        var total: String
        var fraction: Double?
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
    /// song (and per queue file stamp). Only the length is needed
    /// now (1.0.4(2)): the position is a wall clock, not a note
    /// count, so the note times are no longer kept.
    private struct ResolvedSong {
        var key: String
        var durationMs: Int
    }

    private static let frameSize = CGSize(width: 640, height: 272)

    private weak var store: PianoStore?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []

    private var hostView: PiPHostView?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var pipController: AVPictureInPictureController?
    private var tickTimer: Timer?
    /// A-L7: one-shot retry when prepareIfNeeded aborts for want
    /// of a key window (scene switch in flight) — without it the
    /// window never appeared until some later state change, and
    /// there is no ticking yet to retry from (startTicking only
    /// runs after a successful prepare).
    private var prepareRetryTimer: Timer?
    private var prepareRetryCount = 0
    private static let maxPrepareRetries = 5
    private var layerObservation: NSKeyValueObservation?
    /// The layer the ContentSource was built from (build 15):
    /// the push lines log it next to the layer receiving the
    /// frames, so a stale-controller/layer mismatch — the
    /// window bound to one layer while frames go to another —
    /// shows up as two different identities in one log.
    private var contentLayerId: ObjectIdentifier?
    /// readyForDisplay observer token (build 15): status
    /// .rendering does not mean the layer has user-visible
    /// content — readyForDisplay is the signal that does, and
    /// it is only delivered by notification, never by KVO.
    private var readyForDisplayObserver: NSObjectProtocol?
    /// One surfaced start failure per prepare cycle is enough;
    /// the dialog waits in the app for the user's return.
    private var diagnosticSurfaced = false

    private var lastContent: Content?
    private var resolvedSong: ResolvedSong?
    private var queueCacheStamp = ""
    private var queueCache: [QueueFileEntry] = []
    /// Wall-clock progress (1.0.4(2)): the song key the clock is
    /// running for, the milliseconds already banked before the
    /// current playing stretch, and when that stretch started
    /// (nil while paused). The position is banked + since-resume,
    /// so it advances only while the engine is playing.
    private var clockSongKey: String?
    private var clockBaseMs = 0
    private var clockResumeAt: Date?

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
        // .dropFirst() (build 16): @Published emits its current
        // value on subscription, and that first emission called
        // teardown() whenever the switch was off at creation —
        // the stray "PiP teardown" lines ~75 ms after every
        // engine-status timeout in the build-15 logs (the
        // controller was created when start()'s awaits finally
        // returned). The init's own `if store.pipEnabled` below
        // already handles the initial state, so only real
        // changes belong here.
        store.$pipEnabled
            .dropFirst()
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
            try session.setCategory(.playback, mode: .moviePlayback)
            try session.setActive(true)
            AppLogLine("PiP", "audio session .playback active")
        } catch {
            AppLogLine("PiP", "audio session setup failed: \(error.localizedDescription)")
        }
        guard let window = Self.keyWindow() else {
            // A-L7: retry on a timer instead of waiting for the
            // next state change — a scene switch in this exact
            // instant used to kill the prepare for good.
            AppLogLine("PiP", "prepare aborted: no key window (retry \(prepareRetryCount + 1)/\(Self.maxPrepareRetries))")
            schedulePrepareRetry()
            return
        }
        // The host view sits ON SCREEN, topmost in the window
        // (build 10 fix, Grace's device verdict on builds 8–9:
        // the window never appeared). It used to be parked at
        // the very back of the window, fully covered by the app's
        // full-screen content: the system's automatic
        // inline-to-PiP hand-off only fires for a source that is
        // genuinely on screen, and the manual start raced the
        // background suspension from behind the same cover.
        // 1.0.4 / C6 (Grace, 2026-12-11): 1.0.3(3) hid this host
        // with isHidden = true and the floating window stopped
        // appearing entirely (log SkyAutoPiano-log-94eac49d:
        // pipeline healthy, readyForDisplay true, ioSurface
        // true, pipActive false throughout) — a hidden host
        // counts as "not on screen" for the automatic hand-off,
        // exactly the risk the 1.0.3(3) report had written down.
        // The host is now a 1×1 view in the corner: still on
        // screen, effectively invisible, no return to the visible
        // card. The 1×1 size only sizes the in-app host — the
        // PiP window renders its own 640×272 frame from the
        // layer, and the upright frame (1.0.3(3) item 1) is
        // untouched: sampleBuffer still draws without the flip.
        let host = PiPHostView(frame: CGRect(
            x: window.bounds.width - 2, y: window.bounds.height - 2,
            width: 1, height: 1))
        host.isUserInteractionEnabled = false
        window.addSubview(host)
        let layer = host.sampleLayer
        layer.videoGravity = .resizeAspect
        // No custom control timebase on the layer (build 14):
        // the layer's default clock IS the host clock, and every
        // sample is stamped with a host-clock read (pushFrame),
        // which is the shape that displays — CabinPlay's decoder
        // on this phone does exactly this and never touches
        // controlTimebase. The custom timebases this line tried
        // before both stayed black on device: a zero-based one
        // (build 10) stamps PTS 0.03, 1.38, 2.04… that the
        // out-of-process PiP renderer reads against the host
        // clock, where they are ancient and never presented — the
        // log showed every push enqueued, layer rendering, window
        // black; and a host-clock-based one (builds 8–9) never
        // agreed with the sample stamps at the start instant.
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        // The card is a live display, not a seekable video:
        // no scrubber timeline is owed to the system.
        controller.requiresLinearPlayback = false
        // The system hands the card to PiP on its own when the app
        // leaves the foreground — this automatic path is THE start
        // path. Asking manually from willResignActive /
        // didEnterBackground (builds 8–10) fires when the scene has
        // already left ForegroundActive, which is the canonical
        // -1001 refusal ("activation state other than
        // ForegroundActive, which is not allowed"); the
        // 2026-12-08 device log shows exactly that signature —
        // possible = true, layer rendering, refusal in the same
        // millisecond as the call.
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        hostView = host
        displayLayer = layer
        pipController = controller
        prepareRetryTimer?.invalidate()
        prepareRetryTimer = nil
        prepareRetryCount = 0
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
        contentLayerId = ObjectIdentifier(layer)
        readyForDisplayObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.AVSampleBufferDisplayLayerReadyForDisplayDidChange,
            object: layer, queue: .main
        ) { [weak layer] _ in
            AppLogLine("PiP", "readyForDisplay -> \(layer?.isReadyForDisplay ?? false)")
        }
        AppLogLine("PiP", "prepare diag: host \(host.frame) window \(window.bounds.size) layerBounds \(layer.bounds.size) layerId \(ObjectIdentifier(layer)) pipPossible \(controller.isPictureInPicturePossible)")
        AppLogLine("PiP", "prepared: host-clock PTS, layer status \(layer.status.rawValue)")
        refresh(pushAlways: true)
        startTicking()
    }

    private func teardown() {
        AppLogLine("PiP", "teardown")
        prepareRetryTimer?.invalidate()
        prepareRetryTimer = nil
        prepareRetryCount = 0
        layerObservation?.invalidate()
        layerObservation = nil
        if let observer = readyForDisplayObserver {
            NotificationCenter.default.removeObserver(observer)
            readyForDisplayObserver = nil
        }
        contentLayerId = nil
        tickTimer?.invalidate()
        tickTimer = nil
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        }
        pipController = nil
        displayLayer = nil
        hostView?.removeFromSuperview()
        hostView = nil
        lastContent = nil
        resolvedSong = nil
    }

    /// No manual start from here (or from didEnterBackground):
    /// by the time these notifications fire the scene has left
    /// ForegroundActive and a manual ask is refused on the spot
    /// (-1001, see prepareIfNeeded). The system's
    /// automatic-from-inline hand-off owns the start; these
    /// handlers only make sure everything is prepared and keep
    /// the audio session alive, and they log the scene state so
    /// the next diagnosis starts from evidence.
    private func appWillResignActive() {
        guard store?.pipEnabled == true else { return }
        let state = hostView?.window?.windowScene?.activationState.rawValue ?? -1
        AppLogLine("PiP", "willResignActive, scene activation state \(state)")
        if pipController == nil {
            prepareIfNeeded()
        }
        refresh(pushAlways: true)
    }

    private func appDidEnterBackground() {
        guard store?.pipEnabled == true else { return }
        AppLogLine("PiP", "didEnterBackground")
        if pipController == nil {
            prepareIfNeeded()
        }
        // A session that the system idled in the background can
        // starve the automatic hand-off; keep it active.
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    // MARK: - Refresh

    /// A-L7: one retry 2 s later, up to five attempts, for a
    /// prepare that aborted for want of a key window. The timer
    /// dies on teardown and on success; five failures in a row
    /// just stop retrying (the next state change or foreground
    /// return calls prepareIfNeeded again).
    private func schedulePrepareRetry() {
        guard prepareRetryTimer == nil, prepareRetryCount < Self.maxPrepareRetries else { return }
        prepareRetryCount += 1
        let timer = Timer(timeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prepareRetryTimer = nil
                self?.prepareIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        prepareRetryTimer = timer
    }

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
        // While the window is up, keep feeding it the current
        // frame even when nothing changed: a sample drought can
        // read as "playback ended" to the controller and get the
        // window dismissed (production PiP write-ups hit exactly
        // this; the one-second tick is close enough to their
        // 500 ms heartbeat).
        refresh(pushAlways: pipController?.isPictureInPictureActive == true)
    }

    /// Rebuilds the card from the freshest status. While playing
    /// a frame goes up on every call (the one-second tick); while
    /// paused or idle only a changed card is pushed.
    private func refresh(pushAlways: Bool) {
        let status = readStatus()
        // Paused means the engine player is genuinely paused
        // (build 16): idle is NOT paused — the card is a live
        // display in every state (playing walks the progress,
        // paused freezes it under a "Paused" line, idle shows
        // "Not Playing"), and the build-15 device log showed the
        // idle answer (true) with readyForDisplay false on every
        // push and a black window during a preview, while the
        // render, the layer identity and the whole PiP lifecycle
        // were healthy. CabinPlay's working PiP answers false
        // for its live stream. Keeping true for the genuinely
        // paused engine preserves the PiP chrome's play button,
        // so the window can still be resumed from it — the
        // always-false shape would have taken that away.
        let paused = status.state == "paused"
        if paused != pausedForDelegate {
            pausedForDelegate = paused
            // The system caches the delegate's answers; a state
            // change has to be announced or the PiP chrome (and
            // any pending start decision) keeps the stale one.
            pipController?.invalidatePlaybackState()
        }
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
            let duration = entry.map { resolve(entry: $0, status: status) }?.durationMs ?? 0
            // Wall-clock position (1.0.4(2)): advances only while
            // playing, freezes while paused, resets on song
            // change. One value drives both the bar and the left
            // time, so they can never disagree.
            let position = wallClockPosition(
                key: "\(status.queueIndex)|\(status.song)",
                state: status.state, durationMs: duration)
            var fraction: Double?
            if duration > 0 {
                fraction = min(1, Double(position) / Double(duration))
            }
            let elapsed = Self.formatTime(position)
            var left = elapsed
            if status.state == "paused" {
                left = "\(String(localized: "Paused")) · \(elapsed)"
            }
            return Content(
                title: status.song.isEmpty ? (entry?.name ?? "SkyAutoPiano") : status.song,
                elapsed: left,
                total: duration > 0 ? Self.formatTime(duration) : "",
                fraction: fraction)
        default:
            // Idle: the card says so, in the app's own words —
            // Grace, 2026-12-12: when nothing is playing the card
            // reads Not Playing, not the head of the queue. No
            // time, no bar, no next song, with or without a queue.
            resetClock()
            return Content(
                title: String(localized: "Not Playing"),
                elapsed: "",
                total: "",
                fraction: nil)
        }
    }

    /// Wall-clock position for the current song, in milliseconds.
    /// Playing advances it (banked + since-resume); paused banks
    /// the stretch so far and freezes; any other state resets the
    /// clock. A new song key resets to zero first. Clamped to the
    /// song length when known, so the bar and the left time — both
    /// read this one value — stay in step.
    private func wallClockPosition(key: String, state: String, durationMs: Int) -> Int {
        if key != clockSongKey {
            clockSongKey = key
            clockBaseMs = 0
            clockResumeAt = nil
        }
        let now = Date()
        switch state {
        case "playing":
            let resumeAt = clockResumeAt ?? now
            clockResumeAt = resumeAt
            let position = clockBaseMs + Int(now.timeIntervalSince(resumeAt) * 1000)
            return durationMs > 0 ? min(position, durationMs) : position
        case "paused":
            if let resumeAt = clockResumeAt {
                clockBaseMs += Int(now.timeIntervalSince(resumeAt) * 1000)
                clockResumeAt = nil
            }
            return durationMs > 0 ? min(clockBaseMs, durationMs) : clockBaseMs
        default:
            resetClock()
            return 0
        }
    }

    private func resetClock() {
        clockSongKey = nil
        clockBaseMs = 0
        clockResumeAt = nil
    }

    private func resolve(entry: QueueFileEntry, status: PianoPlayerStatus) -> ResolvedSong {
        let key = "\(status.queueIndex)|\(status.song)|\(queueCacheStamp)"
        if let resolvedSong, resolvedSong.key == key {
            return resolvedSong
        }
        // Only the length is needed (1.0.4(2)): the position is a
        // wall clock, so the note times are not kept — but the
        // length still comes from the latest note's song-time when
        // the entry carries inline notes.
        var duration = 0
        if let notes = entry.notes, !notes.isEmpty {
            var index = 0
            while index + 1 < notes.count {
                duration = max(duration, notes[index])
                index += 2
            }
        } else if let bid = entry.bid,
                  let libraryEntry = PreviewStore.shared.library.first(where: { $0.i == bid }) {
            duration = libraryEntry.d
        } else if let mid = entry.mid, let notes = mySongNotes(id: mid) {
            var index = 0
            while index + 1 < notes.count {
                duration = max(duration, notes[index])
                index += 2
            }
        }
        let resolved = ResolvedSong(key: key, durationMs: duration)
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
        // 1.0.4(2): minutes zero-padded like the seconds, so the
        // card reads 01:23 as the approved schematic shows (was
        // 1:23). PiP-local: only the card's time row uses this.
        return "\(String(format: "%02d", seconds / 60)):\(String(format: "%02d", seconds % 60))"
    }

    // MARK: - Rendering

    private func pushFrame(_ content: Content) {
        guard let layer = displayLayer else {
            AppLogLine("PiP", "push dropped: no layer")
            return
        }
        guard let image = Self.render(content) else {
            AppLogLine("PiP", "push dropped: render returned nil")
            return
        }
        // Mean brightness of the rendered card (build 15): the
        // card's dark-gray background plus white text reads
        // ~0.15–0.25; a 0.00 here proves the render path itself
        // produces black, which the push log alone cannot tell
        // apart from a presentation failure.
        let bright = String(format: "%.2f", Self.meanBrightness(of: image))
        // The layer state at push time, in one place: brightness,
        // readyForDisplay (the user-visible-content signal,
        // distinct from status), bounds, and both layer
        // identities — the one the ContentSource holds and the
        // one receiving the frames — plus the delegate's paused
        // answer (false before the window is up, the engine's
        // paused state once it is) next to the engine's paused
        // state itself.
        let delegatePaused = (pipController?.isPictureInPictureActive == true) && pausedForDelegate
        let diag = "bright \(bright), readyForDisplay \(layer.isReadyForDisplay), bounds \(Int(layer.bounds.width))x\(Int(layer.bounds.height)), layerId \(ObjectIdentifier(layer)), srcLayerId \(String(describing: contentLayerId)), delegatePaused \(delegatePaused), enginePaused \(pausedForDelegate)"
        // Stamped with a host-clock read (build 14): the layer
        // runs on its default host-clock timebase — no custom
        // control timebase — so a host-clock PTS is the same
        // timeline the PiP renderer reads, by construction.
        // This is CabinPlay's decoder shape. The zero-based
        // timebase stamps this line used before (PTS 0.03, 1.38,
        // 2.04…) are ancient on the host clock and never
        // presented: every push enqueued, layer rendering, window
        // black.
        let presentationTime = CMClockGetTime(CMClockGetHostTimeClock())
        let pts = String(format: "%.2f", presentationTime.seconds)
        let pipActive = pipController?.isPictureInPictureActive == true
        // Every push outcome lands in the log (build 6): builds
        // 4–5 flew blind here — the start succeeded and the layer
        // reported rendering while the window stayed black, and
        // nothing recorded whether frames were enqueued, dropped
        // or flushed after the start. Now each path says so.
        if layer.status == .failed {
            // A failed layer is flushed back to a working state,
            // then given the current frame.
            layer.flush()
            if let result = Self.sampleBuffer(from: image, presentationTime: presentationTime) {
                layer.enqueue(result.sample)
                AppLogLine("PiP", "push enqueued after flush (layer was failed), pts \(pts), pipActive \(pipActive), \(diag), ioSurface \(result.ioSurface)")
            } else {
                AppLogLine("PiP", "push dropped: sample creation failed after flush, pts \(pts), \(diag)")
            }
            return
        }
        if layer.isReadyForMoreMediaData {
            if let result = Self.sampleBuffer(from: image, presentationTime: presentationTime) {
                layer.enqueue(result.sample)
                AppLogLine("PiP", "push enqueued, pts \(pts), pipActive \(pipActive), \(diag), ioSurface \(result.ioSurface)")
            } else {
                AppLogLine("PiP", "push dropped: sample creation failed, pts \(pts), \(diag)")
            }
            return
        }
        // Not ready. A heartbeat push before the start is safe to
        // drop (the build-9 lesson: flushing in the start window
        // throws away the readiness the system is waiting to see).
        // But a CHANGED card, or any push while the window is up,
        // must not be lost — flush the held frame and enqueue the
        // new one, or the window can sit on a stale (or expired)
        // frame forever.
        if pipActive || content != lastContent {
            layer.flush()
            if let result = Self.sampleBuffer(from: image, presentationTime: presentationTime) {
                layer.enqueue(result.sample)
                AppLogLine("PiP", "push enqueued after flush (layer not ready), pts \(pts), pipActive \(pipActive), \(diag), ioSurface \(result.ioSurface)")
            } else {
                AppLogLine("PiP", "push dropped: sample creation failed after not-ready flush, pts \(pts), \(diag)")
            }
            return
        }
        AppLogLine("PiP", "push dropped: layer not ready, pts \(pts), pipActive \(pipActive), \(diag)")
    }

    /// The card, drawn for the small window (1.0.4(2): title 42
    /// centered, time row split elapsed-left / total-right, thin
    /// progress bar; no next-song line; idle is a single centered
    /// "Not Playing"). Coordinates are the schematic's
    /// (mockups/pip/pip-schematic-v1.png): canvas 640x272.
    private static func render(_ content: Content) -> CGImage? {
        let size = frameSize
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1).setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: size)).fill()
            let centeredParagraph = NSMutableParagraphStyle()
            centeredParagraph.alignment = .center
            centeredParagraph.lineBreakMode = .byTruncatingTail
            let plainParagraph = NSMutableParagraphStyle()
            plainParagraph.lineBreakMode = .byTruncatingTail
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 42, weight: .semibold),
                .foregroundColor: UIColor.white,
                .paragraphStyle: centeredParagraph,
            ]
            let lineAttributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .regular),
                .foregroundColor: UIColor.white.withAlphaComponent(0.62),
                .paragraphStyle: plainParagraph,
            ]
            if content.elapsed.isEmpty && content.total.isEmpty && content.fraction == nil {
                // Idle: the single line sits centered both ways
                // (schematic: 42pt title in a 584x52 box at y=110).
                NSAttributedString(string: content.title, attributes: titleAttributes)
                    .draw(in: CGRect(x: 28, y: 110, width: 584, height: 52))
                return
            }
            NSAttributedString(string: content.title, attributes: titleAttributes)
                .draw(in: CGRect(x: 28, y: 58, width: 584, height: 52))
            if !content.elapsed.isEmpty {
                NSAttributedString(string: content.elapsed, attributes: lineAttributes)
                    .draw(in: CGRect(x: 28, y: 134, width: 584, height: 38))
            }
            if !content.total.isEmpty {
                let total = NSAttributedString(string: content.total, attributes: lineAttributes)
                let width = total.size().width
                total.draw(in: CGRect(x: 28 + 584 - width, y: 134, width: width, height: 38))
            }
            if let fraction = content.fraction {
                let track = CGRect(x: 28, y: 204, width: 584, height: 6)
                UIColor.white.withAlphaComponent(0.22).setFill()
                UIBezierPath(roundedRect: track, cornerRadius: 3).fill()
                let filledWidth = max(6, track.width * CGFloat(min(1, max(0, fraction))))
                UIColor.systemBlue.setFill()
                UIBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY, width: filledWidth, height: track.height), cornerRadius: 3).fill()
            }
        }
        return image.cgImage
    }

    /// Mean luminance of a rendered card, 0 = pure black
    /// (build 15): an 8×8 downsample is enough to tell a black
    /// frame from the card, and it costs nothing at one push a
    /// second. -1 means the probe itself failed.
    private static func meanBrightness(of image: CGImage) -> Double {
        let size = 8
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else {
            return -1
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let data = context.data else { return -1 }
        let bytes = data.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var sum = 0.0
        for i in 0 ..< size * size {
            sum += 0.2126 * Double(bytes[i * 4])
                + 0.7152 * Double(bytes[i * 4 + 1])
                + 0.0722 * Double(bytes[i * 4 + 2])
        }
        return sum / Double(size * size) / 255.0
    }

    private static func sampleBuffer(from image: CGImage, presentationTime: CMTime) -> (sample: CMSampleBuffer, ioSurface: Bool)? {
        let width = image.width
        let height = image.height
        // 1.0.3(2): IOSurface backing. The PiP window renders
        // out-of-process, and only an IOSurface-backed buffer
        // can cross into it; without this key the buffer is not
        // guaranteed IOSurface-backed. This is the remaining
        // structural difference with CabinPlay (whose frames are
        // VideoToolbox-decoded, hence IOSurface-backed by
        // construction) after timebase/PTS was ruled out by the
        // Apple docs (nil controlTimebase = host-clock timeline;
        // DisplayImmediately bypasses timestamps) and paused was
        // disproven on device (delegatePaused false, still black).
        let attributes: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]
        var pixelBuffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            attributes as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
            let buffer = pixelBuffer else {
            AppLogLine("PiP", "sampleBuffer failed: pixel buffer")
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
            AppLogLine("PiP", "sampleBuffer failed: bitmap context")
            return nil
        }
        // 1.0.3(3): no vertical flip here. translate+scale(1,-1)
        // is the textbook correction for producing a CGImage /
        // UIImage (which reads row 0 as the top row), but a video
        // frame already reads row 0 as the top row — with the flip
        // the frame came out upside-down on device (1.0.3(2):
        // title at the bottom, "Next:" at the top, every glyph
        // inverted; a top-bottom flip of the device screenshot
        // reads exactly upright, a 180° rotation does not). The
        // CGImage from render() is upright, so it draws upright
        // as-is. meanBrightness reads that same CGImage, so it
        // is unaffected by this change.
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var formatDescription: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer,
            formatDescriptionOut: &formatDescription) == noErr,
            let format = formatDescription else {
            AppLogLine("PiP", "sampleBuffer failed: format description")
            return nil
        }
        // The duration is the frame's LIFE on the layer's
        // timeline. Build 6–8 used .positiveInfinity here and
        // the window stayed black on device while the log showed
        // every push enqueued: the layer never presented a frame.
        // The working references all disagree with that shape —
        // CabinPlay's decoder (which displays on this phone)
        // uses .invalid, the Sylar custom-content PiP uses a
        // finite 1s. .invalid means "no duration given": the
        // layer shows the frame until its replacement arrives,
        // which is exactly how the next 1s push replaces it
        // while the app is awake, and a suspended app leaves
        // the last card up instead of a black rectangle.
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard withUnsafePointer(to: &timing, { pointer in
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                sampleTiming: pointer, sampleBufferOut: &sample)
        }) == noErr,
            let sample else {
            AppLogLine("PiP", "sampleBuffer failed: sample creation")
            return nil
        }
        // DisplayImmediately: the layer shows this frame at
        // once, whatever its timestamp says. Builds 6–8
        // deliberately left it off and the window stayed black
        // while every push enqueued — the layer took the frames
        // and never presented one. CabinPlay's decoder (which
        // displays on this phone) sets this flag on every frame,
        // and the display-order answer for exactly this symptom
        // says the same: our frames arrive in display order, one
        // newer than the last, so showing each at once IS the
        // live update — the card stays real-time, never a still.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return (sample, CVPixelBufferGetIOSurface(buffer) != nil)
    }
}

/// The layer's host: a 1×1 view in the key window's corner
/// while the switch is on (1.0.4 / C6: the 120×51 corner card
/// went in 1.0.3(3), then isHidden = true broke the automatic
/// hand-off entirely) — the system's inline-to-PiP hand-off
/// needs the display layer genuinely on screen (build 10 fix).
/// The 1×1 size only sizes the in-app host; the PiP window
/// renders its own 640×272 frame from the layer.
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
        // The failure REASON is the field that carries the actual
        // diagnosis (the canonical -1001 reports name the scene
        // state in it) — builds 8–10 logged only the description,
        // which is the same generic sentence every time.
        let failureReason = nsError.localizedFailureReason ?? "-"
        AppLogLine("PiP", "failedToStart: \(reason) | failureReason: \(failureReason) | (\(nsError.domain) \(nsError.code)) userInfo: \(nsError.userInfo)")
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
        // The moment the window is up, put a fresh frame on the
        // layer and record the layer's state (build 6): builds
        // 4–5 proved the start succeeds; what the layer holds
        // afterwards is what the next diagnosis needs.
        Task { @MainActor in
            AppLogLine("PiP", "didStart: layer status \(self.displayLayer?.status.rawValue ?? -1), pushing fresh frame")
            self.refresh(pushAlways: true)
        }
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
            } else if playing, state == "idle" {
                // A-L2 (D13: start the current song): idle used to
                // be an undefined cell of this state machine — the
                // PiP play key did nothing. playOrPauseResume's
                // default branch sends "play", the same as the
                // in-app default.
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
        // reason about instead. CabinPlay's working shape starts
        // at .negativeInfinity (a live stream has no defined
        // start); the .zero start this line used before put the
        // window's clock at the wrong end of the range.
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        // The pre-start query must answer false: this callback is
        // invoked before PiP starts, and returning true there
        // prevents the window from launching at all (Alibaba's
        // PiP integration reference states it flatly). Our
        // 2026-12-08 device log failed in exactly that shape —
        // idle player, paused = true, instant -1001. Once the
        // window is up, the engine's real state takes over
        // (announced via invalidatePlaybackState whenever it
        // flips) — and idle counts as not paused (build 16,
        // see refresh()): during a preview the engine is idle,
        // the card is live, and the build-15 log showed the idle
        // answer true with readyForDisplay false on every push.
        // CabinPlay's working PiP answers false for its live
        // stream with the same infinite live time range.
        if !pictureInPictureController.isPictureInPictureActive {
            return false
        }
        return pausedForDelegate
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        AppLogLine("PiP", "renderSize \(newRenderSize.width)x\(newRenderSize.height)")
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }
}
#endif
