import AVFoundation
import Combine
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
///
/// Sound is rendered offline (1.0.4(5), Grace's call): tapping
/// preview mixes the whole score into a WAV file first — each
/// note's sample summed at its time offset, old notes decaying
/// naturally into new ones — and playback is a single
/// AVAudioPlayer on that file. Only the key lights render live.
/// Real-time per-note triggering is gone: three attempts to end
/// a re-struck key's old note cleanly all failed on device (a
/// 30 ms stepped fade hissed, an immediate stop clicked sharp
/// enough to measure ~20 dB above the sample's own attack, a
/// 10 ms fine-step fade was still audible), because any live
/// voice ending is a discontinuity somewhere. Offline mixing has
/// no voice endings at all, so the artifact class does not exist.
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
    /// The intended playback speed (the gear the user picked).
    /// While a speed-swap render is in flight the sounding
    /// player still runs at the run's speed; this is where it
    /// lands when the render completes, and what a resume uses.
    private var speed: Double = 1
    private var speedCancellable: AnyCancellable?

    // Playback state. The note schedule and the timing base
    // live in the current run (build 15): the background tick
    // reads them off the main thread, so they are a Sendable
    // snapshot, not @MainActor state. The run exists only
    // while sound is actually playing; during the offline
    // render that precedes a fresh start there is no run and
    // no clock, and the card shows the base position.
    private var currentRun: PreviewRun?
    private var clockTask: Task<Void, Never>?
    private var startStamp: CFTimeInterval = 0
    private var basePosition: Double = 0
    /// Bumped on every playback intent change (play, pause,
    /// select, speed change while sounding, natural end).
    /// Async completions — a render finishing, a scheduled
    /// pause — capture it and stand down if it moved, so a
    /// stale completion can never start sound the user has
    /// already moved away from.
    private var generation = 0
    private var renderTask: Task<Void, Never>?
    /// The 15 piano samples as float channel data
    /// ([key][channel][frame], 48 kHz stereo), loaded once.
    /// Passed by value into the detached render task.
    private var sampleData: [[[Float]]]?
    private var sessionConfigured = false
    /// The sounding (or paused) rendered-file player. Touched
    /// only on the main actor.
    private var player: AVAudioPlayer?
    /// Last time the tick published the position (throttled to
    /// 200ms, build 13). The tick itself still runs every 25ms
    /// for the key lights; only the published value is
    /// throttled, so the progress bar refreshes at most 5 times
    /// a second instead of 40 — and since build 15 the publish
    /// lands on the progress object, so no page re-renders on
    /// it at all. Direct assignments (select / pause / natural
    /// end) still publish at once: those are state changes, not
    /// the periodic tick.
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
        // The render cache is per-launch (select() keeps only
        // the current song's files); clear whatever a previous
        // launch left behind.
        let renderDir = Self.renderDirectory
        Task.detached(priority: .utility) {
            if let names = try? FileManager.default.contentsOfDirectory(atPath: renderDir.path) {
                for name in names {
                    try? FileManager.default.removeItem(at: renderDir.appendingPathComponent(name))
                }
            }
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
        generation += 1
        renderTask?.cancel()
        renderTask = nil
        stopClock()
        // The old song's sound fades out and stops — switching
        // songs must not let the previous song play out
        // underneath. The fading player is retained by the stop
        // task; the new song's player replaces the reference.
        if let oldPlayer = player {
            oldPlayer.setVolume(0, fadeDuration: 0.05)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                oldPlayer.stop()
            }
            player = nil
        }
        current = song
        currentRun = nil
        progress.set(0)
        basePosition = 0
        lights.reset()
        // Only the current song's renders stay cached.
        if let flat = notes(for: song.source) {
            deleteCachedRenders(exceptHash: Self.notesHash(flat))
        }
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

    /// Start (or resume) the current song at the card's
    /// position and the intended speed. The card shows pause
    /// at once; if the rendered file is not cached yet, the
    /// render runs detached (typically well under a second)
    /// and playback starts when it lands — unless the user
    /// paused, switched songs or changed speed meanwhile, in
    /// which case the generation has moved and the completion
    /// stands down (the finished file stays cached for resume).
    func play() {
        guard let song = current, let flat = notes(for: song.source), !flat.isEmpty else {
            isPlaying = false
            stopClock()
            return
        }
        AppLogLine("Preview", "play: \(song.title)")
        let list = rebuildNotes(from: flat)
        guard let samples = prepareSamples(), activateSession() else {
            isPlaying = false
            stopClock()
            return
        }
        generation += 1
        let gen = generation
        renderTask?.cancel()
        renderTask = nil
        stopClock()
        currentRun = nil
        // Defensive: play() while a player is still sounding
        // (select() already silenced and dropped it, so this is
        // for any other path) — fade it out instead of cutting
        // it when the new player replaces the reference.
        if let oldPlayer = player, oldPlayer.isPlaying {
            oldPlayer.setVolume(0, fadeDuration: 0.04)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                oldPlayer.stop()
            }
            player = nil
        }
        if progress.positionMs >= Double(song.durationMs) {
            progress.set(0)
            basePosition = 0
        } else {
            basePosition = progress.positionMs
        }
        // Lights start at the first note after the position; a
        // start at 0 keeps notes at time 0 (they light as the
        // position crosses them, with the sound).
        let startCursor = basePosition <= 0 ? 0
            : (list.firstIndex(where: { Double($0.time) > basePosition }) ?? list.count)
        isPlaying = true
        let url = Self.renderURL(hash: Self.notesHash(flat), speed: speed)
        if Self.cacheValid(url: url, notes: list, speed: speed, samples: samples) {
            AppLogLine("Preview", "render cache hit: \(song.title) speed \(speed)")
            startFresh(fileURL: url, song: song, list: list, startCursor: startCursor, speed: speed, generation: gen)
            return
        }
        let renderSpeed = speed
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.renderToCache(notes: list, speed: renderSpeed, samples: samples, finalURL: url)
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                self.renderTask = nil
                guard let result else {
                    // Generation still current, so this is a
                    // genuine failure, not a cancellation: do
                    // not leave the card showing pause with no
                    // sound and no clock.
                    AppLogLine("Preview", "render failed: \(song.title) speed \(renderSpeed)")
                    self.isPlaying = false
                    return
                }
                AppLogLine("Preview", "render: \(song.title) speed \(renderSpeed) notes \(list.count) \(Int(result.elapsedMs))ms peak \(Self.peakText(result.peak))")
                guard self.current?.source == song.source, self.speed == renderSpeed, self.isPlaying else { return }
                self.startFresh(fileURL: url, song: song, list: list, startCursor: startCursor, speed: renderSpeed, generation: gen)
            }
        }
    }

    func pause() {
        generation += 1
        renderTask?.cancel()
        renderTask = nil
        progress.set(currentPosition())
        stopClock()
        isPlaying = false
        // Pause stops the sound, not just the clock: the player
        // fades out over 80 ms and pauses, so nothing keeps
        // sounding after the pause. The scheduled pause stands
        // down if the user resumed meanwhile (generation moved;
        // the resume also replaced the player). Pausing during
        // a fresh render just discards the pending start — the
        // completed render file stays cached for resume.
        if let pausingPlayer = player {
            pausingPlayer.setVolume(0, fadeDuration: 0.08)
            let gen = generation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 90_000_000)
                guard let self, self.generation == gen else { return }
                pausingPlayer.pause()
            }
        }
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
        speed = clamped
        // Paused: record the intent only; the next play renders
        // (or cache-hits) at the new speed.
        guard isPlaying else { return }
        guard currentRun != nil else {
            // A fresh render is in flight at the old speed and
            // nothing is sounding yet: restart the play flow so
            // it renders at the new speed from the same base
            // position (progress has not moved — no clock yet).
            play()
            return
        }
        // Back to the speed already sounding while a swap render
        // is in flight: cancel the swap and keep playing.
        if let run = currentRun, clamped == run.timing().speed {
            generation += 1
            renderTask?.cancel()
            renderTask = nil
            return
        }
        // Sounding at another speed: the old player keeps
        // playing while the new speed renders in the
        // background, then crossfade-swap. Rapid changes bump
        // the generation each time; only the latest swaps. If
        // the user pauses meanwhile, pause() bumps the
        // generation and the swap stands down — the resume
        // renders at the intended speed.
        guard let song = current, let flat = notes(for: song.source), let samples = sampleData else { return }
        generation += 1
        let gen = generation
        renderTask?.cancel()
        renderTask = nil
        let list = rebuildNotes(from: flat)
        let url = Self.renderURL(hash: Self.notesHash(flat), speed: clamped)
        if Self.cacheValid(url: url, notes: list, speed: clamped, samples: samples) {
            AppLogLine("Preview", "render cache hit: \(song.title) speed \(clamped)")
            swapPlayer(fileURL: url, song: song, speed: clamped, generation: gen)
            return
        }
        renderTask = Task.detached(priority: .userInitiated) { [weak self] in
            let result = Self.renderToCache(notes: list, speed: clamped, samples: samples, finalURL: url)
            Task { @MainActor [weak self] in
                guard let self, self.generation == gen else { return }
                self.renderTask = nil
                guard let result else {
                    // Genuine failure (generation current): keep
                    // the old player playing at the old speed.
                    // `speed` already holds the intent, so a
                    // pause/resume retries the render.
                    AppLogLine("Preview", "render failed: \(song.title) speed \(clamped)")
                    return
                }
                AppLogLine("Preview", "render: \(song.title) speed \(clamped) notes \(list.count) \(Int(result.elapsedMs))ms peak \(Self.peakText(result.peak))")
                guard self.current?.source == song.source, self.speed == clamped, self.isPlaying else { return }
                self.swapPlayer(fileURL: url, song: song, speed: clamped, generation: gen)
            }
        }
    }

    /// Musical position now, ms. While sound is playing the
    /// run's timing is the truth (during a speed-swap render
    /// the run still carries the sounding speed, while `speed`
    /// already holds the intended one); otherwise the card's
    /// stored position. The wall clock is the source of truth
    /// on resume — the player's currentTime is set from the
    /// base position, never read back.
    private func currentPosition() -> Double {
        if isPlaying, let run = currentRun {
            let timing = run.timing()
            return max(0, timing.basePosition + (CACurrentMediaTime() - timing.startStamp) * 1000 * timing.speed)
        }
        return progress.positionMs
    }

    // MARK: - Clock

    /// The 25 ms clock runs on a detached task (build 15): the
    /// old MainActor loop woke the main thread 40 times a second
    /// to sweep lights, and that cadence competed with scrolling
    /// on the same thread. Since 1.0.4(5) the clock produces no
    /// sound — the rendered file plays itself — so the loop only
    /// times the key lights, the throttled progress publish and
    /// the natural end. The main-actor hop is fire-and-forget
    /// and only on ticks with UI work — due keys to light, a due
    /// progress publish, or the natural end — so an empty tick
    /// never wakes the main thread at all. The position comes
    /// from the wall clock against the run's timing base, which
    /// is aligned to the player's scheduled start, so lights
    /// track the sound; a speed swap re-bases the run and the
    /// tick re-reads timing every iteration, so lights stay
    /// aligned across the swap (the light cursor is in musical
    /// time and is untouched). The hop carries the run it was
    /// computed from, and tickMain ignores a hop whose run is
    /// no longer current — a tap landing mid-tick can select a
    /// new song before the hop is dispatched, and the stale hop
    /// must not touch the new song.
    private func startClock() {
        stopClock()
        guard let run = currentRun else { return }
        clockTask = Task.detached(priority: .userInitiated) { [weak self, run] in
            var lightCursor = run.startCursor
            var lastUiHop: CFTimeInterval = 0
            while !Task.isCancelled {
                let (basePosition, startStamp, speed) = run.timing()
                let position = basePosition + (CACurrentMediaTime() - startStamp) * 1000 * speed
                // Lights advance only through notes already due,
                // so a key lights exactly when its note sounds
                // in the rendered file; same-key repeats light
                // once per tick (the set dedupes).
                var dueKeys: [Int] = []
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
                    return
                }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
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
            // Clamped: in the 50 ms before the scheduled sound
            // start the wall-clock position is still slightly
            // behind the base position.
            progress.set(max(0, position))
        }
        for key in keys {
            lights.strike(key: key)
        }
        lights.decayTick()
        if ended {
            // Natural end: stop, rewind, keep the song on the
            // card. The player fades out and stops, like pause;
            // the rendered file stays cached, so replay is
            // instant. The generation bump discards any
            // speed-swap render still in flight.
            generation += 1
            renderTask?.cancel()
            renderTask = nil
            stopClock()
            isPlaying = false
            if let endingPlayer = player {
                endingPlayer.setVolume(0, fadeDuration: 0.08)
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 90_000_000)
                    endingPlayer.stop()
                }
                player = nil
            }
            progress.set(0)
            basePosition = 0
            currentRun = nil
            lights.reset()
        }
    }

    // MARK: - Offline rendering and playback

    /// Load the 15 piano samples once, as float channel data
    /// for the mixer. Failure logs and returns nil; play()
    /// then returns without sound (the same failure shape as
    /// the old engine prepare), and the next play retries.
    private func prepareSamples() -> [[[Float]]]? {
        if let sampleData { return sampleData }
        guard let folder = Bundle.main.url(forResource: "PianoSamples", withExtension: nil) else {
            AppLogLine("Preview", "sample load failed: PianoSamples folder missing")
            return nil
        }
        var loaded: [[[Float]]] = []
        loaded.reserveCapacity(15)
        for key in 0 ..< 15 {
            let url = folder.appendingPathComponent("\(key).mp3")
            do {
                let file = try AVAudioFile(forReading: url)
                let format = file.processingFormat
                guard format.sampleRate == 48000, format.channelCount == 2 else {
                    AppLogLine("Preview", "sample load failed: key \(key) format \(format.sampleRate)Hz \(format.channelCount)ch")
                    return nil
                }
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
                    AppLogLine("Preview", "sample load failed: key \(key) buffer")
                    return nil
                }
                try file.read(into: buffer)
                guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else {
                    AppLogLine("Preview", "sample load failed: key \(key) no float data")
                    return nil
                }
                let frames = Int(buffer.frameLength)
                let left = [Float](UnsafeBufferPointer(start: channelData[0], count: frames))
                let right = [Float](UnsafeBufferPointer(start: channelData[1], count: frames))
                loaded.append([left, right])
            } catch {
                AppLogLine("Preview", "sample load failed: key \(key) \(error.localizedDescription)")
                return nil
            }
        }
        sampleData = loaded
        return loaded
    }

    /// Playback session: category set once, activated on every
    /// play (idempotent while active; reactivates after an
    /// interruption deactivated it). Failure logs and play()
    /// returns without sound instead of running a silent clock.
    private func activateSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            if !sessionConfigured {
                try session.setCategory(.playback, mode: .default)
                sessionConfigured = true
            }
            try session.setActive(true)
            return true
        } catch {
            AppLogLine("Preview", "audio session failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Create a player for a rendered file and start it 50 ms
    /// out at volume 0, fading in over 40 ms, so no start —
    /// fresh, resume, replay or speed swap — ever clicks. The
    /// returned stamp is the wall-clock moment the sound
    /// starts; the run's timing base aligns to it, so lights
    /// and progress track the sound, not the tap. The fade-in
    /// stands down if this player is no longer current or
    /// playback was paused meanwhile (identity + isPlaying,
    /// not the generation: a speed change inside the 50 ms
    /// must not strand the sounding player at volume 0). The
    /// caller assigns `player` synchronously on return.
    private func launchPlayer(fileURL: URL, positionMs: Double, speed: Double) -> (player: AVAudioPlayer, startStamp: CFTimeInterval)? {
        let newPlayer: AVAudioPlayer
        do {
            newPlayer = try AVAudioPlayer(contentsOf: fileURL)
        } catch {
            AppLogLine("Preview", "player init failed: \(error.localizedDescription)")
            return nil
        }
        _ = newPlayer.prepareToPlay()
        newPlayer.volume = 0
        newPlayer.currentTime = positionMs / speed / 1000
        _ = newPlayer.play(atTime: newPlayer.deviceCurrentTime + 0.05)
        let stamp = CACurrentMediaTime() + 0.05
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self, self.player === newPlayer, self.isPlaying else { return }
            newPlayer.setVolume(1, fadeDuration: 0.04)
        }
        return (newPlayer, stamp)
    }

    /// Start playback from a rendered file at the base
    /// position (fresh play, resume, replay): new player, new
    /// run, clock starts with the sound. A player-init failure
    /// deletes the cached file (so the next play re-renders)
    /// and puts the card back to not-playing.
    private func startFresh(fileURL: URL, song: PreviewSong, list: [(time: Int, key: Int)], startCursor: Int, speed: Double, generation gen: Int) {
        guard gen == generation else { return }
        guard let launched = launchPlayer(fileURL: fileURL, positionMs: basePosition, speed: speed) else {
            try? FileManager.default.removeItem(at: fileURL)
            isPlaying = false
            return
        }
        player = launched.player
        startStamp = launched.startStamp
        currentRun = PreviewRun(
            notes: list, durationMs: song.durationMs, startCursor: startCursor,
            basePosition: basePosition, startStamp: startStamp, speed: speed)
        startClock()
    }

    /// Crossfade-swap to a newly rendered speed while playing:
    /// the new player starts at the current musical position,
    /// the run re-bases to it (the clock and its light cursor,
    /// both in musical time, run on untouched), and the old
    /// player fades out and stops. A player-init failure keeps
    /// the old player playing.
    private func swapPlayer(fileURL: URL, song: PreviewSong, speed newSpeed: Double, generation gen: Int) {
        guard gen == generation, let run = currentRun else { return }
        let position = currentPosition()
        guard let launched = launchPlayer(fileURL: fileURL, positionMs: position, speed: newSpeed) else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let oldPlayer = player
        player = launched.player
        basePosition = position
        startStamp = launched.startStamp
        run.rebase(basePosition: position, startStamp: launched.startStamp, speed: newSpeed)
        if let oldPlayer {
            oldPlayer.setVolume(0, fadeDuration: 0.04)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                oldPlayer.stop()
            }
        }
    }

    /// Rendered previews live in Caches: purgeable by the
    /// system, cleared at init, and select() keeps only the
    /// current song's files.
    nonisolated private static var renderDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("preview-render", isDirectory: true)
    }

    nonisolated private static func renderURL(hash: String, speed: Double) -> URL {
        renderDirectory.appendingPathComponent("\(hash)-\(Int((speed * 100).rounded())).wav")
    }

    /// A cached render is valid only at the exact expected
    /// byte size (44-byte header + interleaved int16 stereo),
    /// so a partial or stale file never plays.
    nonisolated private static func cacheValid(url: URL, notes: [(time: Int, key: Int)], speed: Double, samples: [[[Float]]]) -> Bool {
        let expected = 44 + placedNotes(notes: notes, speed: speed, samples: samples).totalFrames * 4
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int
        return size == expected
    }

    private func deleteCachedRenders(exceptHash hash: String) {
        let dir = Self.renderDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where !name.hasPrefix("\(hash)-") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Deterministic song identity for the cache filename:
    /// FNV-1a over the flat notes. Swift's Hasher is
    /// per-process randomized and must not name files.
    nonisolated private static func notesHash(_ flat: [Int]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for value in flat {
            var bits = UInt64(bitPattern: Int64(value))
            for _ in 0 ..< 8 {
                hash ^= bits & 0xff
                hash &*= 0x100000001b3
                bits >>= 8
            }
        }
        return String(hash, radix: 16)
    }

    /// Note start frames at a speed, and the render's total
    /// frame count (last sounding sample end, floored so even
    /// a sheet with no valid keys renders a short silence the
    /// player can open). Single source for the WAV header,
    /// the cache size check and the mixer.
    nonisolated private static func placedNotes(notes: [(time: Int, key: Int)], speed: Double, samples: [[[Float]]]) -> (placed: [(start: Int, key: Int)], totalFrames: Int) {
        var placed: [(start: Int, key: Int)] = []
        placed.reserveCapacity(notes.count)
        var total = 0
        for note in notes {
            guard note.key >= 0, note.key < samples.count else { continue }
            let start = max(0, Int((Double(note.time) / speed / 1000 * 48000).rounded()))
            placed.append((start: start, key: note.key))
            total = max(total, start + samples[note.key][0].count)
        }
        return (placed, max(total, 4800))
    }

    /// Render to a unique temp file, then move into the cache
    /// name: a cancelled or superseded render can never leave
    /// a partial file under the cache name, and two renders of
    /// the same song+speed never write the same file. If
    /// another render landed first, its file (identical
    /// content, exact size) is kept.
    nonisolated private static func renderToCache(notes: [(time: Int, key: Int)], speed: Double, samples: [[[Float]]], finalURL: URL) -> (peak: Float, elapsedMs: Double)? {
        let dir = finalURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tempURL = dir.appendingPathComponent(finalURL.lastPathComponent + "-\(UUID().uuidString).tmp")
        guard let result = renderSong(notes: notes, speed: speed, samples: samples, to: tempURL) else {
            return nil
        }
        do {
            try FileManager.default.moveItem(at: tempURL, to: finalURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            guard cacheValid(url: finalURL, notes: notes, speed: speed, samples: samples) else { return nil }
        }
        return result
    }

    /// Mix the score into a 16-bit PCM WAV: every note's
    /// sample summed at its start frame, at the old chain's
    /// gain (0.6 key volume × 0.9 submix = 0.54, so loudness
    /// is unchanged; sample peaks are ~-16 dB, so clipping is
    /// not expected — int16 conversion clamps as a safety and
    /// the peak is logged). Chunked at 2 s so even the
    /// longest song renders in bounded memory; cancellation
    /// is checked per chunk and deletes the partial file.
    /// Returns the mix peak and render time for the log, nil
    /// if cancelled or failed.
    nonisolated private static func renderSong(notes: [(time: Int, key: Int)], speed: Double, samples: [[[Float]]], to url: URL) -> (peak: Float, elapsedMs: Double)? {
        let renderStart = CACurrentMediaTime()
        let (placed, totalFrames) = placedNotes(notes: notes, speed: speed, samples: samples)
        let gain: Float = 0.54
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        var peak: Float = 0
        do {
            try handle.write(contentsOf: wavHeader(totalFrames: totalFrames))
            let chunkFrames = 96000
            var mix = [Float](repeating: 0, count: chunkFrames * 2)
            var pcm = [Int16](repeating: 0, count: chunkFrames * 2)
            var chunkStart = 0
            while chunkStart < totalFrames {
                if Task.isCancelled {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
                let frames = min(chunkFrames, totalFrames - chunkStart)
                let chunkEnd = chunkStart + frames
                for index in 0 ..< frames * 2 {
                    mix[index] = 0
                }
                mix.withUnsafeMutableBufferPointer { mixPtr in
                    for note in placed {
                        if note.start >= chunkEnd { break }
                        let sample = samples[note.key]
                        let sampleFrames = sample[0].count
                        if note.start + sampleFrames <= chunkStart { continue }
                        let srcStart = max(0, chunkStart - note.start)
                        let dstStart = max(0, note.start - chunkStart)
                        let count = min(sampleFrames - srcStart, frames - dstStart)
                        sample[0].withUnsafeBufferPointer { left in
                            sample[1].withUnsafeBufferPointer { right in
                                var dst = dstStart * 2
                                var src = srcStart
                                let end = srcStart + count
                                while src < end {
                                    mixPtr[dst] += left[src] * gain
                                    mixPtr[dst + 1] += right[src] * gain
                                    dst += 2
                                    src += 1
                                }
                            }
                        }
                    }
                }
                for index in 0 ..< frames * 2 {
                    let value = mix[index]
                    let magnitude = abs(value)
                    if magnitude > peak { peak = magnitude }
                    pcm[index] = Int16(min(1, max(-1, value)) * 32767)
                }
                // Int16 in memory is little-endian on arm64,
                // matching WAV PCM.
                let data = pcm.withUnsafeBufferPointer { ptr in
                    Data(bytes: ptr.baseAddress!, count: frames * 4)
                }
                try handle.write(contentsOf: data)
                chunkStart = chunkEnd
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return (peak, (CACurrentMediaTime() - renderStart) * 1000)
    }

    /// 44-byte RIFF/WAVE header, 16-bit PCM stereo 48 kHz,
    /// final sizes upfront (known before rendering).
    nonisolated private static func wavHeader(totalFrames: Int) -> Data {
        let dataBytes = totalFrames * 4
        var header = Data()
        header.reserveCapacity(44)
        func text(_ string: String) { header.append(contentsOf: string.utf8) }
        func u32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { header.append(contentsOf: $0) }
        }
        func u16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { header.append(contentsOf: $0) }
        }
        text("RIFF")
        u32(UInt32(36 + dataBytes))
        text("WAVE")
        text("fmt ")
        u32(16)
        u16(1)
        u16(2)
        u32(48000)
        u32(48000 * 4)
        u16(4)
        u16(16)
        text("data")
        u32(UInt32(dataBytes))
        return header
    }

    nonisolated private static func peakText(_ peak: Float) -> String {
        peak > 0 ? String(format: "%.1f", 20 * log10(Double(peak))) : "-inf"
    }
}

/// One playback run (build 15): the immutable note schedule
/// plus the timing base the background tick reads. The timing
/// triple (base, stamp, speed) is re-based by a speed swap on
/// the main thread while the run lives, so it sits behind one
/// lock; the notes, duration and light start cursor never
/// change after creation. The lock is only ever held for
/// scalar reads/writes, never across an await or another
/// lock, so it cannot deadlock.
///
/// It lives at file scope on purpose, and every member is
/// explicitly nonisolated: nested inside the @MainActor
/// PreviewStore it inherited MainActor isolation (run #47),
/// and merely moving it to file scope did NOT clear the
/// isolation in the Xcode 27 compiler — run #48 still
/// reported timing() as main-actor-isolated. Stating
/// nonisolated on each member is what makes the detached
/// clock task able to call them; the lock, not the actor, is
/// what makes the shared timing safe.
private final class PreviewRun: @unchecked Sendable {
    nonisolated let notes: [(time: Int, key: Int)]
    nonisolated let durationMs: Int
    nonisolated let startCursor: Int
    private nonisolated let lock = NSLock()
    private nonisolated(unsafe) var _basePosition: Double
    private nonisolated(unsafe) var _startStamp: CFTimeInterval
    private nonisolated(unsafe) var _speed: Double

    init(notes: [(time: Int, key: Int)], durationMs: Int, startCursor: Int, basePosition: Double, startStamp: CFTimeInterval, speed: Double) {
        self.notes = notes
        self.durationMs = durationMs
        self.startCursor = startCursor
        self._basePosition = basePosition
        self._startStamp = startStamp
        self._speed = speed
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
}
