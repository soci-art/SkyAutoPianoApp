import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Pages for the library, the play queue, the assistive dot and the
/// tutorial (NATIVE-PLAN §6). Stage direction: dark stage, amber
/// key-light, the Library is one page with a built-in / hot / mine
/// switch inside it, and the queue rows stagger in.

/// Light row highlight while this row's song is the one previewing
/// (§4); rows that are not previewing keep the stage background.
private struct PianoRowHighlightModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            content.listRowBackground(StageTheme.amber.opacity(0.16))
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
/// ❚❚ while it is loaded but paused. `isCurrent` / `isPlaying`
/// arrive as plain values from the parent, which subscribes to
/// the store once — the button itself never observes the store,
/// so a progress tick can't re-render every row (build 13).
/// Shared with the queue sheet and the Player, so it is
/// internal, not private.
@available(iOS 17.4, *)
struct PianoPreviewButton: View {
    let source: PreviewSong.Source
    let isCurrent: Bool
    let isPlaying: Bool
    let onPlay: () -> Void

    var body: some View {
        Button {
            if isCurrent {
                PreviewStore.shared.toggle()
            } else {
                onPlay()
            }
        } label: {
            ZStack {
                Circle()
                    .fill(isPlaying ? StageTheme.amber : StageTheme.amber.opacity(0.3))
                Circle()
                    .strokeBorder(StageTheme.amber, lineWidth: 1.5)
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
    let name: String
    let meta: String
    var rank: Int?
    var previewSource: PreviewSong.Source?
    /// Plain values from the parent (see PianoPreviewButton):
    /// whether this row's song is the previewing one, and
    /// whether it is sounding. No defaults — every call site
    /// must pass them, so a forgotten row can't silently show
    /// the wrong state. The row never observes the store.
    var isPreviewCurrent: Bool
    var isPreviewPlaying: Bool
    var onPreview: (() -> Void)?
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
                    .fontWeight(.semibold)
                    .lineLimit(2)
                Text(verbatim: meta)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let previewSource, let onPreview {
                PianoPreviewButton(source: previewSource, isCurrent: isPreviewCurrent, isPlaying: isPreviewPlaying, onPlay: onPreview)
            }
            Button(action: onAdd) {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(StageTheme.amber, in: Circle())
            }
            .buttonStyle(PianoPressButtonStyle(pressedScale: 0.92))
        }
        .modifier(PianoRowHighlightModifier(active: isPreviewPlaying))
    }
}

/// One Library page for all three song lists (Stage): a segmented
/// switch at the top — custom boxes, not the system's segmented
/// Picker, so the 2026-12-08 ghost-label glitch can't come back —
/// one search field, and the preview conductor pinned above the
/// tab bar while a song is previewing.
@available(iOS 17.4, *)
struct PianoLibraryView: View {
    private enum Segment: String, CaseIterable {
        case builtin
        case hot
        case mine
    }

    @ObservedObject private var preview = PreviewStore.shared
    @ObservedObject private var store = PianoStore.shared
    @State private var segment: Segment = .builtin
    @State private var query = ""
    @State private var mineEntries: [PianoSongEntry] = []
    @State private var isRefreshing = false
    @State private var appeared = false
    @State private var fileImporterPresented = false
    /// The built-in list as shown, cached (build 14): grouping
    /// and sorting 1093 songs ran on every body evaluation —
    /// every preview tick re-evaluated this page — so the
    /// sections are computed only when the library or the search
    /// text actually changes (see refreshSections), never per
    /// body evaluation.
    @State private var shownLibrary: [PianoLibraryEntry] = []
    @State private var builtinSections: [(letter: String, entries: [PianoLibraryEntry])] = []

    var body: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    segmentBox(title: String(localized: "Built-in Library"), segment: .builtin)
                    segmentBox(title: String(localized: "Hot Songs"), segment: .hot)
                    segmentBox(title: String(localized: "My Library"), segment: .mine)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowSeparator(.hidden)
            }
            .listRowBackground(Color.clear)

