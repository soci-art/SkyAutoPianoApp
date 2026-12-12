import AudioToolbox
import AVFoundation
import Combine
import Darwin
import Foundation
import QuartzCore
import SwiftUI

struct PianoLibraryEntry: Decodable, Identifiable, Equatable {
    var i: Int
    var n: String
    var a: String
    /// Note count.
    var c: Int
    /// Time of the last note, ms in sheet time.
    var d: Int
    /// Sort key (pinyin for Chinese titles).
    var s: String?

    var id: Int { i }

    var section: String {
        ((s ?? n).first.map(String.init) ?? "#").uppercased()
    }

    var durationText: String {
        "\(d / 60000):\(String(format: "%02d", (d / 1000) % 60))"
    }
}

struct PianoMySongFile: Decodable {
    var id: String
    var name: String
    var notes: [Int]
}

/// One song the preview player can play. Notes are the engine's flat
/// [timeMs, key, ...] pairs, read straight from the library assets
/// (built-in / hot) or the service's data directory (mine) — preview
/// never talks to the engine (§1 item 4, §4 PreviewStore).
struct PreviewSong: Equatable {
    enum Source: Equatable {
        case builtin(Int)
        case mine(String)
        /// A playlist entry previewed from its own inline notes
        /// (fix ⑱); the string is the entry's preview identity
        /// (name + note-count line).
        case queue(String)
    }

    var source: Source
    var title: String
    var author: String
    var noteCount: Int
    var durationMs: Int
}

/// The one shared preview state (§4): the home card and the library
/// rows (batch 2) all bind to this store, so preview keeps playing
/// across tab and page changes and both ends stay in sync.
@available(iOS 17.4, *)
@MainActor
final class PreviewStore: ObservableObject {
    static let shared = PreviewStore()

    @Published private(set) var current: PreviewSong?
    @Published private(set) var isPlaying = false
    /// The progress lives on its own object (build 15): the
    /// position publishes 5 times a second while a song plays,
    /// and every page that observes this store re-evaluated on
    /// each publish. Only the Player's progress bar reads it,
    /// so only that bar observes it — exactly like the key
    /// lights in build 14.
    let progress = PreviewProgress()
    /// The key lights live on their own object (build 14): they
    /// tick far faster than anything else (~8–10 strikes a
    /// second plus the 100 ms decay sweep), and every @Published
    /// here re-evaluates every page that observes the store. The
    /// lights object is observed only by the key grid and the
    /// music bar's mini keys, so a light tick can no longer
    /// re-render a page.
    let lights = PreviewKeyLights()
    @Published private(set) var library: [PianoLibraryEntry] = []
    @Published private(set) var dataReady = false

    private var songsNotes: [[Int]] = []
    private var mySongs: [PianoMySongFile] = []
    /// Inline notes of playlist entries previewed in this session,
    /// keyed by the entry's preview identity (fix ⑱). Capped
    /// (A-L4): a long session previewing queue song after queue
    /// song used to grow this without bound — long sheets are
    /// tens of thousands of Ints each.
    private var queueNotes: [String: [Int]] = [:]
    /// Insertion order for queueNotes, oldest first, so the cap
    /// evicts the least recently previewed entry.
    private var queueNotesOrder: [String] = []
    private static let maxQueueNotes = 8
    private var loadingTask: Task<Void, Never>?
    private var speed: Double = 1
    private var speedCancellable: AnyCancellable?

    // Playback state. The note schedule and the timing base
    // live in the current run (build 15): the background tick
    // reads them off the main thread, so they are a Sendable
    // snapshot, not @MainActor state.
    private var currentRun: PreviewRun?
    private var clockTask: Task<Void, Never>?
    private var startStamp: CFTimeInterval = 0
    private var basePosition: Double = 0

    /// The serial audio queue (build 15): every AVAudioPlayerNode
    /// call — strikes, stops, fades, volume — runs here, never
    /// on the main thread, and the queue serializes them, so a
    /// fade can never kill a note a strike just started. Node
    /// calls are thread-safe by design; the queue is what makes
    /// the shared slot bookkeeping safe off the main thread.
    nonisolated let audioQueue = DispatchQueue(label: "io.skyautopiano.app.preview-audio")

