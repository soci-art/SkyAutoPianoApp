import Combine
import Foundation
import LibSwipt
import SwiftUI
import UIKit
#if os(iOS)
import AVKit
#endif

/// Wire shapes for the bundled piano engine's actions and files.
/// The JSON contract is the one the embedded page has always used:
/// inputs are `JSON.stringify(value ?? null)`, outputs are the JSON
/// encoding of the action's return value (see the runtime's `call`).
struct PianoCalibration: Codable, Equatable {
    var x0: Double
    var y0: Double
    var dx: Double
    var dy: Double

    var summary: String {
        "\(Int(x0.rounded()))/\(Int(y0.rounded()))/\(Int(dx.rounded()))/\(Int(dy.rounded()))"
    }
}

struct PianoStatusView: Decodable {
    var state: String
    var song: String
    var queueIndex: Int
    var queueTotal: Int
    var notesPlayed: Int
    var speed: Double
    var feedVersion: String?
    var heartbeatAge: Double?
    var calibrated: Bool
    var calText: String
    /// Recognition completeness of the saved calibration
    /// (engine 0.4.5): how many of the 15 keys were truly
    /// measured when it was saved, and which 1-based keys were
    /// not. calFound is nil for a calibration saved before
    /// completeness was recorded — unverified, never "complete".
    var calFound: Int?
    var calMissing: [Int]
    var log: [String]
}

/// calibration.json in the engine's data directory: the saved
/// key positions plus, since engine 0.4.5, the 1-based numbers
/// of the keys recognition truly measured. Read directly by the
/// native layer so the calibration state shows with or without
/// a tunnel connection.
struct PianoCalibrationFile: Decodable, Equatable {
    var x0: Double
    var y0: Double
    var dx: Double
    var dy: Double
    var foundKeys: [Int]?
}

/// The status file the resident service writes (storage.ts
/// PlayerStatus). The native layer only reads it.
struct PianoPlayerStatus: Decodable, Equatable {
    var state: String = "idle"
    var song: String = ""
    var queueIndex: Int = 0
    var queueTotal: Int = 0
    var notesPlayed: Int = 0
    var speed: Double = 1
    var lastCmd: String = ""
    var heartbeat: Double = 0
    var log: [String] = []
    /// 1-based position of the song that plays next (0 = none);
    /// in shuffle mode this is the engine's real pick, since the
    /// queue list itself stays alphabetical.
    var nextIndex: Int = 0
}

struct PianoSongEntry: Decodable, Identifiable {
    var id: String
    var name: String
    var meta: String
    var section: String?
}

struct PianoSongList: Decodable {
    var total: Int
    var entries: [PianoSongEntry]
    var libtotal: Int?
}

struct PianoQueueEntry: Decodable, Equatable {
    var name: String
    var meta: String
    /// Per-song speed gear (engine 0.4.5): 0.8 / 1 / 1.25, or
    /// 0 = follow the global speed.
    var gear: Double = 0

    /// Identity for the row's preview button state (fix ⑱). The
    /// same song added twice shares one preview state — it is the
    /// same song, so the shared state is honest.
    var previewID: String { "\(name)|\(meta)" }
}

struct PianoQueueView: Decodable, Equatable {
    var entries: [PianoQueueEntry] = []
    var state: String = "idle"
    var song: String = ""
    var mode: String = "normal"
}

struct PianoRecognizeResult: Decodable {
    var text: String
    var fit: PianoCalibration?
    /// 1-based key numbers: truly measured / lattice-inferred /
    /// not found at all (engine 0.4.5).
    var foundKeys: [Int]
    var synthKeys: [Int]
    var missingKeys: [Int]
}

struct PianoHotRow: Equatable, Codable {
    var name: String
    var meta: String
    var bid: Int
}

/// Native bridge to the bundled piano engine (NATIVE-PLAN §1): every
/// command and query goes through `Platform.callAction` with the app
/// caller, playback state is read straight from the service's status
/// file, and the service itself is switched on by the host — the UI
/// has no service switch and no "loading" placeholder.
@available(iOS 17.4, *)
@MainActor
final class PianoStore: ObservableObject {
    static let shared = PianoStore()

    static let pipEnabledKey = "piano.pipEnabled"
    static let autoSwipeKey = "piano.autoSwipeBanner"
    private static let hotCacheKey = "piano.hotCache"
    private static let dndShownKey = "piano.dndReminderShown"

    @Published private(set) var player = PianoPlayerStatus()
    @Published private(set) var statusView: PianoStatusView?
    @Published private(set) var speed: Double = 1
    @Published private(set) var queue = PianoQueueView()
    @Published private(set) var mineTotal = 0
    /// A-L12: bumped on every successful my-library refresh,
    /// even when the total did not move — re-importing a song
    /// that is already there changes its content, not its count,
    /// and the list page watches this token (not the total) to
    /// reload.
    @Published private(set) var mineRefreshToken = 0
    @Published private(set) var hotDate: String?
    @Published private(set) var hotRows: [PianoHotRow] = []
    /// Set when the latest chart refresh could not produce a new
    /// chart; the rows on screen are then the cached ones from the
    /// last success, and the page says so (§2 item 10).
    @Published private(set) var hotRefreshFailed = false
    @Published private(set) var serviceFailed = false
    @Published private(set) var vpnInstalled = false
    @Published var report: AlertState?
    @Published var recognizeText: String?
    @Published var pendingFit: PianoCalibration?
    /// The truly-measured keys of the pending recognition
    /// result; saved together with the fit so the calibration
    /// carries its completeness record (engine 0.4.5).
    @Published private(set) var pendingFoundKeys: [Int] = []
    @Published private(set) var dndReminderPending = false
    @Published private(set) var isBusy = false

