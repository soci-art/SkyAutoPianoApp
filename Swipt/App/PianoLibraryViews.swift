import Foundation
import SwiftUI

/// Pages for the four library entries, the assistive dot and the
/// tutorial (NATIVE-PLAN §6). Batch 2 fleshed out the three song
/// libraries and the play queue; batch 3 finished the dot and
/// tutorial pages against mockups native-07 / native-08.

/// Light row highlight while this row's song is the one previewing
/// (§4); rows that are not previewing keep the system background.
private struct PianoRowHighlightModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.listRowBackground(Color.blue.opacity(0.16))
        } else {
            content
        }
    }
}

/// Three bars bouncing at different phases — the "this song is
/// sounding" face of the preview button (§4 allows a system
/// equivalent motion for the equalizer).
private struct PianoEqualizerBars: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(0 ..< 3, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white)
                        .frame(width: 3, height: CGFloat(5 + 9 * (0.5 + 0.5 * sin(t * 5 + Double(index) * 1.15))))
                }
            }
        }
        .frame(width: 15, height: 14)
    }
}

/// The round preview button at the end of a song row (§4
/// PreviewStore): a play glyph when the song is not loaded in the
/// preview player, animated equalizer bars while it is previewing,
/// ❚❚ while it is loaded but paused. All state comes from the one
/// shared PreviewStore — the row stores nothing, so switching songs
/// resets the previous row on its own.
@available(iOS 17.4, *)
private struct PianoPreviewButton: View {
    @ObservedObject private var preview = PreviewStore.shared
    let source: PreviewSong.Source
    let onPlay: () -> Void

    private var isCurrent: Bool { preview.current?.source == source }
    private var isPlaying: Bool { isCurrent && preview.isPlaying }

    var body: some View {
        Button {
            if isCurrent {
                preview.toggle()
            } else {
                onPlay()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isPlaying ? Color.blue : Color.blue.opacity(0.3))
                Circle()
                    .strokeBorder(Color.blue, lineWidth: 1.5)
                if isPlaying {
                    PianoEqualizerBars()
                } else if isCurrent {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: 1)
                }
            }
            .frame(width: 34, height: 34)
            .contentShape(Circle())
        }
        .buttonStyle(PianoPressButtonStyle(pressedScale: 0.92))
        .accessibilityLabel(String(localized: "Preview"))
    }
}

/// Two-line song row: name (up to two lines, semibold), then a fixed
/// meta line. At the end sit two independent round buttons —
/// preview (§4) on the left, add-to-queue on the right — while the
/// row body itself does nothing, so the two never collide.
@available(iOS 17.4, *)
private struct PianoSongRow: View {
    @ObservedObject private var preview = PreviewStore.shared
    let name: String
    let meta: String
    var rank: Int?
    var previewSource: PreviewSong.Source?
    var onPreview: (() -> Void)?
    let onAdd: () -> Void

    private var isPreviewPlaying: Bool {
        guard let previewSource else { return false }
        return preview.isPlaying && preview.current?.source == previewSource
    }

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                Text(verbatim: "\(rank)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                Text(verbatim: meta)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let previewSource, let onPreview {
                PianoPreviewButton(source: previewSource, onPlay: onPreview)
            }
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.blue, in: Circle())
            }
            .buttonStyle(PianoPressButtonStyle(pressedScale: 0.92))
        }
        .modifier(PianoRowHighlightModifier(active: isPreviewPlaying))
    }
}

@available(iOS 17.4, *)
struct PianoBuiltinListView: View {
    @ObservedObject private var preview = PreviewStore.shared
    @ObservedObject private var store = PianoStore.shared
    @State private var query = ""