            switch segment {
            case .builtin:
                builtinContent
            case .hot:
                hotContent
            case .mine:
                mineContent
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(StageBackground())
        .searchable(text: $query, prompt: Text(verbatim: searchPrompt))
        .navigationTitle("曲库")
        .safeAreaInset(edge: .bottom) {
            if preview.current != nil {
                ConsoleMusicBar()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .pianoPageDestinations()
        // The system document picker, JSON or TXT (a .txt holds
        // the same Sky Studio JSON text). Cancelling it never
        // calls the handler and shows nothing — no form first,
        // no "cancelled" report after.
        .fileImporter(
            isPresented: $fileImporterPresented,
            allowedContentTypes: [.json, .plainText],
            allowsMultipleSelection: false,
            onCompletion: handlePickedFile)
        .task {
            PreviewStore.shared.loadDataIfNeeded()
            refreshSections()
            await store.refreshHot()
            mineEntries = await store.fetchMine()
        }
        // The built-in sections follow the library and the
        // search text only — a preview tick must not recompute
        // them (build 14).
        .onChangeCompat(of: preview.library) { _ in refreshSections() }
        .onChangeCompat(of: query) { _ in refreshSections() }
        // An import lands in the engine's library, not in this
        // view's snapshot — reload the list when the total moves.
        .onChangeCompat(of: store.mineTotal) { _ in
            Task { mineEntries = await store.fetchMine() }
        }
        .onAppear { appeared = true }
    }

    private var searchPrompt: String {
        switch segment {
        case .builtin:
            String(format: String(localized: "Search Songs (%lld in Total)"), shownLibrary.count)
        case .hot:
            String(localized: "Search Hot Songs")
        case .mine:
            String(localized: "Search My Library")
        }
    }

    private func segmentBox(title: String, segment: Segment) -> some View {
        let selected = self.segment == segment
        return Button {
            self.segment = segment
        } label: {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? .white : .primary)
                .background(
                    selected ? StageTheme.amber : StageTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(selected ? Color.clear : StageTheme.cardBorder, lineWidth: 1)
                }
        }
        .buttonStyle(PianoPressButtonStyle(mode: .plain, pressedScale: 0.96))
    }

    /// Whether `source` is the song the preview player has
    /// loaded, and whether it is sounding — plain values the
    /// rows take as input (build 13). One place, so all three
    /// library sections stay in sync.
    private func isPreviewCurrent(source: PreviewSong.Source) -> Bool {
        preview.current?.source == source
    }

    private func isPreviewPlaying(source: PreviewSong.Source) -> Bool {
        preview.isPlaying && preview.current?.source == source
    }

    // MARK: - Built-in

    @ViewBuilder
    private var builtinContent: some View {
        if preview.library.isEmpty {
            Section {
                Text("Loading the Library…")
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } else if builtinSections.isEmpty {
            Section {
                Text("No song matches. Try another title.")
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } else {
            ForEach(builtinSections, id: \.letter) { section in
                Section(section.letter) {
                    ForEach(Array(section.entries.enumerated()), id: \.element.i) { index, entry in
                        PianoSongRow(
                            name: entry.n,
                            meta: metaText(for: entry),
                            previewSource: .builtin(entry.i),
                            isPreviewCurrent: isPreviewCurrent(source: .builtin(entry.i)),
                            isPreviewPlaying: isPreviewPlaying(source: .builtin(entry.i)),
                            onPreview: { preview.preview(builtin: entry.i) }
                        ) {
                            store.addToQueue(id: "b\(entry.i)")
                        }
                        .modifier(StageRowStagger(index: index, appeared: appeared))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(StageTheme.cardBorder)
                    }
                }
            }
            Section {
                Text(verbatim: String(format: String(localized: "All %lld Songs · Sorted A–Z · Tap the Round Button to Preview, Tap + to Add to the Play Queue"), shownLibrary.count))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        }
    }

    /// "Author · N notes · duration", skipping an empty author.
    private func metaText(for entry: PianoLibraryEntry) -> String {
        [entry.a, "\(entry.c) 音", entry.durationText]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Built-in library as shown: songs under one minute are
    /// hidden (Grace, 2026-12-10; `d` is the last note's time in
    /// ms, ≈ the duration at default speed). Imported songs are
    /// not affected — this only shapes the built-in list and its
    /// search. The full index stays in PreviewStore.library so
    /// queue entries, PiP and the now-playing card keep their
    /// metadata for short songs already in the queue.
    ///
    /// Recomputed only from the library and the search text
    /// (build 14): the old computed form re-filtered, re-grouped
    /// and re-sorted 1093 songs on every body evaluation, and
    /// this page re-evaluates on every preview tick.
    private func refreshSections() {
        let filtered = preview.library.filter { $0.d >= 60_000 }
        shownLibrary = filtered
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let shown = q.isEmpty
            ? filtered
            : filtered.filter { $0.n.lowercased().contains(q) || $0.a.lowercased().contains(q) }
        var groups: [String: [PianoLibraryEntry]] = [:]
        for entry in shown {
            groups[entry.section, default: []].append(entry)
        }
        builtinSections = groups
            .map { (letter: $0.key, entries: $0.value) }
            .sorted { lhs, rhs in
                let l = lhs.letter, r = rhs.letter
                if l.first?.isLetter == true, r.first?.isLetter != true { return true }
                if l.first?.isLetter != true, r.first?.isLetter == true { return false }
                return l < r
            }
    }

    // MARK: - Hot

    @ViewBuilder
    private var hotContent: some View {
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
        .listRowBackground(Color.clear)

        if hotShown.isEmpty {
            Section {
                Text(verbatim: store.hotRefreshFailed
                    ? String(localized: "The Chart Could Not Be Refreshed. Check the Connection and Try Again.")
                    : String(localized: "No chart yet. Tap Refresh the Chart."))
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(Array(hotShown.enumerated()), id: \.offset) { index, row in
                    PianoSongRow(
                        name: row.name, meta: row.meta, rank: index + 1,
                        previewSource: .builtin(row.bid),
                        isPreviewCurrent: isPreviewCurrent(source: .builtin(row.bid)),
                        isPreviewPlaying: isPreviewPlaying(source: .builtin(row.bid)),
                        onPreview: { PreviewStore.shared.preview(builtin: row.bid) }
                    ) {
                        store.addToQueue(id: "b\(row.bid)")
                    }
                    .modifier(StageRowStagger(index: index, appeared: appeared))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(StageTheme.cardBorder)
                }
            }
        }
    }

    private var hotShown: [PianoHotRow] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty ? store.hotRows : store.hotRows.filter { $0.name.lowercased().contains(q) }
    }

    // MARK: - Mine

    @ViewBuilder
    private var mineContent: some View {
        // Import lives here now (build 12): the imported songs
        // appear in this list, so the result is visible at once.
        Section {
            PianoBlockButton(kind: .primary, title: String(localized: "Import from Clipboard (Sky Studio JSON)"), disabled: store.isBusy) {
                store.importFromClipboard()
            }
            PianoBlockButton(kind: .secondary, title: String(localized: "Import from a Local File"), disabled: store.isBusy) {
                fileImporterPresented = true
            }
        }
        .listRowBackground(Color.clear)

        if mineShown.isEmpty {
            Section {
                Text("No imported songs yet. Import one with the clipboard or a file.")
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(Array(mineShown.enumerated()), id: \.element.id) { index, entry in
                    PianoSongRow(
                        name: entry.name, meta: entry.meta,
                        previewSource: .mine(entry.id),
                        isPreviewCurrent: isPreviewCurrent(source: .mine(entry.id)),
                        isPreviewPlaying: isPreviewPlaying(source: .mine(entry.id)),
                        onPreview: { PreviewStore.shared.previewMine(id: entry.id) }
                    ) {
                        store.addToQueue(id: entry.id)
                    }
                    .modifier(StageRowStagger(index: index, appeared: appeared))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(StageTheme.cardBorder)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { mineEntries = await store.deleteMine(id: entry.id) }
                        } label: {
                            Text("Delete")
                        }
                    }
                }
            }
            Section {
                Text("Tap the Round Button to Preview, Tap + to Add to the Play Queue")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .listRowBackground(Color.clear)
        }
    }

    private var mineShown: [PianoSongEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return q.isEmpty ? mineEntries : mineEntries.filter { $0.name.lowercased().contains(q) }
    }

    /// A file came back from the system picker: read its bytes
    /// (the URL is security-scoped) and hand them to the engine.
    /// Every outcome leaves a trace — a picked file that produces
    /// nothing is a bug, not a cancel (build 12: a .json tap did
    /// exactly that and left no log line, no dialog, nothing).
    private func handlePickedFile(_ result: Result<[URL], Error>) {
        switch result {
        case let .failure(error):
            AppLogLine("Import", "picker failed: \(error.localizedDescription)")
            store.reportImportReadFailure(error)
        case let .success(urls):
            guard let url = urls.first else {
                AppLogLine("Import", "picker returned no file")
                store.report = AlertState(
                    title: String(localized: "File Import"),
                    message: String(localized: "No file was picked."))
                return
            }
            AppLogLine("Import", "picked \(url.lastPathComponent)")
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                store.importFileData(name: url.lastPathComponent, data: data)
            } catch {
                store.reportImportReadFailure(error)
            }
        }
    }
}

@available(iOS 17.4, *)
struct PianoQueueListView: View {
    @ObservedObject private var store = PianoStore.shared
    @ObservedObject private var preview = PreviewStore.shared
    @State private var appeared = false

    var body: some View {
        List {
            // Build 8 (Grace, 2026-12-10): shuffle is gone, so
            // the queue is one alphabetical list and its rows are
            // display-only — tapping a row no longer plays the
            // song. The preview button and the gear picker keep
            // their own touches; swipe left still removes a song.
            if store.queue.entries.isEmpty {
                Section {
                    Text("The play queue is empty. Add songs from the built-in or my library.")
                        .foregroundStyle(.secondary)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(Array(store.queue.entries.enumerated()), id: \.offset) { index, entry in
                        VStack(alignment: .leading, spacing: 6) {
                            // Build 8 (Grace, 2026-12-10): the row
                            // is display-only — tapping it no longer
                            // plays the song. The preview button
                            // inside keeps its own tap and the gear
                            // picker below keeps its own touches.
                            StageQueueEntryTopRow(
                                index: index,
                                entry: entry,
                                isCurrent: isCurrent(index),
                                isPreviewCurrent: preview.current?.source == .queue(entry.previewID),
                                isPreviewPlaying: preview.isPlaying && preview.current?.source == .queue(entry.previewID)
                            )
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
                        .modifier(StageRowStagger(index: index, appeared: appeared))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(StageTheme.cardBorder)
                    }
                    .onDelete { offsets in
                        if let index = offsets.first {
                            store.removeFromQueue(at: index)
                        }
                    }
                } header: {
                    Text(verbatim: queueHeader)
                } footer: {
                    Text("Swipe Left to Remove a Song.")
                }
                // Build 12: Clear Play Queue is gone entirely —
                // no clear button anywhere in the app; delete songs
                // with a left swipe.
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(StageBackground())
        .navigationTitle("Play Queue")
        .safeAreaInset(edge: .bottom) {
            if preview.current != nil {
                ConsoleMusicBar()
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
        }
        .pianoPageDestinations()
        .task { await store.refreshQueue() }
        .onAppear { appeared = true }
    }

    /// "N Songs · Played in Order" (build 8: shuffle is gone,
    /// so the header no longer has a shuffle variant).
    private var queueHeader: String {
        String(format: String(localized: "%lld Songs · Played in Order"), store.queue.entries.count)
    }

    private func isCurrent(_ index: Int) -> Bool {
        (store.player.state == "playing" || store.player.state == "paused")
            && store.player.queueIndex == index + 1
    }

    /// One per-song speed box: the compact sibling of the home
    /// page's speed boxes — same selected (amber) / unselected
    /// (dark card, hairline border) language and the same press
    /// style, sized for four across inside a queue row.
    private func gearBox(index: Int, title: String, value: Double) -> some View {
        let selected = store.queue.entries.indices.contains(index)
            && store.queue.entries[index].gear == value
        return Button {
            store.setQueueGear(at: index, gear: value)
        } label: {
            Text(verbatim: title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(selected ? .black : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    selected ? StageTheme.amber : StageTheme.cardBackground,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if !selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(StageTheme.cardBorder, lineWidth: 1)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StageCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("How to Use")
                            .font(.headline)
                        Text("Control playback from the AssistiveTouch dot once you are in the game — no need to switch back to the app: single tap = pause or resume, double tap = next song, long press = open the song picker.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                // Pairing is done in Settings, so this page only ever
                // reads a snapshot of the pairing state when it opens.
                // Both automatic actions need pairing (§2 items 19/21),
                // so both sit in this section and both grey out unpaired.
                StageCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("One-Tap Add (Pairing Required)")
                            .font(.headline)
                        Text("The app builds the three shortcuts in the Shortcuts app by itself. It only taps a button once it has positively identified it, and stops instead of guessing when the screen does not match.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        PianoBlockButton(kind: .primary, title: String(localized: "Add Shortcuts Automatically (Pairing Required)"), disabled: !PairingStore.shared.isPaired || store.isBusy) {
                            store.addAllShortcuts()
                        }
                        PianoBlockButton(kind: .primary, title: String(localized: "Go to AssistiveTouch Automatically (Pairing Required)"), disabled: !PairingStore.shared.isPaired || store.isBusy) {
                            store.goToAssistive()
                        }
                        if !PairingStore.shared.isPaired {
                            Text("Pair first to use the automatic actions.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                StageCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Add Manually")
                            .font(.headline)
                        PianoBlockButton(kind: .secondary, title: String(localized: "Add “Pause / Resume”"), disabled: store.isBusy) {
                            store.addShortcut("pauseresume")
                        }
                        PianoBlockButton(kind: .secondary, title: String(localized: "Add “Next Song”"), disabled: store.isBusy) {
                            store.addShortcut("next")
                        }
                        PianoBlockButton(kind: .secondary, title: String(localized: "Add “Switch Song”"), disabled: store.isBusy) {
                            store.addShortcut("switchsong")
                        }
                        Text("Binding Path: Settings → Accessibility → Touch → AssistiveTouch → Custom Actions (single tap = pause / resume, double tap = next song, long press = song picker).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                // Breathing room so the floating tab bar never
                // covers the last card.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("Assistive Dot (In-Game Control)")
    }
}

@available(iOS 17.4, *)
struct PianoTutorialView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                tutorialStep(
                    number: 1,
                    title: "配对",
                    body: "打开 LocalDevVPN，设置里导入配对文件，或者无线配对（配对码上灵动岛）。"
                )
                tutorialStep(
                    number: 2,
                    title: "选歌",
                    body: "曲库里挑歌，点试听先听听，喜欢的加进播放列表。"
                )
                tutorialStep(
                    number: 3,
                    title: "进游戏",
                    body: "演奏页点「进入游戏」进光遇，再点小圆点开始弹。第一次用先认一下键位：设置里的「键位校准」，认好保存下来。"
                )
                tutorialStep(
                    number: 4,
                    title: "切歌",
                    body: "长按小圆点，队列对话框弹出，点一首就切过去。先在快捷指令里建好一步「取播放列表」，再去辅助触控里把长按绑到它。"
                )
                StageCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text(verbatim: "点")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(width: 34, height: 34)
                                .background(.orange, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text("小圆点长按 = 选歌对话框")
                                .font(.headline)
                        }
                        Text("快捷指令里一步：运行弹琴操作 → 取播放列表。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("设置 → 辅助功能 → 触控 → 辅助触控里，把长按绑到「取播放列表」上。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                // Breathing room so the floating tab bar never
                // covers the last card.
                Color.clear.frame(height: 60)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
        .background(StageBackground())
        .navigationTitle("使用教程")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func tutorialStep(number: Int, title: String, body: String) -> some View {
        StageCard {
            HStack(alignment: .top, spacing: 12) {
                Text(verbatim: "\(number)")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 34, height: 34)
                    .background(StageTheme.amber, in: Circle())
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title)
                        .font(.headline)
                    Text(verbatim: body)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