    /// Picture-in-picture switch: UserDefaults is the only source of
    /// truth (§2 item 16 memory spec) — the display value is read
    /// from there and written straight back, never reset by reloads.
    @Published var pipEnabled: Bool = UserDefaults.standard.bool(forKey: PianoStore.pipEnabledKey) {
        didSet {
            UserDefaults.standard.set(pipEnabled, forKey: Self.pipEnabledKey)
            AppLogLine("PiP", "switch \(pipEnabled ? "on" : "off")")
        }
    }

    /// Whether this device can run PiP at all. The switch is disabled
    /// when it cannot, so "on" never means nothing happens.
    var pipSupported: Bool {
        #if os(iOS)
        AVPictureInPictureController.isPictureInPictureSupported()
        #else
        false
        #endif
    }

    #if os(iOS)
    /// The picture-in-picture controller (build 8): created once
    /// at first start, then kept for the app's lifetime — it
    /// follows the switch and the player across tab switches and
    /// backgrounding, long past this page's own lifecycle.
    private var pipController: PianoPiPController?
    #endif

    /// "Swipe the banner away and resume": UserDefaults is the
    /// source, the engine's settings.json is a write-through copy
    /// (§2 memory spec at the end of §2).
    @Published private(set) var autoSwipe: Bool = UserDefaults.standard.bool(forKey: PianoStore.autoSwipeKey)

    private var started = false
    private var pollingTask: Task<Void, Never>?
    private var watchSource: DispatchSourceFileSystemObject?
    private var watchFD: Int32 = -1
    private var seenLogLines: [String] = []

    private init() {
        // First frame: paint from the last status file the service
        // left behind, so the home page never opens on a blank
        // "reading" state (§3).
        if let status = Self.readPlayerStatus() {
            player = status
            seenLogLines = status.log
        }
        if let view = Self.readQueueFile() {
            queue = view
        }
        loadHotCache()
    }

    // MARK: - Lifecycle