    // Audio: one player pair per key (15 keys × 2 nodes), so
    // re-striking a key fades that key's old note out on its
    // own node (fadeOutKeyNode) instead of stealing a shared
    // voice — dense songs no longer queue 30+ full-volume samples
    // on 24 round-robin players. All pairs feed one submix through
    // a dynamics processor (limiter), then the main mixer.
    private let engine = AVAudioEngine()
    /// Audio node state, touched off the main thread (build 15):
    /// written once on the main thread by prepareAudio, before
    /// any clock starts, and after that only on the serial audio
    /// queue — the dispatch gives the ordering, the queue gives
    /// the serialization, so no lock is needed. Never touch
    /// these from anywhere else.
    nonisolated(unsafe) private var keyNodes: [[AVAudioPlayerNode]] = []
    nonisolated(unsafe) private var activeSlot: [Int] = Array(repeating: 0, count: 15)
    nonisolated(unsafe) private var submix: AVAudioMixerNode?
    private var stopFadeTask: Task<Void, Never>?
    nonisolated(unsafe) private var buffers: [AVAudioPCMBuffer] = []
    nonisolated(unsafe) private var audioReady = false
    /// Per-key gain: the samples are full-volume piano, so each
    /// node runs at 0.6 before the limiter.
    nonisolated let keyVolume: Float = 0.6
    /// Last time the tick published the position (throttled to
    /// 200ms, build 13). The tick itself still runs every 25ms
    /// and fires notes on time from its own local position; only
    /// the published value is throttled, so the progress bar
    /// refreshes at most 5 times a second instead of 40 — and
    /// since build 15 the publish lands on the progress object,
    /// so no page re-renders on it at all. Direct assignments
    /// (select / pause / natural end) still publish at once:
    /// those are state changes, not the periodic tick.
    private var lastPositionPublish: CFTimeInterval = 0

    private init() {
        // C5 (Grace, 2026-12-11): a cold start no longer restores
        // the last previewed song — current stays nil and the
        // card reads "Not Playing". The old init read the
        // last-song snapshot from UserDefaults; the snapshot keys
        // and the write in select() are gone with it. A warm
        // start (back from the background) never runs init, so
        // the in-session song is unaffected.
        speedCancellable = PianoStore.shared.$speed.sink { [weak self] value in
            Task { @MainActor in self?.applySpeed(value) }
        }
    }

    // MARK: - Data

    func loadDataIfNeeded() {
        guard loadingTask == nil, !dataReady else { return }
        loadingTask = Task { [weak self] in
            await self?.loadData()
        }
    }

    /// A-M8: a failed index/songs load used to be a life
    /// sentence — loadData swallowed every failure into `?? []`,
    /// set dataReady = true unconditionally, and loadingTask was
    /// never cleared, so loadDataIfNeeded refused to ever retry
    /// in this launch. Now a failed load logs, leaves dataReady
    /// false and clears loadingTask, so the next page entry
    /// retries; only a load that actually produced the index and
    /// the sheets counts as ready. A missing mysongs.json is
    /// normal (nothing imported yet) and does not fail the load.
    private func loadData() async {
        defer { loadingTask = nil }
        let store = SwipletStore.shared
        guard let assets = store.assetsDirectory(of: SwipletStore.bundledID),
              let dataDirectory = store.dataDirectory(of: SwipletStore.bundledID) else {
            AppLogLine("Preview", "library load failed: no assets/data directory")
            return
        }
        let indexURL = assets.appendingPathComponent("library/index.json")
        let songsURL = assets.appendingPathComponent("library/songs.json")
        let mineURL = dataDirectory.appendingPathComponent("mysongs.json")
        let loaded = await Task.detached(priority: .userInitiated) { () -> ([PianoLibraryEntry], [[Int]], [PianoMySongFile]) in
            let index = (try? Data(contentsOf: indexURL))
                .flatMap { try? JSONDecoder().decode([PianoLibraryEntry].self, from: $0) } ?? []
            let songs = Self.parseSongsFile(songsURL) ?? []
            let mine = (try? Data(contentsOf: mineURL))
                .flatMap { try? JSONDecoder().decode([PianoMySongFile].self, from: $0) } ?? []
            return (index, songs, mine)
        }.value
        guard !loaded.0.isEmpty, !loaded.1.isEmpty else {
            AppLogLine("Preview", "library load failed: index \(loaded.0.count) entries, songs \(loaded.1.count) sheets — will retry on next entry")
            return
        }
        library = loaded.0
        songsNotes = loaded.1
        mySongs = loaded.2
        dataReady = true
        // Fill in the idle song's real metadata.
        if let current {
            switch current.source {
            case .builtin(let id):
                if let entry = library.first(where: { $0.i == id }) {
                    self.current = PreviewSong(
                        source: .builtin(id), title: entry.n, author: entry.a,
                        noteCount: entry.c, durationMs: entry.d)
                }
            case .mine(let id):
                if let song = mySongs.first(where: { $0.id == id }) {
                    self.current = PreviewSong(
                        source: .mine(id), title: song.name, author: "",
                        noteCount: song.notes.count / 2, durationMs: song.notes.dropLast().last ?? 0)
                }
            case .queue:
                break // Notes arrive with the tap; nothing to refill.
            }
        }
        // C5: no first-library-song adoption here any more — with
        // nothing previewed, current stays nil and the card reads
        // "Not Playing" instead of showing a song the user never
        // picked.
    }

