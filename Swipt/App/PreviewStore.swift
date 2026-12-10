import AudioToolbox
import AVFoundation
import Combine
import Foundation
import QuartzCore
import SwiftUI

struct PianoLibraryEntry: Decodable, Identifiable {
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
    @Published private(set) var positionMs: Double = 0
    /// Per-key light intensity, 15 entries (1 = lit, 0.35 = afterglow).
    @Published private(set) var keyLights: [Double] = Array(repeating: 0, count: 15)
    @Published private(set) var library: [PianoLibraryEntry] = []
    @Published private(set) var dataReady = false

    private static let lastSourceKey = "piano.preview.lastSource"
    private static let lastTitleKey = "piano.preview.lastTitle"
    private static let lastAuthorKey = "piano.preview.lastAuthor"

    private var songsNotes: [[Int]] = []
    private var mySongs: [PianoMySongFile] = []
    /// Inline notes of playlist entries previewed in this session,
    /// keyed by the entry's preview identity (fix ⑱).
    private var queueNotes: [String: [Int]] = [:]
    private var loadingTask: Task<Void, Never>?
    private var speed: Double = 1
    private var speedCancellable: AnyCancellable?

    // Playback state.
    private var notes: [(time: Int, key: Int)] = []
    private var nextNote = 0
    private var clockTask: Task<Void, Never>?
    private var startStamp: CFTimeInterval = 0
    private var basePosition: Double = 0
    private var firedAt: [CFTimeInterval] = Array(repeating: 0, count: 15)

    // Audio: one player pair per key (15 keys × 2 nodes), so
    // re-striking a key cuts that key's old note with a short
    // release fade on the idle node instead of stealing a shared
    // voice — dense songs no longer queue 30+ full-volume samples
    // on 24 round-robin players. All pairs feed one submix through
    // a dynamics processor (limiter), then the main mixer.
    private let engine = AVAudioEngine()
    private var keyNodes: [[AVAudioPlayerNode]] = []
    private var activeSlot: [Int] = Array(repeating: 0, count: 15)
    private var submix: AVAudioMixerNode?
    private var stopFadeTask: Task<Void, Never>?
    private var buffers: [AVAudioPCMBuffer] = []
    private var audioReady = false
    /// Per-key gain: the samples are full-volume piano, so each
    /// node runs at 0.6 before the limiter.
    private let keyVolume: Float = 0.6
    /// Last time the decay sweep published key lights (throttled
    /// to 100ms; strikes light their key at once).
    private var lastLightPublish: CFTimeInterval = 0
    /// Last time the tick published the position (throttled to
    /// 200ms, build 13). The tick itself still runs every 25ms
    /// and fires notes on time from its own local position; only
    /// the @Published value is throttled, so the progress bar and
    /// time text refresh at most 5 times a second instead of 40
    /// — and the library and queue pages stop re-rendering on
    /// every tick. Direct assignments (select / pause / natural
    /// end) still publish at once: those are state changes, not
    /// the periodic tick.
    private var lastPositionPublish: CFTimeInterval = 0

    private init() {
        // Idle card (§4): the last previewed song, restored from its
        // snapshot; the first library song takes over once the index
        // has loaded and nothing was ever previewed.
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Self.lastSourceKey) {
            let title = defaults.string(forKey: Self.lastTitleKey) ?? ""
            let author = defaults.string(forKey: Self.lastAuthorKey) ?? ""
            if raw.hasPrefix("b"), let id = Int(raw.dropFirst()) {
                current = PreviewSong(source: .builtin(id), title: title, author: author, noteCount: 0, durationMs: 0)
            } else if raw.hasPrefix("m") {
                current = PreviewSong(source: .mine(String(raw.dropFirst())), title: title, author: author, noteCount: 0, durationMs: 0)
            }
        }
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

    private func loadData() async {
        let store = SwipletStore.shared
        guard let assets = store.assetsDirectory(of: SwipletStore.bundledID),
              let dataDirectory = store.dataDirectory(of: SwipletStore.bundledID) else { return }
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
        library = loaded.0
        songsNotes = loaded.1
        mySongs = loaded.2
        dataReady = true
        // Fill in the idle song's real metadata, or adopt the first
        // library song when nothing was ever previewed.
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
        } else if let first = library.first {
            current = PreviewSong(
                source: .builtin(first.i), title: first.n, author: first.a,
                noteCount: first.c, durationMs: first.d)
        }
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

    func preview(builtin id: Int) {
        loadDataIfNeeded()
        guard let entry = library.first(where: { $0.i == id }) else { return }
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
        queueNotes[id] = flatNotes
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
        positionMs = 0
        basePosition = 0
        nextNote = 0
        keyLights = Array(repeating: 0, count: 15)
        let defaults = UserDefaults.standard
        switch song.source {
        case .builtin(let id): defaults.set("b\(id)", forKey: Self.lastSourceKey)
        case .mine(let id): defaults.set("m\(id)", forKey: Self.lastSourceKey)
        case .queue: break // Session-only; the idle card can't reload it after a relaunch.
        }
        defaults.set(song.title, forKey: Self.lastTitleKey)
        defaults.set(song.author, forKey: Self.lastAuthorKey)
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
        rebuildNotes(from: flat)
        guard prepareAudio() else { return }
        // A pause fade in flight is cancelled and the submix gain
        // restored; nodes stopped by pause/select start again
        // (play() on an already-playing node is a no-op).
        stopFadeTask?.cancel()
        stopFadeTask = nil
        submix?.volume = 0.9
        for pair in keyNodes { for player in pair { player.play() } }
        if positionMs >= Double(song.durationMs) {
            positionMs = 0
            basePosition = 0
            nextNote = 0
        } else {
            basePosition = positionMs
        }
        startStamp = CACurrentMediaTime()
        isPlaying = true
        startClock()
    }