    /// Called when the native home appears: installs the bundled
    /// engine if needed, switches its service on unconditionally
    /// (§3), aligns the remembered settings and starts watching the
    /// status file.
    func start() async {
        // The PiP controller is created here, before any await
        // (build 16): it used to be created at the end of
        // start(), after awaits that block 12–16 s while the
        // engine is unreachable — and the switch's $pipEnabled
        // sink (the only path to prepareIfNeeded) does not exist
        // until the controller does, so the switch did nothing
        // at all in that window (build-15 log 2026-12-10
        // 19:20:07–19:20:31: four toggles, zero prepare). The
        // home is on screen when start runs, so the key window
        // is there.
        #if os(iOS)
        if pipController == nil {
            pipController = PianoPiPController(store: self)
        }
        #endif
        refreshVPNInstalled()
        // A-G1 / A-G2 (1.0.4): the database could not be opened
        // and the app is running on a throwaway in-memory one —
        // say so once, instead of silently running empty.
        if let reason = AppDatabase.degradedReason {
            AppDatabase.clearDegradedReason()
            report = AlertState(
                title: String(localized: "Database Unavailable"),
                message: reason)
        }
        if !started {
            started = true
            let info = Bundle.main.infoDictionary
            let os = ProcessInfo.processInfo.operatingSystemVersion
            AppLogLine("App", "start — SkyAutoPiano \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")), iOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
            await SwipletStore.shared.installBundledSwipletIfNeeded()
            await ensureServiceEnabled()
            await alignAutoSwipe()
            refreshCalibrationFile()
            await refreshStatusView()
            await refreshQueue()
            await refreshMineTotal()
            PreviewStore.shared.loadDataIfNeeded()
        }
        startWatching()
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        stopWatching()
    }

    func refreshVPNInstalled() {
        if let url = URL(string: "localdevvpn://") {
            vpnInstalled = UIApplication.shared.canOpenURL(url)
        }
    }

    private func ensureServiceEnabled() async {
        let id = SwipletStore.bundledID
        guard SwipletStore.shared.directories[id] != nil else { return }
        if !SwipletStore.shared.service(of: id).enabled {
            do {
                try await SwipletStore.shared.setServiceEnabled(id, true)
            } catch {
                // A-L13: a failed service start used to leave no
                // trace in the exported app log at all.
                AppLogLine("Service", "enable service failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Status file

    private static func statusFileURL() -> URL? {
        SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID)?
            .appendingPathComponent("status.json")
    }

    private static func readPlayerStatus() -> PianoPlayerStatus? {
        guard let url = statusFileURL(),
              let data = try? Data(contentsOf: url),
              let status = try? JSONDecoder().decode(PianoPlayerStatus.self, from: data) else {
            return nil
        }
        return status
    }

    private static func readQueueFile() -> PianoQueueView? {
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID) else { return nil }
        struct FileEntry: Decodable {
            var name: String
            var notes: [Int]?
            var noteCount: Int?
            var gear: Double?
        }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("queue.json")),
              let entries = try? JSONDecoder().decode([FileEntry].self, from: data) else {
            return nil
        }
        var mode = "normal"
        if let modeData = try? Data(contentsOf: directory.appendingPathComponent("queuemode.json")),
           let object = try? JSONSerialization.jsonObject(with: modeData) as? [String: Any],
           let value = object["mode"] as? String {
            mode = value
        }
        return PianoQueueView(
            entries: entries.map { PianoQueueEntry(name: $0.name, meta: "\($0.noteCount ?? ($0.notes?.count ?? 0) / 2) 音", gear: $0.gear ?? 0) },
            mode: mode)
    }

    private func startWatching() {
        if pollingTask == nil {
            pollingTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.pollStatusFile()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        guard watchSource == nil,
              let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID) else { return }
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchFD = fd
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            self?.pollStatusFile()
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watchSource = source
    }

    private func stopWatching() {
        watchSource?.cancel()
        watchSource = nil
        watchFD = -1
    }

    private func pollStatusFile() {
        refreshCalibrationFile()
        if let status = Self.readPlayerStatus(), status != player {
            let oldLog = player.log
            player = status
            checkLogForReminders(oldLog: oldLog, newLog: status.log)
        }
        // The fault banner (§3) shows only when the heartbeat has
        // gone stale *and* the core reports the service as failed.
        let service = SwipletStore.shared.service(of: SwipletStore.bundledID)
        let heartbeatAge = player.heartbeat > 0 ? Date().timeIntervalSince1970 * 1000 - player.heartbeat : 0
        serviceFailed = service.enabled && service.status == .failed && heartbeatAge > 30_000
    }

    /// Spec item 26 / §2 item 18: the engine leaves the one-time
    /// Focus-mode reminder as a recognizable line in the status log;
    /// the native layer turns it into a native alert, once.
    private func checkLogForReminders(oldLog: [String], newLog: [String]) {
        guard !UserDefaults.standard.bool(forKey: Self.dndShownKey) else { return }
        let fresh = newLog.filter { !oldLog.contains($0) }
        if fresh.contains(where: { $0.contains("先开专注模式") }) {
            dndReminderPending = true
        }
    }

    func dismissDNDReminder() {
        dndReminderPending = false
        UserDefaults.standard.set(true, forKey: Self.dndShownKey)
    }

    // MARK: - Action bridge

    private func callRaw(_ action: String, inputJSON: String) async throws -> String {
        do {
            return try await Platform.shared.callAction(
                SwipletStore.bundledID, action: action, input: inputJSON,
                caller: LibSwiptCallerApp, dialogs: .app)
        } catch {
            // Every engine failure, whatever the caller, leaves a
            // line in the app log (Grace, 2026-12-07).
            AppLogLine("Engine", "\(action) failed: \(error.localizedDescription)")
            throw error
        }
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else {
            return "null"
        }
        return text
    }

    private static func decodeString(_ output: String) -> String {
        if let value = try? JSONDecoder().decode(String.self, from: Data(output.utf8)) {
            return value
        }
        return output
    }

    private static func decode<T: Decodable>(_ type: T.Type, from output: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(output.utf8))
    }

    /// A report (plain-text) action with no input.
    private func callReport(_ action: String) async throws -> String {
        Self.decodeString(try await callRaw(action, inputJSON: "null"))
    }

    /// A report action with a string input.
    private func callReport(_ action: String, input: String) async throws -> String {
        Self.decodeString(try await callRaw(action, inputJSON: Self.encode(input)))
    }

    /// Runs a tap-and-wait action and reports its text (or its
    /// failure) as a dialog, following the standing result-feedback
    /// rule. Silent actions use the dedicated methods below instead.
    /// A tap that lands while another action is running is NEVER
    /// dropped silently (build 12: Grace tapped a .json and got
    /// nothing at all) — it gets a busy dialog instead.
    func run(_ title: String, _ body: @escaping () async throws -> String?) {
        guard !isBusy else {
            report = AlertState(
                title: title,
                message: String(localized: "The app is busy. Try again in a moment."))
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                if let message = try await body(), !message.isEmpty {
                    report = AlertState(title: title, message: message)
                }
            } catch {
                report = AlertState(title, error: error)
            }
        }
    }

    // MARK: - Status / calibration (low frequency)

    func refreshStatusView() async {
        guard let output = try? await callRaw("status", inputJSON: "null"),
              let view = Self.decode(PianoStatusView.self, from: output) else { return }
        statusView = view
        // A-M5: the engine's speed reaches here unclamped, unlike
        // setSpeed's 0.5–2.0. A 0 or negative speed froze the
        // preview position forever (ended never fires). Clamp to
        // the same range; a non-finite value falls back to 1.
        speed = view.speed.isFinite ? min(2, max(0.5, view.speed)) : 1
    }

    /// The saved calibration, read straight from calibration.json
    /// in the engine's data directory. The calibration section
    /// used to take these from the engine's status action, which
    /// only answers while the service and its connection are up —
    /// with the tunnel down the section showed nothing, as if no
    /// calibration were saved (Grace, 2026-12-07: the state must
    /// show whether a calibration is really saved, tunnel or no
    /// tunnel). The file is the ground truth: it exists exactly
    /// when a calibration is saved. Once it has been read, it —
    /// not the action — decides what the section shows.
    @Published private(set) var calFile: PianoCalibrationFile?
    private var calFileLoaded = false
    private var calFileStamp = ""

    func refreshCalibrationFile() {
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID) else { return }
        let url = directory.appendingPathComponent("calibration.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(attributes?[.size] as? NSNumber ?? 0)"
        guard stamp != calFileStamp else { return }
        calFileStamp = stamp
        calFileLoaded = true
        if let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(PianoCalibrationFile.self, from: data) {
            calFile = file
        } else {
            calFile = nil
        }
    }

    var calibrated: Bool {
        calFileLoaded ? calFile != nil : (statusView?.calibrated ?? false)
    }
    var calText: String {
        if calFileLoaded {
            guard let file = calFile else { return "" }
            return [file.x0, file.y0, file.dx, file.dy]
                .map(Self.calNumberText).joined(separator: "/")
        }
        return statusView?.calText ?? ""
    }
    /// How many of the 15 keys were truly measured when the
    /// saved calibration was recognized; nil = the saved
    /// calibration predates completeness records (unverified).
    var calFound: Int? {
        if calFileLoaded { return calFile?.foundKeys?.count }
        return statusView?.calFound
    }
    /// 1-based numbers of the keys the saved calibration did
    /// not truly measure (empty when complete or unverified).
    var calMissing: [Int] {
        if calFileLoaded {
            guard let found = calFile?.foundKeys else { return [] }
            return (1...15).filter { !found.contains($0) }
        }
        return statusView?.calMissing ?? []
    }

    /// JS template semantics for the coordinate line: whole
    /// numbers print without a fraction (300, not 300.0).
    private static func calNumberText(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    /// A PiP start failure, surfaced by the PiP controller
    /// through the app's one dialog channel. It is set while the
    /// user is in the game and simply waits for their return.
    func surfacePiPProblem(_ message: String) {
        AppLogLine("PiP", "problem surfaced: \(message)")
        report = AlertState(title: String(localized: "Picture in Picture"), message: message)
    }

    /// Recognition results land in a sheet (§2 item 4/5): the text,
    /// the fitted positions when there are any, and Save / Discard.
    /// A tap that lands while another action is running gets a
    /// busy dialog, never a silent drop (build 12).
    func recognize() {
        guard !isBusy else {
            report = AlertState(
                title: String(localized: "Recognize Key Positions"),
                message: String(localized: "The app is busy. Try again in a moment."))
            return
        }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let output = try await callRaw("recognize", inputJSON: "null")
                guard let result = Self.decode(PianoRecognizeResult.self, from: output) else {
                    AppLogLine("Recognize", "engine returned undecodable output")
                    report = AlertState(
                        title: String(localized: "Recognize Key Positions"),
                        message: String(localized: "Recognition failed and returned nothing. Go back to the game, make sure all 15 keys are fully on screen, then try again."))
                    return
                }
                pendingFit = result.fit
                pendingFoundKeys = result.foundKeys
                recognizeText = result.text
                AppLogLine("Recognize", "found \(result.foundKeys.count)/15, fit \(result.fit == nil ? "none" : "yes")")
            } catch {
                report = AlertState(String(localized: "Recognize Key Positions"), error: error)
            }
        }
    }

    func savePendingCalibration() {
        guard let fit = pendingFit else { return }
        let foundKeys = pendingFoundKeys
        // A-L11: the sheet used to close (recognizeText = nil)
        // BEFORE run()'s isBusy check, so a save tapped while
        // "Recognize Again" was running closed the sheet and
        // dropped the old result even though the save never ran.
        // The close now lives inside run()'s body, which only
        // executes once the busy check has passed.
        run(String(localized: "Save Calibration")) {
            self.recognizeText = nil
            struct SaveInput: Encodable {
                var x0: Double
                var y0: Double
                var dx: Double
                var dy: Double
                var foundKeys: [Int]
            }
            let input = SaveInput(x0: fit.x0, y0: fit.y0, dx: fit.dx, dy: fit.dy, foundKeys: foundKeys)
            let message = Self.decodeString(try await self.callRaw("savecal", inputJSON: Self.encode(input)))
            AppLogLine("Calibration", "saved \(fit.x0)/\(fit.y0)/\(fit.dx)/\(fit.dy), found \(foundKeys.count)/15")
            self.pendingFit = nil
            self.pendingFoundKeys = []
            self.refreshCalibrationFile()
            await self.refreshStatusView()
            return message
        }
    }

    func discardPendingCalibration() {
        pendingFit = nil
        pendingFoundKeys = []
        recognizeText = nil
        report = AlertState(
            title: String(localized: "Recognize Key Positions"),
            message: String(localized: "The recognition result was discarded; the positions were not changed."))
    }

    // MARK: - Transport (silent on success, §2 item 13/15 pattern)

    /// A-M1 / A-M2 (D12: the second tap gets the busy prompt,
    /// exactly like run()): the transport actions used to fire
    /// bare Tasks with no isBusy check, so a fast double-tap
    /// sent two pauseresume / entergame commands — the second
    /// one undoing the first.
    private func busyGuard(title: String) -> Bool {
        guard !isBusy else {
            report = AlertState(
                title: title,
                message: String(localized: "The app is busy. Try again in a moment."))
            return false
        }
        return true
    }

    func playOrPauseResume() {
        guard busyGuard(title: String(localized: "Playback")) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                switch player.state {
                case "playing", "paused":
                    _ = try await callReport("pauseresume")
                    AppLogLine("Play", "pause/resume tapped, state was \(player.state), song \(player.song)")
                default:
                    _ = try await callReport("play")
                    AppLogLine("Play", "play tapped, song \(player.song)")
                }
                pollStatusFile()
            } catch {
                report = AlertState(String(localized: "Playback"), error: error)
            }
        }
    }

    func next() {
        guard busyGuard(title: String(localized: "Next Song")) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await callReport("next")
                AppLogLine("Play", "next tapped, song was \(player.song)")
                pollStatusFile()
            } catch {
                report = AlertState(String(localized: "Next Song"), error: error)
            }
        }
    }

    /// Console (build 12): "Enter the Game" jumps to Sky and does
    /// NOT start playback — only the dot's start/pause gesture
    /// starts playback. The app has no bundle-ID launch API, so this
    /// goes through the engine's entergame action, which reuses the
    /// play path's own launchSky (host launches by bundle ID).
    /// Silent on success; the engine's own message is the dialog
    /// when Sky cannot be opened.
    func enterGame() {
        guard busyGuard(title: String(localized: "Enter the Game")) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let message = Self.decodeString(try await callRaw("entergame", inputJSON: "null"))
                AppLogLine("Play", "enter game: \(message)")
                if !message.hasPrefix("已切到光遇") {
                    report = AlertState(
                        title: String(localized: "Enter the Game"),
                        message: message)
                }
            } catch {
                report = AlertState(String(localized: "Enter the Game"), error: error)
            }
        }
    }

    /// Tap-to-play from the playlist (engine 0.4.7): the tapped
    /// entry becomes the current song — a full play start when
    /// idle, a jump when something is already playing. Silent on
    /// success like the rest of the transport; the status line
    /// and the row's Now Playing capsule show the result.
    func playQueue(at index: Int) {
        guard busyGuard(title: String(localized: "Playback")) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await callRaw("queueplay", inputJSON: Self.encode(index))
                let name = queue.entries.indices.contains(index) ? queue.entries[index].name : "?"
                AppLogLine("Play", "queueplay index \(index): \(name)")
                pollStatusFile()
            } catch {
                report = AlertState(String(localized: "Playback"), error: error)
            }
        }
    }

    func stopPlayback() {
        guard busyGuard(title: String(localized: "Stop")) else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                _ = try await callReport("stop")
                AppLogLine("Play", "stop tapped, song was \(player.song)")
                pollStatusFile()
            } catch {
                report = AlertState(String(localized: "Stop"), error: error)
            }
        }
    }

    /// Play-mode switch (acceptance fix ③+⑤): the mode is a
    /// playback state only. Since engine 0.4.7 neither direction
    /// touches the queue: the list stays alphabetical, and in
    /// shuffle mode the service picks the next song at random
    /// from its own in-memory bag. The switch never rebuilds the
    /// queue and is silent on success. There is no mode switch in
    /// the UI (build 8 removed the mode boxes); the only caller
    /// is refreshQueue's default enforcement below.
    func setPlayMode(_ mode: String) {
        guard mode != queue.mode else { return }
        // A-M1: the mode switch also goes through the engine, so
        // it joins the same mutual exclusion — but silently: this
        // is also called by refreshQueue's shuffle auto-fix, which
        // must never pop a busy dialog on its own.
        guard !isBusy else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                let output = try await callRaw("setplaymode", inputJSON: Self.encode(mode))
                if let view = Self.decode(PianoQueueView.self, from: output) {
                    queue = view
                }
                AppLogLine("Play", "mode -> \(mode)")
            } catch {
                report = AlertState(String(localized: "Playback"), error: error)
            }
        }
    }

    // MARK: - Speed

    func setSpeed(_ value: Double) {
        let clamped = min(2, max(0.5, (value * 20).rounded() / 20))
        Task {
            do {
                // A-L6: String(format:) follows the device locale —
                // in a comma-decimal locale this sent "1,25" and
                // the engine's parseFloat silently read it as 1.
                // POSIX locale pins the decimal point.
                _ = try await callReport("setspeed", input: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), clamped))
                speed = clamped
                AppLogLine("Play", "speed -> \(clamped)")
            } catch {
                report = AlertState(String(localized: "Speed"), error: error)
            }
        }
    }

    // MARK: - Import

    func importFromClipboard() {
        run(String(localized: "Clipboard Import")) {
            let message = try await self.callReport("clipboard")
            AppLogLine("Import", "clipboard: \(message)")
            await self.refreshMineTotal()
            return message
        }
    }

    /// The local-file import no longer goes through the engine's
    /// pickfile action — that path popped the host's pick-a-file
    /// form and reported "the selection was cancelled" afterwards.
    /// The native side now opens the system document picker itself
    /// (JSON or TXT — a .txt holds the same Sky Studio JSON text)
    /// and hands the picked file's raw bytes to the engine's
    /// importfile action as base64, where they run through the
    /// same decode / parse / import path pickfile uses. Cancelling
    /// the picker never reaches this method, so a cancel stays
    /// silent; every other outcome reports a dialog (build 12).
    func importFileData(name: String, data: Data) {
        struct FileImport: Encodable { var name: String; var data: String }
        run(String(localized: "File Import")) {
            let message = Self.decodeString(try await self.callRaw(
                "importfile",
                inputJSON: Self.encode(FileImport(name: name, data: data.base64EncodedString()))))
            AppLogLine("Import", "file \(name) (\(data.count) bytes): \(message)")
            await self.refreshMineTotal()
            return message
        }
    }

    /// The picker produced a URL but reading it failed — a real
    /// error, reported like any other import result.
    func reportImportReadFailure(_ error: Error) {
        report = AlertState(String(localized: "File Import"), error: error)
    }

    // MARK: - Queue

    func refreshQueue() async {
        guard let output = try? await callRaw("queueview", inputJSON: "null"),
              let view = Self.decode(PianoQueueView.self, from: output) else { return }
        queue = view
        // 1.0.4(2) (Grace, 2026-12-12): shuffle is the default —
        // the mirror of build 8's force the other way. A queue
        // saved while sequential was on is forced to shuffle
        // once, here. After the first success the mode is shuffle
        // and this never fires again. There is no mode switch in
        // the UI (build 8 removed it), so the default is the mode.
        if view.mode == "normal" {
            setPlayMode("shuffle")
        }
    }

    func addToQueue(id: String) {
        Task {
            do {
                let message = try await callReport("queueadd", input: id)
                // Adding stays quiet on success (the queue entry row
                // shows the new count); failures surface as a dialog.
                if message.contains("没找到") || message.contains("读不出来") {
                    report = AlertState(title: String(localized: "Play Queue"), message: message)
                }
                AppLogLine("Play", "queueadd \(id): \(message)")
                await refreshQueue()
            } catch {
                report = AlertState(String(localized: "Play Queue"), error: error)
            }
        }
    }

    func removeFromQueue(at index: Int) {
        Task {
            guard let output = try? await callRaw("queueremove", inputJSON: Self.encode(index)),
                  let view = Self.decode(PianoQueueView.self, from: output) else { return }
            queue = view
        }
    }

    func moveInQueue(from: Int, to destination: Int) {
        // SwiftUI's onMove destination counts positions before the
        // removal; the engine's queuemove wants the final index.
        let target = destination > from ? destination - 1 : destination
        guard target != from else { return }
        struct Move: Encodable { var from: Int; var to: Int }
        Task {
            guard let output = try? await callRaw("queuemove", inputJSON: Self.encode(Move(from: from, to: target))),
                  let view = Self.decode(PianoQueueView.self, from: output) else { return }
            queue = view
        }
    }

    func clearQueue() {
        Task {
            guard let output = try? await callRaw("queueclear", inputJSON: "null"),
                  let view = Self.decode(PianoQueueView.self, from: output) else { return }
            queue = view
            AppLogLine("Play", "queue cleared")
            report = AlertState(
                title: String(localized: "Clear Play Queue"),
                message: String(localized: "Play Queue Cleared"))
        }
    }

    // MARK: - Now playing snapshot (Console)

    /// What the Play page's now-playing card and the PiP page show.
    /// Progress has no engine field to read: status.json carries the
    /// state, the song, its 1-based queue position and how many notes
    /// the service has already submitted (notesPlayed), but no clock.
    /// The position shown is therefore derived — the song-time of the
    /// notesPlayed-th note of the queue entry (its notes ride in
    /// queue.json; library-referenced entries resolve through the
    /// preview store's index / mysongs.json), over the song-time of
    /// the last note. Same math as PianoPiPController.buildContent;
    /// the controller keeps its own copy for the video frame and is
    /// untouched.
    struct NowPlayingSnapshot {
        var title: String
        var meta: String
        var state: String
        var fraction: Double?
        var positionMs: Int?
        var durationMs: Int
        var nextName: String?
    }

    private struct NowPlayingFileEntry: Decodable {
        var name: String
        var notes: [Int]?
        var noteCount: Int?
        var bid: Int?
        var mid: String?
    }

    private var nowPlayingQueueStamp = ""
    private var nowPlayingQueueEntries: [NowPlayingFileEntry] = []
    private var nowPlayingResolved: (key: String, totalNotes: Int, durationMs: Int, noteTimes: [Int]?)?

    func nowPlayingSnapshot() -> NowPlayingSnapshot {
        let entries = nowPlayingQueueFileEntries()
        switch player.state {
        case "playing", "paused":
            // status.queueIndex is 1-based; the entry must also
            // answer to the status song name, else fall back to a
            // name lookup (the queue may have been edited).
            var entryIndex: Int?
            let byIndex = player.queueIndex - 1
            if entries.indices.contains(byIndex),
               player.song.isEmpty || entries[byIndex].name == player.song {
                entryIndex = byIndex
            } else if let found = entries.firstIndex(where: { $0.name == player.song }) {
                entryIndex = found
            }
            let resolved = entryIndex.map { resolveNowPlaying(entry: entries[$0]) }
            let total = resolved?.totalNotes ?? 0
            let duration = resolved?.durationMs ?? 0
            var position: Int?
            if let times = resolved?.noteTimes, !times.isEmpty {
                position = player.notesPlayed > 0
                    ? times[min(player.notesPlayed, times.count) - 1]
                    : 0
            } else if total > 0, duration > 0 {
                position = duration * min(player.notesPlayed, total) / total
            }
            var fraction: Double?
            if total > 0 {
                fraction = min(1, Double(player.notesPlayed) / Double(total))
            } else if let position, duration > 0 {
                fraction = min(1, Double(position) / Double(duration))
            }
            // The engine reports the real next song; fall back to
            // the list's next entry when the field is absent.
            let nextName: String? = {
                if player.nextIndex >= 1, entries.indices.contains(player.nextIndex - 1) {
                    return entries[player.nextIndex - 1].name
                }
                return entryIndex.flatMap { index in
                    entries.indices.contains(index + 1) ? entries[index + 1].name : nil
                }
            }()
            let meta = entryIndex.flatMap { queue.entries.indices.contains($0) ? queue.entries[$0].meta : nil } ?? ""
            return NowPlayingSnapshot(
                title: player.song.isEmpty ? (entryIndex.map { entries[$0].name } ?? "SkyAutoPiano") : player.song,
                meta: meta,
                state: player.state,
                fraction: fraction,
                positionMs: position,
                durationMs: duration,
                nextName: nextName)
        default:
            // Idle: the card says so — the title keeps the head of
            // the queue (what would play first); with no queue it
            // is the app name.
            if let head = entries.first {
                return NowPlayingSnapshot(
                    title: head.name,
                    meta: queue.entries.first?.meta ?? "",
                    state: "idle",
                    fraction: nil,
                    positionMs: nil,
                    durationMs: 0,
                    nextName: entries.count > 1 ? entries[1].name : nil)
            }
            return NowPlayingSnapshot(
                title: "SkyAutoPiano",
                meta: "",
                state: "idle",
                fraction: nil,
                positionMs: nil,
                durationMs: 0,
                nextName: nil)
        }
    }

    private func resolveNowPlaying(entry: NowPlayingFileEntry) -> (totalNotes: Int, durationMs: Int, noteTimes: [Int]?) {
        let key = "\(player.queueIndex)|\(player.song)|\(nowPlayingQueueStamp)"
        if let resolved = nowPlayingResolved, resolved.key == key {
            return (resolved.totalNotes, resolved.durationMs, resolved.noteTimes)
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
        } else if let mid = entry.mid, let notes = nowPlayingMySongNotes(id: mid) {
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
        nowPlayingResolved = (key: key, totalNotes: total, durationMs: duration, noteTimes: noteTimes)
        return (total, duration, noteTimes)
    }

    private func nowPlayingMySongNotes(id: String) -> [Int]? {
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
    private func nowPlayingQueueFileEntries() -> [NowPlayingFileEntry] {
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID) else {
            return nowPlayingQueueEntries
        }
        let url = directory.appendingPathComponent("queue.json")
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let stamp = "\((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(attributes?[.size] as? NSNumber ?? 0)"
        if stamp == nowPlayingQueueStamp {
            return nowPlayingQueueEntries
        }
        nowPlayingQueueStamp = stamp
        nowPlayingResolved = nil
        if let data = try? Data(contentsOf: url),
           let entries = try? JSONDecoder().decode([NowPlayingFileEntry].self, from: data) {
            nowPlayingQueueEntries = entries
        }
        return nowPlayingQueueEntries
    }

    /// Per-song speed gear (engine 0.4.5): 0.8 / 1 / 1.25 set
    /// the entry's own gear, 0 clears it back to following the
    /// global speed. The engine persists it in queue.json and
    /// merges it into a running service's in-memory queue.
    func setQueueGear(at index: Int, gear: Double) {
        struct GearInput: Encodable { var index: Int; var gear: Double }
        Task {
            guard let output = try? await callRaw("queuesetgear", inputJSON: Self.encode(GearInput(index: index, gear: gear))),
                  let view = Self.decode(PianoQueueView.self, from: output) else { return }
            queue = view
        }
    }

    /// Playlist preview (fix ⑱): resolve one entry's notes at tap
    /// time from a fresh read of queue.json — the file is the
    /// queue's source of truth, so the index matches the page.
    /// Ordinary entries carry their notes inline; reference
    /// entries (empty notes) resolve through their library ids.
    func previewQueueEntry(at index: Int, previewID: String) {
        struct FileEntry: Decodable {
            var name: String
            var notes: [Int]?
            var bid: Int?
            var mid: String?
        }
        let failure = AlertState(
            title: String(localized: "Preview"),
            message: String(localized: "This song's sheet could not be read, so it cannot be previewed."))
        guard let directory = SwipletStore.shared.dataDirectory(of: SwipletStore.bundledID),
              let data = try? Data(contentsOf: directory.appendingPathComponent("queue.json")),
              let entries = try? JSONDecoder().decode([FileEntry].self, from: data),
              entries.indices.contains(index) else {
            report = failure
            return
        }
        let entry = entries[index]
        if let notes = entry.notes, !notes.isEmpty {
            PreviewStore.shared.previewQueue(id: previewID, title: entry.name, flatNotes: notes)
        } else if let bid = entry.bid {
            PreviewStore.shared.preview(builtin: bid)
        } else if let mid = entry.mid {
            PreviewStore.shared.previewMine(id: mid)
        } else {
            report = failure
        }
    }

    // MARK: - Libraries

    func refreshMineTotal() async {
        struct Search: Encodable { var query: String; var limit: Int }
        guard let output = try? await callRaw("listmine", inputJSON: Self.encode(Search(query: "", limit: 1))),
              let list = Self.decode(PianoSongList.self, from: output) else { return }
        mineTotal = list.total
        mineRefreshToken += 1
    }

    /// A-M3: failure used to fold into `[]` ("empty list"), and
    /// the library page assigned it straight over the list — one
    /// failed delete wiped the whole "My Library" page. Failure
    /// now returns nil so callers keep the old list and say so.
    func fetchMine() async -> [PianoSongEntry]? {
        struct Search: Encodable { var query: String; var limit: Int }
        guard let output = try? await callRaw("listmine", inputJSON: Self.encode(Search(query: "", limit: 100_000))),
              let list = Self.decode(PianoSongList.self, from: output) else { return nil }
        mineTotal = list.total
        return list.entries
    }

    func deleteMine(id: String) async -> [PianoSongEntry]? {
        guard let output = try? await callRaw("deletemine", inputJSON: Self.encode(id)),
              let list = Self.decode(PianoSongList.self, from: output) else { return nil }
        mineTotal = list.total
        return list.entries
    }

    // MARK: - Hot chart

    private struct HotCache: Codable {
        var date: String
        var rows: [PianoHotRow]
    }

    private func loadHotCache() {
        guard let data = UserDefaults.standard.data(forKey: Self.hotCacheKey),
              let cache = try? JSONDecoder().decode(HotCache.self, from: data) else { return }
        hotDate = cache.date
        hotRows = cache.rows
    }

    /// fetchhot answers with a text protocol: the chart date on the
    /// first line, then one tab-separated row per song
    /// (rank, name, meta, library id) — the same parse the page did.
    ///
    /// Cache contract (§2 item 10): a successful refresh replaces
    /// the rows and rewrites the UserDefaults cache (date + rows).
    /// A failed one — the action errors, answers empty, or parses
    /// to no rows — changes nothing on screen: the cached chart from
    /// the last success stays up and `hotRefreshFailed` flags it, so
    /// the page can label it as the last chart instead of silently
    /// pretending it is fresh. The next success clears the flag.
    func refreshHot() async {
        guard let payload = try? await callReport("fetchhot"), !payload.isEmpty else {
            hotRefreshFailed = true
            return
        }
        let lines = payload.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first else {
            hotRefreshFailed = true
            return
        }
        var rows: [PianoHotRow] = []
        for line in lines.dropFirst() {
            let parts = line.split(separator: "\t")
            guard parts.count == 4, let bid = Int(parts[3]) else { continue }
            rows.append(PianoHotRow(name: String(parts[1]), meta: String(parts[2]), bid: bid))
        }
        guard !rows.isEmpty else {
            hotRefreshFailed = true
            return
        }
        hotDate = String(first)
        hotRows = rows
        hotRefreshFailed = false
        if let data = try? JSONEncoder().encode(HotCache(date: String(first), rows: rows)) {
            UserDefaults.standard.set(data, forKey: Self.hotCacheKey)
        }
    }

    // MARK: - Anti-mistouch memory (§2 memory spec)

    /// A-M6: the switch used to flip the UI and UserDefaults
    /// first and swallow an engine write failure, leaving the
    /// switch showing a state the engine never took. Now the
    /// engine write goes first; the UI only moves once it
    /// succeeds, and on failure the toggle snaps back, a dialog
    /// says so, and the log records it.
    func setAutoSwipe(_ on: Bool) {
        let previous = autoSwipe
        Task {
            do {
                _ = try await callReport("setautoswipe", input: on ? "on" : "off")
                autoSwipe = on
                UserDefaults.standard.set(on, forKey: Self.autoSwipeKey)
                AppLogLine("AutoSwipe", "set to \(on ? "on" : "off")")
            } catch {
                AppLogLine("AutoSwipe", "set to \(on ? "on" : "off") failed, staying \(previous ? "on" : "off"): \(error.localizedDescription)")
                report = AlertState(
                    title: String(localized: "Swipe the Banner Away and Resume"),
                    message: String(localized: "The setting could not be saved. Check the connection and try again."))
            }
        }
    }

    /// Startup alignment: UserDefaults is the source, the engine's
    /// settings.json is the copy. If the preference was never set on
    /// the native side, adopt the engine's current value once so an
    /// existing choice survives the move; afterwards the engine never
    /// writes back over the user's choice.
    private func alignAutoSwipe() async {
        guard let engineValue = try? await callReport("getautoswipe") else {
            // A-M6: a failed alignment used to vanish silently.
            // It runs again on the next launch, so log it and
            // leave the engine value alone until then.
            AppLogLine("AutoSwipe", "startup alignment failed: could not read the engine value")
            return
        }
        let engineOn = engineValue == "on"
        if UserDefaults.standard.object(forKey: Self.autoSwipeKey) == nil {
            autoSwipe = engineOn
            UserDefaults.standard.set(engineOn, forKey: Self.autoSwipeKey)
            return
        }
        if engineOn != autoSwipe {
            do {
                _ = try await callReport("setautoswipe", input: autoSwipe ? "on" : "off")
            } catch {
                AppLogLine("AutoSwipe", "startup alignment failed: could not write the engine value: \(error.localizedDescription)")
            }
        }
    }
}