    /// songs.json is one nested array of integers ([[timeMs, key,
    /// ...], ...]); a small scanner reads it far more cheaply than
    /// JSONSerialization's NSNumber tree. Anything unexpected falls
    /// back to JSONSerialization.
    nonisolated private static func parseSongsFile(_ url: URL) -> [[Int]]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var songs: [[Int]] = []
        var current: [Int] = []
        var depth = 0
        var number: Int?
        var negative = false
        var valid = true
        func flushNumber() {
            if let value = number {
                current.append(negative ? -value : value)
            }
            number = nil
            negative = false
        }
        for byte in data {
            switch byte {
            case UInt8(ascii: "["):
                depth += 1
                if depth == 2 { current = [] }
            case UInt8(ascii: "]"):
                flushNumber()
                if depth == 2 { songs.append(current) }
                depth -= 1
            case UInt8(ascii: ","):
                flushNumber()
            case UInt8(ascii: "-"):
                negative = true
            case UInt8(ascii: "0") ... UInt8(ascii: "9"):
                number = (number ?? 0) * 10 + Int(byte - UInt8(ascii: "0"))
            case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t"):
                break
            default:
                valid = false
            }
            if !valid { break }
        }
        if valid, depth == 0, !songs.isEmpty {
            return songs
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return nil }
        return object.map { song in song.map { ($0 as? NSNumber)?.intValue ?? 0 } }
    }

    private func notes(for source: PreviewSong.Source) -> [Int]? {
        switch source {
        case .builtin(let id):
            return id >= 0 && id < songsNotes.count ? songsNotes[id] : nil
        case .mine(let id):
            return mySongs.first(where: { $0.id == id })?.notes
        case .queue(let id):
            return queueNotes[id]
        }
    }

    // MARK: - Selection

    /// A-M7 (D4 default: tap gives a prompt, the row stays):
    /// the hot chart can list a song whose bid is not in the
    /// built-in index yet, and the old code returned silently —
    /// a dead button. When the index is loaded and the song is
    /// really not there, say so; while the index is still
    /// loading, stay silent (the id cannot be judged yet).
    func preview(builtin id: Int) {
        loadDataIfNeeded()
        guard let entry = library.first(where: { $0.i == id }) else {
            if dataReady {
                AppLogLine("Preview", "hot song \(id) is not in the built-in library")
                PianoStore.shared.report = AlertState(
                    title: String(localized: "Preview"),
                    message: String(localized: "This song is not in the built-in library yet. Update the app to get the latest library."))
            }
            return
        }
        select(PreviewSong(
            source: .builtin(id), title: entry.n, author: entry.a,
            noteCount: entry.c, durationMs: entry.d))
    }

    func previewMine(id: String) {
        loadDataIfNeeded()
        guard let song = mySongs.first(where: { $0.id == id }) else { return }
        select(PreviewSong(
            source: .mine(id), title: song.name, author: "",
            noteCount: song.notes.count / 2, durationMs: song.notes.dropLast().last ?? 0))
    }

    /// Playlist preview (fix ⑱): the entry's own inline notes,
    /// handed over by PianoStore at tap time. Reference entries
    /// (bid/mid) never come through here — PianoStore routes those
    /// to the builtin/mine previews instead.
    func previewQueue(id: String, title: String, flatNotes: [Int]) {
        guard !flatNotes.isEmpty else { return }
        // A-L4: keep only the most recently previewed queue
        // songs; evict the oldest once the cap is reached.
        if queueNotes[id] == nil {
            queueNotesOrder.append(id)
        } else {
            queueNotesOrder.removeAll { $0 == id }
            queueNotesOrder.append(id)
        }
        queueNotes[id] = flatNotes
        while queueNotesOrder.count > Self.maxQueueNotes {
            queueNotes.removeValue(forKey: queueNotesOrder.removeFirst())
        }
        select(PreviewSong(
            source: .queue(id), title: title, author: "",
            noteCount: flatNotes.count / 2, durationMs: flatNotes.dropLast().last ?? 0))
    }

    private func select(_ song: PreviewSong) {
        stopClock()
        // The old song's ringing notes stop now — switching songs
        // must not let the previous song play out underneath.
        stopAllPlayers(immediate: true)
        current = song
        progress.set(0)
        basePosition = 0
        lights.reset()
        play()
    }

    /// The home card's big button: pause / resume the current song.
    func toggle() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard let song = current, let flat = notes(for: song.source), !flat.isEmpty else { return }
        AppLogLine("Preview", "play: \(song.title)")
        let list = rebuildNotes(from: flat)
        guard prepareAudio() else { return }
        // A pause fade in flight is cancelled and the submix gain
        // restored; nodes stopped by pause/select start again
        // (play() on an already-playing node is a no-op). The
        // node calls run on the serial audio queue, in order
        // with any stop the select just queued.
        stopFadeTask?.cancel()
        stopFadeTask = nil
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.submix?.volume = 0.9
            for pair in self.keyNodes { for player in pair { player.play() } }
        }
        // Resume cursor: the previous run's cursor when the notes
        // are the same (a pause/resume) — exact, no note lost or
        // repeated in the gap. A fresh start or a rewind starts
        // at 0; without a matching run, the first note after the
        // position.
        let startCursor: Int
        if progress.positionMs >= Double(song.durationMs) {
            progress.set(0)
            basePosition = 0
            startCursor = 0
        } else {
            basePosition = progress.positionMs
            if basePosition <= 0 {
                startCursor = 0
            } else if let run = currentRun, run.notes.elementsEqual(list, by: { $0.time == $1.time && $0.key == $1.key }) {
                startCursor = run.cursor()
            } else {
                startCursor = list.firstIndex(where: { Double($0.time) > basePosition }) ?? list.count
            }
        }
        startStamp = CACurrentMediaTime()
        isPlaying = true
        currentRun = PreviewRun(
            notes: list, durationMs: song.durationMs, startCursor: startCursor,
            basePosition: basePosition, startStamp: startStamp, speed: speed)
        startClock()
    }

    func pause() {
        progress.set(currentPosition())
        stopClock()
        isPlaying = false
        // Pause stops the sound, not just the clock: every key
        // player fades out over ~80ms and stops, so no scheduled
        // sample keeps sounding after the pause.
        stopAllPlayers(immediate: false)
        lights.reset()
    }

    private func rebuildNotes(from flat: [Int]) -> [(time: Int, key: Int)] {
        var list: [(time: Int, key: Int)] = []
        list.reserveCapacity(flat.count / 2)
        var index = 0
        while index + 1 < flat.count {
            list.append((time: flat[index], key: flat[index + 1]))
            index += 2
        }
        return list.sorted { $0.time < $1.time }
    }

    private func applySpeed(_ value: Double) {
        // A-M5: clamp here too, so even a speed that arrives by
        // any other path can never be 0 / negative / non-finite
        // when the tick divides by it (see PianoStore's clamp at
        // the source, refreshStatusView).
        let clamped = value.isFinite ? min(2, max(0.5, value)) : 1
        guard clamped != speed else { return }
        let value = clamped
        if isPlaying {
            basePosition = currentPosition()
            startStamp = CACurrentMediaTime()
            // The running tick reads its timing from the run, so
            // a speed change re-bases the run instead of
            // restarting the clock: the note cursor is untouched
            // and no note is lost or repeated in the change.
            currentRun?.rebase(basePosition: basePosition, startStamp: startStamp, speed: value)
        }
        speed = value
    }

    private func currentPosition() -> Double {
        if isPlaying {
            return basePosition + (CACurrentMediaTime() - startStamp) * 1000 * speed
        }
        return progress.positionMs
    }

    // MARK: - Clock

    /// The 25 ms clock runs on a detached task (build 15): the
    /// old MainActor loop woke the main thread 40 times a second
    /// to fire notes and sweep lights, and that cadence competed
    /// with scrolling on the same thread. The detached loop only
    /// times and detects due notes; the audio scheduling goes to
    /// the serial audio queue. The main-actor hop (build 16) is
    /// fire-and-forget and only on ticks with UI work — due keys
    /// to light, a due progress publish, or the natural end —
    /// so an empty tick never wakes the main thread at all, and
    /// the tick never waits for main: the old code awaited
    /// MainActor.run on every tick, so a slow hop delayed the
    /// next tick and the notes caught up in bursts (Grace
    /// 2026-12-10: the preview audio stutters even while just
    /// listening). Notes fire from the tick's own local
    /// `position`, so a delayed hop never delays a note — and
    /// the position comes from the wall clock, so a late tick
    /// catches up instead of drifting. The hop carries the run
    /// it was computed from, and tickMain ignores a hop whose
    /// run is no longer current — a tap landing mid-tick can
    /// select a new song before the hop is dispatched, and the
    /// stale hop must not touch the new song.
    /// 1.0.3(2): the tick also looks 50 ms ahead and schedules
    /// each note at its exact due host time (see the loop), so
    /// the 25 ms quantization no longer jitters onsets; the
    /// lights still fire only for notes due now.
    private func startClock() {
        stopClock()
        guard let run = currentRun else { return }
        clockTask = Task.detached(priority: .userInitiated) { [weak self, run] in
            var cursor = run.startCursor
            // 1.0.3(3): the lights' own cursor, separate from
            // the 50 ms lookahead cursor above. It starts where
            // the sound starts (the run's start cursor) and
            // advances only through due notes (see the light
            // loop below).
            var lightCursor = run.startCursor
            var lastUiHop: CFTimeInterval = 0
            // 1.0.3(2) timing diagnostics: the next device log
            // adjudicates whether the 25 ms tick or the
            // scheduling is the jitter source. maxWakeLate is
            // the tick-interval overshoot over 25 ms (loop-body
            // time included, not sleep alone); immediate counts
            // soon notes that arrived within 2 ms of their due
            // time (due notes always schedule immediately and
            // are not counted); strikes is counted at dispatch,
            // so a strike dropped by strikeAudio's audioReady
            // guard still counts. All three are approximate
            // diagnostics, not exact measurements.
            var tickCount = 0
            var maxWakeLateMs = 0.0
            var strikeCount = 0
            var immediateFallbackCount = 0
            var maxLeadMs = 0.0
            var lastTickStamp: CFTimeInterval?
            func logTimingSummary() {
                AppLogLine("Preview", "timing: ticks \(tickCount), maxWakeLate \(String(format: "%.1f", maxWakeLateMs))ms, strikes \(strikeCount), immediate \(immediateFallbackCount), maxLead \(String(format: "%.1f", maxLeadMs))ms")
            }
            while !Task.isCancelled {
                let tickStamp = CACurrentMediaTime()
                if let last = lastTickStamp {
                    maxWakeLateMs = max(maxWakeLateMs, (tickStamp - last) * 1000 - 25)
                }
                lastTickStamp = tickStamp
                tickCount += 1
                let (basePosition, startStamp, speed) = run.timing()
                let position = basePosition + (CACurrentMediaTime() - startStamp) * 1000 * speed
                // Lookahead scheduling (1.0.3(2)): the 25 ms
                // tick quantizes every note up to 25 ms late,
                // and scheduleBuffer(at: nil) adds one render
                // quantum on top — together up to ~35 ms of
                // jitter per note, audible on a sparse song
                // like 暖暖. So the tick now also takes notes
                // due within the next 50 ms and schedules each
                // at its exact due host time; the lights still
                // fire only for notes due now, so they never
                // lead the sound. A note due in ≤2 ms, or
                // already due, schedules immediately, as before.
                // 1.0.3(3): the lights use their own cursor
                // below, not the lookahead cursor — collecting
                // them from the lookahead cursor starved them
                // (build 2 regression: the cursor consumed
                // notes before they were due, so dueKeys came
                // out empty in the steady state and no key
                // ever lit).
                let horizon = position + 50
                var dueKeys: [Int] = []
                var strikes: [(key: Int, dueHost: Double)] = []
                var batchKeys = Set<Int>()
                while cursor < run.notes.count {
                    let note = run.notes[cursor]
                    let noteTime = Double(note.time)
                    if noteTime > horizon { break }
                    guard note.key >= 0, note.key < 15 else { cursor += 1; continue }
                    // One note per key per tick: the pair has
                    // two slots, and a third same-key note in
                    // the window would stop() a slot holding a
                    // scheduled note. Leave it for the next
                    // tick — it then fires (slightly late, as
                    // before) instead of being lost, and notes
                    // after it wait one tick too. Known limit:
                    // same-key repeats denser than one tick keep
                    // the cursor behind position and the notes
                    // bunch up late; piano songs rarely repeat
                    // one key that fast.
                    if batchKeys.contains(note.key) { break }
                    batchKeys.insert(note.key)
                    let dueHost = startStamp + (noteTime - basePosition) / speed / 1000
                    if noteTime > position {
                        if dueHost - tickStamp <= 0.002 { immediateFallbackCount += 1 }
                        // speed == 0 makes dueHost ±inf (see
                        // audioTime) — never let that into the max.
                        let leadMs = (dueHost - tickStamp) * 1000
                        if leadMs.isFinite { maxLeadMs = max(maxLeadMs, leadMs) }
                    }
                    strikes.append((key: note.key, dueHost: dueHost))
                    cursor += 1
                }
                // Lights (1.0.3(3)): their own cursor. The
                // lookahead cursor above consumes notes before
                // they are due, so collecting due keys from it
                // left the lights with nothing in the steady
                // state — build 2 regression, keys never lit
                // while the sound played fine. The light cursor
                // advances only through notes already due, so a
                // key lights exactly when its note sounds; it
                // never leads the sound. Same-key repeats light
                // once per tick (the set below dedupes). A
                // mid-play speed change re-bases the run's
                // timing, which the tick re-reads every
                // iteration, so lights stay aligned with sound.
                // On pause/resume the new clock restarts the
                // light cursor at the run's start cursor — the
                // same place the sound resumes — so no light is
                // lost or repeated beyond the ≤50 ms the sound
                // itself skips on resume (accepted build-2
                // limit).
                var seenLightKeys = Set<Int>()
                while lightCursor < run.notes.count {
                    let note = run.notes[lightCursor]
                    if Double(note.time) > position { break }
                    guard note.key >= 0, note.key < 15 else { lightCursor += 1; continue }
                    if seenLightKeys.insert(note.key).inserted {
                        dueKeys.append(note.key)
                    }
                    lightCursor += 1
                }
                // Written back before the hop, so a pause in this
                // window still resumes from the exact cursor.
                run.setCursor(cursor)
                if !strikes.isEmpty {
                    strikeCount += strikes.count
                    self?.audioQueue.async { [weak self] in self?.strikeAudio(notes: strikes) }
                }
                let ended = position > Double(run.durationMs) + 400
                // Fire-and-forget, and only when there is UI
                // work: lights for due keys, a progress publish
                // due (same 200 ms as tickMain's own throttle),
                // or the natural end. The 200 ms clock is only
                // reset by a timer hop, never by a due-keys hop,
                // so the progress publish stays on a steady 5 Hz
                // instead of drifting with the note spacing.
                // tickMain still guards isPlaying and throttles
                // the publish itself, so a hop that lands after
                // a pause is a harmless no-op, and an empty tick
                // wakes nothing.
                let now = CACurrentMediaTime()
                let progressDue = now - lastUiHop >= 0.2
                if !dueKeys.isEmpty || ended || progressDue {
                    if progressDue {
                        lastUiHop = now
                    }
                    Task { @MainActor [weak self, position, dueKeys, ended, run] in
                        self?.tickMain(run: run, position: position, keys: dueKeys, ended: ended)
                    }
                }
                if ended {
                    logTimingSummary()
                    return
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            logTimingSummary()
        }
    }

    private func stopClock() {
        clockTask?.cancel()
        clockTask = nil
    }

    /// The main-actor half of a tick, batched: the lights, the
    /// throttled progress publish and the natural end — the only
    /// tick work that needs the main thread. Reached only from
    /// the detached clock's conditional fire-and-forget hop. The
    /// run check is the stale-hop guard: a hop computed for a
    /// run that is no longer current (a song was selected while
    /// the tick was mid-computation) must not light the new
    /// song's keys, write back its progress, or — worst — run
    /// the natural-end branch and kill the new song.
    private func tickMain(run: PreviewRun, position: Double, keys: [Int], ended: Bool) {
        guard isPlaying else { return }
        guard currentRun === run else { return }
        let now = CACurrentMediaTime()
        if now - lastPositionPublish >= 0.2 {
            lastPositionPublish = now
            progress.set(position)
        }
        for key in keys {
            lights.strike(key: key)
        }
        lights.decayTick()
        if ended {
            // Natural end: stop, rewind, keep the song on the card.
            // The sound stops with the song — every player fades
            // out and stops, like pause.
            stopClock()
            isPlaying = false
            stopAllPlayers(immediate: false)
            progress.set(0)
            basePosition = 0
            currentRun = nil
            lights.reset()
        }
    }

    // MARK: - Audio

    private func prepareAudio() -> Bool {
        if audioReady { return true }
        guard let folder = Bundle.main.url(forResource: "PianoSamples", withExtension: nil) else { return false }
        var loaded: [AVAudioPCMBuffer] = []
        var format: AVAudioFormat?
        for key in 0 ..< 15 {
            let url = folder.appendingPathComponent("\(key).mp3")
            guard let file = try? AVAudioFile(forReading: url) else { return false }
            let fileFormat = file.processingFormat
            guard let buffer = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return false }
            do {
                try file.read(into: buffer)
            } catch {
                return false
            }
            if format == nil {
                format = fileFormat
            }
            loaded.append(buffer)
        }
        guard let format else { return false }
        buffers = loaded
        // One pair of nodes per key, all feeding a submix through
        // a dynamics processor (limiter) into the main mixer, so
        // 15 keys at once can never clip the output. The Dynamics
        // Processor is a classic Audio Unit with NO typed
        // AVAudioUnit subclass — there is no
        // AVAudioUnitDynamicsProcessor (CI run #41 proved it) — so
        // it is hosted in a generic AVAudioUnitEffect and tuned
        // with AudioUnitSetParameter.
        let submixNode = AVAudioMixerNode()
        let limiter = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0))
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, -9, 0)
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 6, 0)
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.001, 0)
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.2, 0)
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_ExpansionRatio, kAudioUnitScope_Global, 0, 1, 0)
        AudioUnitSetParameter(limiter.audioUnit, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, 0, 0)
        engine.attach(submixNode)
        engine.attach(limiter)
        engine.connect(submixNode, to: limiter, format: format)
        engine.connect(limiter, to: engine.mainMixerNode, format: format)
        submixNode.volume = 0.9
        submix = submixNode
        for _ in 0 ..< 15 {
            var pair: [AVAudioPlayerNode] = []
            for _ in 0 ..< 2 {
                let player = AVAudioPlayerNode()
                player.volume = keyVolume
                engine.attach(player)
                engine.connect(player, to: submixNode, format: format)
                pair.append(player)
            }
            keyNodes.append(pair)
        }
        activeSlot = Array(repeating: 0, count: 15)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            engine.prepare()
            try engine.start()
            for pair in keyNodes { for player in pair { player.play() } }
        } catch {
            return false
        }
        audioReady = true
        return true
    }

    /// Stop every key player now (song switch) or after a short
    /// release fade (pause / natural end). A fade in flight is
    /// cancelled by play(), which restarts the nodes it stopped.
    /// The node calls run on the serial audio queue, in order
    /// with the strikes: a stop queued after a strike stops
    /// that strike at once, and a play queued after a stop
    /// starts clean.
    private func stopAllPlayers(immediate: Bool) {
        stopFadeTask?.cancel()
        stopFadeTask = nil
        guard audioReady else { return }
        if immediate {
            audioQueue.async { [weak self] in
                guard let self else { return }
                for pair in self.keyNodes { for player in pair { player.stop() } }
                self.submix?.volume = 0.9
            }
        } else {
            // 1.0.4(3): the old 4-step ramp was a click source
            // (each 25% gain step is a discontinuity — the same
            // stepped-fade hiss as the re-trigger fade). 16 steps
            // of 5 ms keep the 80 ms total and cut each step to
            // ~6%, below what the ear resolves as a click.
            stopFadeTask = Task.detached(priority: .userInitiated) { [weak self] in
                for step in 1 ... 16 {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    if Task.isCancelled {
                        // Cancelled mid-fade (play() restarts the
                        // nodes): leave the gain where play puts
                        // it instead of mid-ramp.
                        self?.audioQueue.async { [weak self] in self?.submix?.volume = 0.9 }
                        return
                    }
                    self?.audioQueue.async { [weak self] in
                        self?.submix?.volume = 0.9 * Float(1 - Double(step) / 16)
                    }
                }
                if Task.isCancelled {
                    self?.audioQueue.async { [weak self] in self?.submix?.volume = 0.9 }
                    return
                }
                self?.audioQueue.async { [weak self] in
                    guard let self else { return }
                    for pair in self.keyNodes { for player in pair { player.stop() } }
                    self.submix?.volume = 0.9
                }
            }
        }
    }

    /// Audio-only strike, on the serial audio queue (build 15):
    /// node scheduling needs no main thread, and the queue
    /// serializes strikes against stops and fades, so a fade can
    /// never kill a note a strike just started. The light is lit
    /// by the tick's main-actor hop, not here — the @Published
    /// write stays on the main thread, as the brief requires.
    /// 1.0.3(2): each note carries its exact due host time and
    /// is scheduled with an AVAudioTime at that moment, so the
    /// 25 ms tick no longer quantizes onsets; a past/near due
    /// time (nil) schedules immediately, as before.
    nonisolated private func strikeAudio(notes: [(key: Int, dueHost: Double)]) {
        guard audioReady else { return }
        for note in notes {
            let key = note.key
            guard key < buffers.count, key < keyNodes.count else { continue }
            // Re-striking a key ends that key's old note first: the
            // old node fades out smoothly, timed to reach silence
            // as the new note attacks (fadeOutKeyNode). The 30 ms
            // 3-step fade was the hiss (each 33% gain step is a
            // click); stopping at once (1.0.4(3)) traded it for a
            // sharper exposed truncation click — measured ~20 dB
            // above the sample's own attack HF, landing before
            // the new attack, unmasked.
            let slot = activeSlot[key]
            let other = 1 - slot
            fadeOutKeyNode(key: key, slot: slot, endingAt: note.dueHost)
            let node = keyNodes[key][other]
            node.stop()
            node.volume = keyVolume
            node.scheduleBuffer(buffers[key], at: Self.audioTime(forHostSeconds: note.dueHost), options: [], completionHandler: nil)
            node.play()
            activeSlot[key] = other
        }
    }

    /// Smoothly end a re-struck key's old note (1.0.4(4)): 16
    /// fine gain steps over 10 ms, timed to reach silence at
    /// the new note's due time, then stop. Each ~6% step is a
    /// discontinuity ~24 dB below a hard stop's — under the
    /// sample's own attack HF, so no audible click whether the
    /// fade ends before the attack or overlaps its first
    /// milliseconds; the ≤10 ms fading overlap is far less
    /// energy than the old 30 ms fade's hiss. Steps run on the
    /// serial audio queue, guarded by the slot bookkeeping: if
    /// the key is re-struck again mid-fade, this slot is the
    /// sounding one again and the remaining steps stand down
    /// (that strike already reset the node's volume).
    nonisolated private func fadeOutKeyNode(key: Int, slot: Int, endingAt dueHost: Double) {
        let steps = 16
        let fadeSeconds = 0.010
        // dueHost is ±inf when speed == 0 (see audioTime); the
        // new note then schedules immediately, so end the old
        // note at once too. The delay is also capped at the
        // tick's lookahead — a longer computed gap means the
        // schedule moved, and ending early but smoothly still
        // beats an exposed hard cut.
        let gap = dueHost - CACurrentMediaTime()
        guard gap.isFinite else {
            keyNodes[key][slot].stop()
            return
        }
        let startDelay = min(0.05, max(0, gap - fadeSeconds))
        for step in 1 ... steps {
            let delay = startDelay + fadeSeconds * Double(step) / Double(steps)
            audioQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, key < self.keyNodes.count,
                      self.activeSlot[key] != slot else { return }
                let node = self.keyNodes[key][slot]
                if step == steps {
                    node.stop()
                    node.volume = self.keyVolume
                } else {
                    node.volume = self.keyVolume * Float(steps - step) / Float(steps)
                }
            }
        }
    }

    /// mach host-time ticks per second, via mach_timebase_info
    /// (nanoseconds per tick on arm64, but read, not assumed).
    nonisolated private static let machTicksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1_000_000_000 * Double(info.denom) / Double(info.numer)
    }()

    /// Exact-time scheduling (1.0.3(2)): an AVAudioTime for an
    /// absolute host-clock moment, so a note sounds at its due
    /// time instead of whenever the 25 ms tick happens to fire.
    /// Returns nil when the moment is already past (≤2 ms away)
    /// — the caller schedules those immediately, as before.
    /// The finite guards are load-bearing: speed reaches the
    /// tick unclamped from the engine status (refreshStatusView),
    /// so speed == 0 would make dueHost ±inf and UInt64(inf)
    /// trap on the audio queue — nil keeps it a silent
    /// immediate schedule instead of a crash.
    nonisolated private static func audioTime(forHostSeconds seconds: Double) -> AVAudioTime? {
        let delta = seconds - CACurrentMediaTime()
        guard delta.isFinite, delta > 0.002 else { return nil }
        let tickDelta = delta * machTicksPerSecond
        guard tickDelta.isFinite, tickDelta < Double(UInt64.max) else { return nil }
        let ticks = mach_absolute_time() + UInt64(tickDelta)
        return AVAudioTime(hostTime: ticks)
    }
}