    var body: some View {
        List {
            if preview.library.isEmpty {
                Text("Loading the Library…")
                    .foregroundStyle(.secondary)
            } else if sections.isEmpty {
                Text("No song matches. Try another title.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sections, id: \.letter) { section in
                    Section(section.letter) {
                        ForEach(section.entries) { entry in
                            PianoSongRow(
                                name: entry.n,
                                meta: metaText(for: entry),
                                previewSource: .builtin(entry.i),
                                onPreview: { preview.preview(builtin: entry.i) }
                            ) {
                                store.addToQueue(id: "b\(entry.i)")
                            }
                        }
                    }
                }
                Section {
                    Text(verbatim: String(format: String(localized: "All %lld Songs · Sorted A–Z · Tap the Round Button to Preview, Tap + to Add to the Play Queue"), preview.library.count))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .searchable(
            text: $query,
            prompt: Text(verbatim: String(format: String(localized: "Search Songs (%lld in Total)"), preview.library.count)))
        .navigationTitle("Built-in Library")
        .task { PreviewStore.shared.loadDataIfNeeded() }
    }

    /// "Author · N notes · duration", skipping an empty author.
    private func metaText(for entry: PianoLibraryEntry) -> String {
        [entry.a, "\(entry.c) 音", entry.durationText]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var sections: [(letter: String, entries: [PianoLibraryEntry])] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let shown = q.isEmpty
            ? preview.library
            : preview.library.filter { $0.n.lowercased().contains(q) || $0.a.lowercased().contains(q) }
        var groups: [String: [PianoLibraryEntry]] = [:]
        for entry in shown {
            groups[entry.section, default: []].append(entry)
        }
        return groups
            .map { (letter: $0.key, entries: $0.value) }
            .sorted { lhs, rhs in
                let l = lhs.letter, r = rhs.letter
                if l.first?.isLetter == true, r.first?.isLetter != true { return true }
                if l.first?.isLetter != true, r.first?.isLetter == true { return false }
                return l < r
            }
    }
}

@available(iOS 17.4, *)
struct PianoHotListView: View {
    @ObservedObject private var store = PianoStore.shared
    @State private var isRefreshing = false

    var body: some View {
        List {
            Section {
                Text("Merged from the NetEase Cloud Music, QQ Music, Kugou and Soda Music charts. Only songs in the built-in library are shown.")
                    .font(.subheadline)
                if let date = store.hotDate, !date.isEmpty {
                    Text(verbatim: String(format: String(localized: "Chart Date: %@"), date))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if store.hotRefreshFailed, !store.hotRows.isEmpty {
                    // The rows below are the cached chart from the
                    // last successful refresh — say so (§2 item 10).
                    Text("Refresh Failed — Showing the Last Chart")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button {
                    isRefreshing = true
                    Task {
                        await store.refreshHot()
                        isRefreshing = false
                    }
                } label: {
                    Text("Refresh the Chart")
                }
                .buttonStyle(PianoPressButtonStyle(mode: .plain))
                .disabled(isRefreshing)
            }
            if store.hotRows.isEmpty {
                Section {
                    Text(verbatim: store.hotRefreshFailed
                        ? String(localized: "The Chart Could Not Be Refreshed. Check the Connection and Try Again.")
                        : String(localized: "No chart yet. Tap Refresh the Chart."))
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(store.hotRows.enumerated()), id: \.offset) { index, row in
                        PianoSongRow(
                            name: row.name, meta: row.meta, rank: index + 1,
                            previewSource: .builtin(row.bid),
                            onPreview: { PreviewStore.shared.preview(builtin: row.bid) }
                        ) {
                            store.addToQueue(id: "b\(row.bid)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Hot Songs")
        .task {
            PreviewStore.shared.loadDataIfNeeded()
            await store.refreshHot()
        }
    }
}

@available(iOS 17.4, *)
struct PianoMineListView: View {
    @ObservedObject private var store = PianoStore.shared
    @State private var entries: [PianoSongEntry] = []
    @State private var query = ""

    var body: some View {
        List {
            if shown.isEmpty {
                Text("No imported songs yet. Import one with the clipboard or a file on the home page.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(shown) { entry in
                    PianoSongRow(
                        name: entry.name, meta: entry.meta,
                        previewSource: .mine(entry.id),
                        onPreview: { PreviewStore.shared.previewMine(id: entry.id) }
                    ) {
                        store.addToQueue(id: entry.id)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { entries = await store.deleteMine(id: entry.id) }
                        } label: {
                            Text("Delete")
                        }
                    }
                }
                Section {
                    Text("Tap the Round Button to Preview, Tap + to Add to the Play Queue")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $query, prompt: Text("Search My Library"))
        .navigationTitle("My Library")
        .task {
            PreviewStore.shared.loadDataIfNeeded()
            entries = await store.fetchMine()
        }
    }

    private var shown: [PianoSongEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty ? entries : entries.filter { $0.name.lowercased().contains(q) }
    }
}

@available(iOS 17.4, *)
struct PianoQueueListView: View {
    @ObservedObject private var store = PianoStore.shared

    var body: some View {
        List {
            // Acceptance fix ⑮ (reverses ③'s display rule at
            // Grace's word): the queue page shows the list in
            // shuffle mode too. Since engine 0.4.7 the list is
            // alphabetical in both modes — shuffle lives in the
            // service's pick order, never in this list — and
            // tapping a row plays that song (Grace, 2026-12-06).
            if store.queue.entries.isEmpty {
                Section {
                    Text("The play queue is empty. Add songs from the built-in or my library.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(store.queue.entries.enumerated()), id: \.offset) { index, entry in
                        VStack(alignment: .leading, spacing: 6) {
                            // Tap-to-play (engine 0.4.7): tapping
                            // the row's title block makes this
                            // entry the current song. A real Button
                            // on the press style, not a bare tap
                            // gesture — Grace, 2026-12-08: every
                            // tappable control must show feedback,
                            // and a gesture shows none. The button
                            // covers the HStack only, so the gear
                            // picker below keeps its own touches;
                            // the preview button inside keeps its
                            // own tap (nested buttons hand the tap
                            // to the innermost control).
                            Button {
                                store.playQueue(at: index)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(verbatim: "\(index + 1)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, alignment: .trailing)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: entry.name)
                                            .fontWeight(.semibold)
                                            .lineLimit(2)
                                        Text(verbatim: entry.meta)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isCurrent(index) {
                                        Text("Now Playing")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.green)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Color.green.opacity(0.22), in: Capsule())
                                    }
                                    // Playlist preview (fix ⑱):
                                    // the same round button the
                                    // library rows carry, fed from
                                    // the entry's own notes in
                                    // queue.json.
                                    PianoPreviewButton(source: .queue(entry.previewID)) {
                                        store.previewQueueEntry(at: index, previewID: entry.previewID)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PianoPressButtonStyle(mode: .plain))
                            // Per-song speed gear (acceptance fix
                            // ⑬): the same three presets as the
                            // global speed, plus "Global" = follow
                            // the global speed. Applies from the
                            // song's next start. Four small boxes,
                            // not the system's segmented picker —
                            // the same ghost-label glitch as the
                            // home speed control (Grace, 2026-12-08:
                            // 换吧).
                            HStack(spacing: 8) {
                                gearBox(index: index, title: String(localized: "Global"), value: 0)
                                gearBox(index: index, title: String(localized: "Slow"), value: 0.8)
                                gearBox(index: index, title: String(localized: "Original"), value: 1.0)
                                gearBox(index: index, title: String(localized: "Fast"), value: 1.25)
                            }
                            .padding(.leading, 36)
                        }
                    }
                    .onDelete { offsets in
                        if let index = offsets.first {
                            store.removeFromQueue(at: index)
                        }
                    }
                } header: {
                    Text(verbatim: queueHeader)
                } footer: {
                    Text("Tap a Song to Play It; Swipe Left to Remove a Song.")
                }
                // Acceptance fix ⑰: no Clear Play Queue button on
                // this page (Grace circled it: 不要这个). Clearing
                // stays available in the home page's play section.
            }
        }
        .navigationTitle("Play Queue")
        .task { await store.refreshQueue() }
    }

    /// "N Songs · Played in Order", or the shuffle wording in
    /// shuffle mode (fix ⑮: the list shows in both modes now).
    private var queueHeader: String {
        if store.queue.mode == "shuffle" {
            return String(format: String(localized: "%lld Songs · Shuffle Play"), store.queue.entries.count)
        }
        return String(format: String(localized: "%lld Songs · Played in Order"), store.queue.entries.count)
    }

    private func isCurrent(_ index: Int) -> Bool {
        (store.player.state == "playing" || store.player.state == "paused")
            && store.player.queueIndex == index + 1
    }

    /// One per-song speed box: the compact sibling of the home
    /// page's modeBox — same selected (blue) / unselected (filled,
    /// hairline border) language and the same press style, sized
    /// for four across inside a queue row.
    private func gearBox(index: Int, title: String, value: Double) -> some View {
        let selected = store.queue.entries.indices.contains(index)
            && store.queue.entries[index].gear == value
        return Button {
            store.setQueueGear(at: index, gear: value)
        } label: {
            Text(verbatim: title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? .white : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    selected ? Color.blue : Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if !selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(PianoPressButtonStyle())
    }
}

@available(iOS 17.4, *)
struct PianoDotView: View {
    @ObservedObject private var store = PianoStore.shared

    var body: some View {
        Form {
            Section("How to Use") {
                Text("Control playback from the AssistiveTouch dot once you are in the game — no need to switch back to the app: single tap = pause or resume, double tap = next song, long press = stop.")
                    .font(.subheadline)
            }
            // Pairing is done in Settings, so this page only ever
            // reads a snapshot of the pairing state when it opens.
            // Both automatic actions need pairing (§2 items 19/21),
            // so both sit in this section and both grey out unpaired.
            Section {
                Text("The app builds the three shortcuts in the Shortcuts app by itself. It only taps a button once it has positively identified it, and stops instead of guessing when the screen does not match.")
                    .font(.subheadline)
                PianoBlockButton(kind: .primary, title: String(localized: "Add Shortcuts Automatically (Pairing Required)"), disabled: !PairingStore.shared.isPaired || store.isBusy) {
                    store.addAllShortcuts()
                }
                PianoBlockButton(kind: .primary, title: String(localized: "Go to AssistiveTouch Automatically (Pairing Required)"), disabled: !PairingStore.shared.isPaired || store.isBusy) {
                    store.goToAssistive()
                }
            } header: {
                Text("One-Tap Add (Pairing Required)")
            } footer: {
                if !PairingStore.shared.isPaired {
                    Text("Pair first to use the automatic actions.")
                }
            }
            Section("Add Manually") {
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Pause / Resume”"), disabled: store.isBusy) {
                    store.addShortcut("pauseresume")
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Next Song”"), disabled: store.isBusy) {
                    store.addShortcut("next")
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Stop Playing”"), disabled: store.isBusy) {
                    store.addShortcut("stop")
                }
                Text("Binding Path: Settings → Accessibility → Touch → AssistiveTouch → Custom Actions (single tap = pause / resume, double tap = next song, long press = stop).")
                    .font(.subheadline)
            }
        }
        .navigationTitle("Assistive Dot (In-Game Control)")
    }
}

@available(iOS 17.4, *)
struct PianoTutorialView: View {
    var body: some View {
        List {
            Section("Getting Ready") {
                Text("1. Just open the app and play — the piano service gets itself ready, there is no switch to turn on. Before you enter the game, open LocalDevVPN and keep it connected (the Connection section on the home page shows the state); if you have not paired yet, pairing is done under “Pairing & Connection” in Settings.")
                Text("2. Open Sky, walk up to a piano, take out the instrument, and make sure all 15 keys are fully on screen.")
            }
            Section("Calibration (Required the First Time)") {
                Text("3. Back here, tap “Recognize Key Positions”. The app jumps into the game and photographs the keys, then test-taps keys 1 to 15 one by one to check them; once every key matches, tap “Save the Recognized Positions”.")
            }
            Section("Choosing Songs and Playing") {
                Text("4. Add songs from the built-in library or my library to the queue; your own sheets can be imported from the clipboard or a local file (only unencrypted Sky Studio JSON is accepted).")
                Text("5. Tap “Start Playing” and switch back to Sky; the service plays in the game on its own, you do not need to stay on this page.")
            }
            Section("Assistive Dot (In-Game Control)") {
                Text("6. In the Shortcuts app, create three shortcuts: for each, choose the “Run Piano Action” action and pick pause / resume, next song, and stop. Then in Settings → Accessibility → Touch → AssistiveTouch, turn the dot on and bind single tap to pause / resume, double tap to next song, and long press to stop.")
                Text("7. While playing, drag the dot to a corner of the screen so it does not sit on the piano keys.")
            }
            Section("Updates") {
                Text("8. Check for updates under App in Settings (the app also checks on launch and when it returns to the foreground, and shows a prompt when a new version is found); the library updates together with the app.")
            }
        }
        .navigationTitle("Tutorial")
    }
}