    func pause() {
        positionMs = currentPosition()
        stopClock()
        isPlaying = false
        // Pause stops the sound, not just the clock: every key
        // player fades out over ~80ms and stops, so no scheduled
        // sample keeps sounding after the pause.
        stopAllPlayers(immediate: false)
        keyLights = Array(repeating: 0, count: 15)
    }

    private func rebuildNotes(from flat: [Int]) {
        var list: [(time: Int, key: Int)] = []
        list.reserveCapacity(flat.count / 2)
        var index = 0
        while index + 1 < flat.count {
            list.append((time: flat[index], key: flat[index + 1]))
            index += 2
        }
        notes = list.sorted { $0.time < $1.time }
    }

    private func applySpeed(_ value: Double) {
        guard value != speed else { return }
        if isPlaying {
            basePosition = currentPosition()
            startStamp = CACurrentMediaTime()
        }
        speed = value
    }

    private func currentPosition() -> Double {
        if isPlaying {
            return basePosition + (CACurrentMediaTime() - startStamp) * 1000 * speed
        }
        return positionMs
    }

    // MARK: - Clock

    private func startClock() {
        stopClock()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
    }

    private func stopClock() {
        clockTask?.cancel()
        clockTask = nil
    }

    private func tick() {
        guard isPlaying, let current else { return }
        let position = currentPosition()
        // Notes fire from the tick's own local `position`, so the
        // publish throttle below never delays a note — only the
        // @Published value is throttled (see lastPositionPublish).
        let now = CACurrentMediaTime()
        if now - lastPositionPublish >= 0.2 {
            lastPositionPublish = now
            positionMs = position
        }
        while nextNote < notes.count, Double(notes[nextNote].time) <= position {
            let note = notes[nextNote]
            if note.key >= 0, note.key < 15 {
                strike(key: note.key)
            }
            nextNote += 1
        }
        updateLights()
        if position > Double(current.durationMs) + 400 {
            // Natural end: stop, rewind, keep the song on the card.
            // The sound stops with the song — every player fades
            // out and stops, like pause.
            stopClock()
            isPlaying = false
            stopAllPlayers(immediate: false)
            positionMs = 0
            basePosition = 0
            nextNote = 0
            notes = []
            keyLights = Array(repeating: 0, count: 15)
        }
    }

    private func updateLights() {
        // The tick runs every 25ms; the decay sweep publishes at
        // most every 100ms — strikes light their key at once (see
        // strike), so nothing here is time-critical.
        let now = CACurrentMediaTime()
        guard now - lastLightPublish >= 0.1 else { return }
        lastLightPublish = now
        var lights = keyLights
        for key in 0 ..< 15 where firedAt[key] > 0 {
            let age = now - firedAt[key]
            lights[key] = age < 0.08 ? 1 : age < 0.32 ? 0.35 : 0
        }
        if lights != keyLights {
            keyLights = lights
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
    private func stopAllPlayers(immediate: Bool) {
        stopFadeTask?.cancel()
        stopFadeTask = nil
        guard audioReady else { return }
        if immediate {
            for pair in keyNodes { for player in pair { player.stop() } }
            submix?.volume = 0.9
        } else {
            stopFadeTask = Task { [weak self] in
                guard let self else { return }
                for step in 1 ... 4 {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                    if Task.isCancelled { return }
                    self.submix?.volume = 0.9 * Float(1 - Double(step) / 4)
                }
                if Task.isCancelled { return }
                for pair in self.keyNodes { for player in pair { player.stop() } }
                self.submix?.volume = 0.9
            }
        }
    }

    /// Fade one node's old note out over ~30ms, then stop it.
    /// Aborts at once if the node is struck again mid-fade (it
    /// became the sounding slot again) — the volume ramp must
    /// never touch a live note.
    private func fadeOutKeyNode(_ node: AVAudioPlayerNode, key: Int, slot: Int) {
        Task { [weak self] in
            guard let self else { return }
            for step in 1 ... 3 {
                try? await Task.sleep(nanoseconds: 10_000_000)
                if Task.isCancelled { return }
                guard self.activeSlot.indices.contains(key), self.activeSlot[key] != slot else { return }
                node.volume = self.keyVolume * Float(1 - Double(step) / 3)
            }
            if Task.isCancelled { return }
            guard self.activeSlot.indices.contains(key), self.activeSlot[key] != slot else { return }
            node.stop()
        }
    }

    private func strike(key: Int) {
        guard audioReady, key < buffers.count, key < keyNodes.count else { return }
        // Re-striking a key cuts that key's old note first: the old
        // node fades out on its own, the new note starts at once
        // on the pair's idle node.
        let slot = activeSlot[key]
        let other = 1 - slot
        fadeOutKeyNode(keyNodes[key][slot], key: key, slot: slot)
        let node = keyNodes[key][other]
        node.stop()
        node.volume = keyVolume
        node.scheduleBuffer(buffers[key], at: nil, options: [], completionHandler: nil)
        node.play()
        activeSlot[key] = other
        // Light the key at once: the strike is the timing signal;
        // the tick only decays, throttled to 100ms.
        keyLights[key] = 1
        firedAt[key] = CACurrentMediaTime()
    }
}