/// One playback run (build 15): the immutable note schedule
/// plus the timing base and the note cursor the background
/// tick reads. The timing triple (base, stamp, speed) is
/// re-based by applySpeed on the main thread while the run
/// lives, and the cursor is written back by the tick after
/// every iteration so a pause/resume loses no note — so
/// both sit behind one lock; the notes, duration and start
/// cursor never change after creation. The lock is only
/// ever held for scalar reads/writes, never across an
/// await or another lock, so it cannot deadlock.
///
/// It lives at file scope on purpose, and every member is
/// explicitly nonisolated: nested inside the @MainActor
/// PreviewStore it inherited MainActor isolation (run #47),
/// and merely moving it to file scope did NOT clear the
/// isolation in the Xcode 27 compiler — run #48 still
/// reported timing()/setCursor() as main-actor-isolated.
/// Stating nonisolated on each member is what makes the
/// detached clock task able to call them; the lock, not
/// the actor, is what makes the shared timing/cursor safe.
private final class PreviewRun: @unchecked Sendable {
    nonisolated let notes: [(time: Int, key: Int)]
    nonisolated let durationMs: Int
    nonisolated let startCursor: Int
    private nonisolated let lock = NSLock()
    private nonisolated(unsafe) var _basePosition: Double
    private nonisolated(unsafe) var _startStamp: CFTimeInterval
    private nonisolated(unsafe) var _speed: Double
    private nonisolated(unsafe) var _cursor: Int

    init(notes: [(time: Int, key: Int)], durationMs: Int, startCursor: Int, basePosition: Double, startStamp: CFTimeInterval, speed: Double) {
        self.notes = notes
        self.durationMs = durationMs
        self.startCursor = startCursor
        self._basePosition = basePosition
        self._startStamp = startStamp
        self._speed = speed
        self._cursor = startCursor
    }

    nonisolated func timing() -> (basePosition: Double, startStamp: CFTimeInterval, speed: Double) {
        lock.withLock { (_basePosition, _startStamp, _speed) }
    }

    nonisolated func rebase(basePosition: Double, startStamp: CFTimeInterval, speed: Double) {
        lock.withLock {
            _basePosition = basePosition
            _startStamp = startStamp
            _speed = speed
        }
    }

    nonisolated func cursor() -> Int {
        lock.withLock { _cursor }
    }

    nonisolated func setCursor(_ value: Int) {
        lock.withLock { _cursor = value }
    }
}
