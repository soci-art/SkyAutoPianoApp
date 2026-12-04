import SwiftUI

/// Batch-1 staging pages for the four library entries, the assistive
/// dot and the tutorial (NATIVE-PLAN §6): simple native lists over
/// the same data sources the full pages will use, so no entry on the
/// home page is ever a dead button. Batch 2 fleshes the three song
/// libraries out; batch 3 the dot and tutorial pages.

/// Two-line song row: name (up to two lines), then a fixed meta line,
/// with a round add button at the end.
private struct PianoSongRow: View {
    let name: String
    let meta: String
    var rank: Int?
    let onAdd: () -> Void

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
                    .lineLimit(2)
                Text(verbatim: meta)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(.blue, in: Circle())
            }
            .buttonStyle(PianoPressButtonStyle())
        }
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
                                meta: "\(entry.a) · \(entry.c) 音 · \(entry.durationText)"
                            ) {
                                store.addToQueue(id: "b\(entry.i)")
                            }
                        }
                    }
                }
            }
        }
        .searchable(
            text: $query,
            prompt: Text(verbatim: String(format: String(localized: "Search Songs (%lld in Total)"), preview.library.count)))
        .navigationTitle("Built-in Library")
        .task { PreviewStore.shared.loadDataIfNeeded() }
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
                Button {
                    isRefreshing = true
                    Task {
                        await store.refreshHot()
                        isRefreshing = false
                    }
                } label: {
                    Text("Refresh the Chart")
                }
                .disabled(isRefreshing)
            }
            if store.hotRows.isEmpty {
                Section {
                    Text("No chart yet. Tap Refresh the Chart.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(store.hotRows.enumerated()), id: \.offset) { index, row in
                        PianoSongRow(name: row.name, meta: row.meta, rank: index + 1) {
                            store.addToQueue(id: "b\(row.bid)")
                        }
                    }
                }
            }
        }
        .navigationTitle("Hot Songs")
        .task { await store.refreshHot() }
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
                    PianoSongRow(name: entry.name, meta: entry.meta) {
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
            }
        }
        .searchable(text: $query, prompt: Text("Search My Library"))
        .navigationTitle("My Library")
        .task {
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
    @State private var clearAlert: AlertState?

    var body: some View {
        List {
            if store.queue.mode == "shuffle" {
                Section {
                    Text("Random Queue")
                        .foregroundStyle(.secondary)
                }
            }
            if store.queue.entries.isEmpty {
                Section {
                    Text("The play queue is empty. Add songs from the built-in or my library.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(Array(store.queue.entries.enumerated()), id: \.offset) { index, entry in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: entry.name)
                                    .lineLimit(2)
                                Text(verbatim: entry.meta)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isCurrent(index) {
                                Text("Now Playing")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.green, in: Capsule())
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        if let from = offsets.first {
                            store.moveInQueue(from: from, to: destination)
                        }
                    }
                    .onDelete { offsets in
                        if let index = offsets.first {
                            store.removeFromQueue(at: index)
                        }
                    }
                }
                Section {
                    PianoBlockButton(kind: .danger, title: String(localized: "Clear Play Queue")) {
                        clearAlert = AlertState(
                            title: String(localized: "Clear Play Queue"),
                            message: String(localized: "Clear the Play Queue?"),
                            actions: [
                                AlertState.Action(label: String(localized: "Cancel"), role: .cancel) {},
                                AlertState.Action(label: String(localized: "Clear Play Queue"), role: .destructive) {
                                    store.clearQueue()
                                },
                            ])
                    }
                }
            }
        }
        .navigationTitle("Play Queue")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                EditButton()
            }
        }
        .alert($clearAlert)
        .task { await store.refreshQueue() }
    }

    private func isCurrent(_ index: Int) -> Bool {
        (store.player.state == "playing" || store.player.state == "paused")
            && store.player.queueIndex == index + 1
    }
}

@available(iOS 17.4, *)
struct PianoDotView: View {
    @ObservedObject private var store = PianoStore.shared

    var body: some View {
        Form {
            Section {
                Text("Single-tap the dot: pause / resume; double-tap: next song; long-press: stop. Bind one shortcut to each gesture in Settings → Accessibility → Touch → AssistiveTouch, and you never need to leave the game while playing. Keep the dot in a corner of the screen, off the piano keys.")
                    .font(.subheadline)
            }
            // Pairing is done in Settings, so this page only ever
            // reads a snapshot of the pairing state when it opens.
            Section {
                PianoBlockButton(kind: .primary, title: String(localized: "Add Shortcuts Automatically (Pairing Required)"), disabled: !PairingStore.shared.isPaired || store.isBusy) {
                    store.addAllShortcuts()
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Pause / Resume”"), disabled: store.isBusy) {
                    store.addShortcut("pauseresume")
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Next Song”"), disabled: store.isBusy) {
                    store.addShortcut("next")
                }
                PianoBlockButton(kind: .secondary, title: String(localized: "Add “Stop Playing”"), disabled: store.isBusy) {
                    store.addShortcut("stop")
                }
            } footer: {
                if !PairingStore.shared.isPaired {
                    Text("Pair first to use the automatic actions.")
                }
            }
            Section {
                Text("Binding Path: Settings → Accessibility → Touch → AssistiveTouch → Custom Actions (single tap = pause / resume, double tap = next song, long press = stop).")
                    .font(.subheadline)
                PianoBlockButton(kind: .primary, title: String(localized: "Go to AssistiveTouch Automatically (Pairing Required)"), disabled: store.isBusy) {
                    store.goToAssistive()
                }
            }
        }
        .navigationTitle("Assistive Dot")
    }
}

@available(iOS 17.4, *)
struct PianoTutorialView: View {
    var body: some View {
        List {
            Section("Getting Ready") {
                Text("1. Open LocalDevVPN and make sure it is connected (the Connection section on the home page shows the state); pairing is done under “Pairing & Connection” in Settings.")
                Text("2. Open Sky, walk up to a piano, take out the instrument, and make sure all 15 keys are fully on screen.")
            }
            Section("Calibration (Required the First Time)") {
                Text("3. Back here, tap “Recognize Key Positions”. Recognition test-plays all 15 keys one by one; only save the recognized positions once every key matches.")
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
