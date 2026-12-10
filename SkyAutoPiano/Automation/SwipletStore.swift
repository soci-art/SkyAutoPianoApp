import Foundation
import LibSwipt
import Perception
import UIKit
internal import SwiptHost
import UniformTypeIdentifiers
import os

extension UTType {
    nonisolated static let swiplet = UTType(exportedAs: "io.nekohasekai.swipt.swiplet", conformingTo: .zip)
}

@Perceptible
final class SwipletStore {
    static let shared = SwipletStore()
    nonisolated static let directory = AppDirectory.support
        .appendingPathComponent("Swiplets", isDirectory: true)
    nonisolated static let caches = AppDirectory.caches.appendingPathComponent("Swiplets", isDirectory: true)

    private(set) var ids: [String] = []
    private(set) var directories: [String: URL] = [:]
    private(set) var icons: [String: SwipletIcon] = [:]
    private(set) var titles: [String: String] = [:]
    private(set) var versions: [String: String] = [:]
    private(set) var interfaces: [String: SwipletEntry] = [:]
    private(set) var actions: [String: [SwipletAction]] = [:]
    private(set) var withServices: Set<String> = []
    private(set) var services: [String: SwipletService] = [:]
    private(set) var outdated: Set<String> = []
    private var manifests: [String: LibSwiptSwipletManifest] = [:]

    private init() {}

    func reload() {
        let swiplets: [LibSwiptSwipletInfo]
        do {
            swiplets = try Platform.shared.swiplets()
        } catch {
            ErrorAlert.shared.report(String(localized: "Couldn’t Load the Piano"), error: error)
            return
        }
        manifests = Dictionary(uniqueKeysWithValues: swiplets.compactMap { swiplet in swiplet.manifest.map { (swiplet.id_, $0) } })
        directories = Dictionary(uniqueKeysWithValues: swiplets.map { ($0.id_, URL(fileURLWithPath: $0.directory, isDirectory: true)) })
        titles = manifests.mapValues { manifest in
            let title = Self.preferredName(manifest)
            return title.isEmpty ? manifest.id_ : title
        }
        versions = manifests.mapValues(\.version)
        outdated = Set(swiplets.filter(\.needsUpdate).map(\.id_))
        do {
            let storedIDs = try SwipletDatabase.swiplets()
            let added = swiplets.map(\.id_).filter { !storedIDs.contains($0) }
            ids = storedIDs.filter { directories[$0] != nil } + added.sorted { (titles[$0] ?? $0).localizedStandardCompare(titles[$1] ?? $1) == .orderedAscending }
            if ids != storedIDs {
                try SwipletDatabase.setSwipletIDs(ids)
            }
        } catch {
            AppDirectory.logger.error("load the swiplet order: \(error, privacy: .public)")
        }
        icons = directories.mapValues { SwipletIcon.load(from: $0) }
        interfaces = directories.filter { !outdated.contains($0.key) }.compactMapValues { directory in
            let entry = directory
                .appendingPathComponent(LibSwiptSwipletSourceFolder, isDirectory: true)
                .appendingPathComponent(LibSwiptSwipletInterfaceFile)
            guard let modified = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return SwipletEntry(url: entry, modified: modified)
        }
        actions = manifests.mapValues { manifest in
            (manifest.actions()?.toArray() ?? []).map { action in
                SwipletAction(
                    name: action.name, title: action.title, description: action.summary, shortcuts: action.exposed(LibSwiptCallerShortcuts))
            }
        }
        withServices = Set(manifests.filter { $0.value.service && !outdated.contains($0.key) }.keys)
        services = Dictionary(uniqueKeysWithValues: withServices.map { ($0, Platform.shared.serviceState(of: $0)) })
    }

    func reorder(_ ids: [String]) {
        self.ids = ids
        do {
            try SwipletDatabase.setSwipletIDs(ids)
        } catch {
            AppDirectory.logger.error("save the swiplet order: \(error, privacy: .public)")
        }
    }

    var hasEnabledServices: Bool {
        services.values.contains(where: \.enabled)
    }

    func service(of id: String) -> SwipletService {
        services[id] ?? SwipletService()
    }

    func dataDirectory(of id: String) -> URL? {
        directories[id]?.appendingPathComponent(LibSwiptSwipletDataFolder, isDirectory: true)
    }

    func assetsDirectory(of id: String) -> URL? {
        directories[id]?.appendingPathComponent(LibSwiptSwipletAssetsFolder, isDirectory: true)
    }

    nonisolated static func cacheDirectory(of id: String) -> URL {
        caches.appendingPathComponent(id, isDirectory: true)
    }

    func clearData(of id: String) async throws {
        try await Platform.shared.clearSwipletData(id)
    }

    func serviceChanged(_ id: String, to service: SwipletService) {
        services[id] = service
        SwiptHostModule.send("service", to: id, [
            "enabled": service.enabled, "status": service.status.rawValue, "error": service.error,
            "since": service.since.map { $0.timeIntervalSince1970 * 1000 } ?? 0,
        ])
    }

    func setServiceEnabled(_ id: String, _ enabled: Bool) async throws {
        try await Platform.shared.setServiceEnabled(id, enabled)
    }

    @available(iOS 17.4, *)
    func open(_ picked: URL) async throws -> SwipletPreview {
        let file = try Self.temporaryFile()
        do {
            try await Task.detached(priority: .userInitiated) {
                try picked.withPickedFile { try FileManager.default.copyItem(at: $0, to: file) }
            }.value
            return try Self.preview(of: file)
        } catch {
            Self.discard(file)
            throw error
        }
    }

    @available(iOS 17.4, *)
    func importSwiplet(_ preview: SwipletPreview) async throws {
        defer { reload() }
        _ = try await Platform.shared.installSwiplet(preview.file)
        Self.discard(preview.file)
    }

    func discard(_ preview: SwipletPreview) {
        Self.discard(preview.file)
    }

    /// The one swiplet this app ships with (spec item 12). It is installed
    /// through the regular open/import pipeline on first launch, and again
    /// whenever the bundled copy is NEWER than the installed one, so its
    /// per-id data directory persists across app updates exactly like a
    /// repository install's would.
    nonisolated static let bundledID = "sky-piano"

    private var bundledInstallTask: Task<Void, Never>?

    /// Concurrent callers (app launch + the home tab) share one
    /// in-flight install instead of racing two imports (audit fix).
    @available(iOS 17.4, *)
    func installBundledSwipletIfNeeded() async {
        if let task = bundledInstallTask {
            await task.value
            return
        }
        let task = Task { await self.performBundledInstall() }
        bundledInstallTask = task
        await task.value
        bundledInstallTask = nil
    }

    @available(iOS 17.4, *)
    private func performBundledInstall() async {
        guard let file = Self.bundledSwipletFile() else {
            AppDirectory.logger.error("the bundled swiplet is missing from the app resources")
            // A-L13: install failures must also land in the
            // exported app log, not only in the system log.
            AppLogLine("Service", "install the bundled swiplet failed: the bundled swiplet is missing from the app resources")
            return
        }
        do {
            let preview = try await open(file)
            guard preview.id == Self.bundledID else {
                discard(preview)
                AppDirectory.logger.error("the bundled swiplet has the unexpected id \(preview.id, privacy: .public)")
                AppLogLine("Service", "install the bundled swiplet failed: unexpected id \(preview.id)")
                return
            }
            // Only a newer bundled copy replaces the installed one:
            // sideloading an older app build later must not silently
            // downgrade the piano along with it (audit fix).
            if directories[preview.id] != nil, let installed = versions[preview.id],
               !Self.version(installed, isLessThan: preview.version) {
                discard(preview)
                stampEditionMarkers()
                return
            }
            try await importSwiplet(preview)
            stampEditionMarkers()
        } catch {
            // An intact installed copy still deserves its edition
            // markers for this launch even when the install failed.
            stampEditionMarkers()
            AppDirectory.logger.error("install the bundled swiplet: \(error, privacy: .public)")
            AppLogLine("Service", "install the bundled swiplet failed: \(error.localizedDescription)")
        }
    }

    /// Dotted-numeric version compare ("0.4.1" is not less than "0.4.0").
    nonisolated static func version(_ a: String, isLessThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0 ..< max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    /// Edition markers for the bundled swiplet (spec items 16/21): the
    /// piano page probes its data directory for these files to switch
    /// into app-edition behaviour. `APP_EDITION` only needs to exist;
    /// `APP_FEED` carries the host app's own marketing version and
    /// `APP_BUILD` its build number, which the page compares against
    /// the app repo's app-update.json (same-version replacement builds
    /// are updates too). They are (re)written on every launch, after
    /// the bundled swiplet is installed, so they track the host
    /// version across updates.
    private func stampEditionMarkers() {
        guard let directory = dataDirectory(of: Self.bundledID) else {
            return
        }
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = directory.appendingPathComponent("APP_EDITION")
        if !fileManager.fileExists(atPath: marker.path) {
            fileManager.createFile(atPath: marker.path, contents: Data())
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        try? version.write(
            to: directory.appendingPathComponent("APP_FEED"),
            atomically: true,
            encoding: .utf8
        )
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        try? build.write(
            to: directory.appendingPathComponent("APP_BUILD"),
            atomically: true,
            encoding: .utf8
        )
    }

    nonisolated private static func bundledSwipletFile() -> URL? {
        if let file = Bundle.main.url(forResource: bundledID, withExtension: "swiplet") {
            return file
        }
        // The package sits at the root of the file-system synchronized
        // group, which maps to the bundle root; scan one level down as a
        // fallback in case a future layout moves it into a subfolder.
        guard let resources = Bundle.main.resourceURL,
              let entries = try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil)
        else { return nil }
        for entry in entries where entry.hasDirectoryPath {
            let candidate = entry.appendingPathComponent(bundledID).appendingPathExtension("swiplet")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    nonisolated private static func preview(of file: URL) throws -> SwipletPreview {
        var error: NSError?
        let manifest = LibSwiptReadSwipletManifest(file.path, &error)
        if let error { throw error }
        guard let manifest else { throw MessageError(String(localized: "The file is not a swiplet.")) }
        let title = preferredName(manifest)
        return SwipletPreview(
            file: file, id: manifest.id_, title: title.isEmpty ? manifest.id_ : title, version: manifest.version,
            icon: SwipletIcon(color: manifest.color, symbol: manifest.symbol))
    }

    nonisolated private static func discard(_ file: URL) {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    nonisolated private static func temporaryFile() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("swiplet")
    }

    @available(iOS 17.4, *)
    func export(_ id: String) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(id).appendingPathExtension(for: .swiplet)
        try await Platform.shared.exportSwiplet(id, to: file)
        return file
    }

    nonisolated static func preferredName(_ name: String, localized: [String: String]) -> String {
        let languages = ["en"] + localized.keys.filter { $0 != "en" }.sorted()
        let preferred = Bundle.preferredLocalizations(from: languages, forPreferences: Locale.preferredLanguages).first ?? "en"
        return localized[preferred] ?? name
    }

    nonisolated private static func preferredName(_ manifest: LibSwiptSwipletManifest) -> String {
        preferredName(manifest.name, localized: manifest.localizedNames()?.toDictionary() ?? [:])
    }

    func remove(_ id: String) async throws {
        defer { reload() }
        try await Platform.shared.removeSwiplet(id)
    }
}

nonisolated struct SwipletEntry: Hashable, Sendable {
    let url: URL
    let modified: Date
}

nonisolated struct SwipletAction: Hashable, Sendable {
    let name: String
    let title: String
    let description: String
    let shortcuts: Bool
}

nonisolated struct SwipletPreview: Identifiable, Sendable {
    let file: URL
    let id: String
    let title: String
    let version: String
    let icon: SwipletIcon
}

nonisolated struct SwiptOutdatedError: LocalizedError, RecoverableError {
    var errorDescription: String? {
        String(localized: "This swiplet requires a newer version of SkyAutoPiano.")
    }

    var recoveryOptions: [String] {
        [String(localized: "Learn More")]
    }

    func attemptRecovery(optionIndex: Int) -> Bool {
        Task { @MainActor in
            _ = await UIApplication.shared.open(URL(string: LibSwiptUpdateGuide)!)
        }
        return true
    }
}

nonisolated struct IOSOutdatedError: LocalizedError {
    let version: String
    let isPad: Bool

    var errorDescription: String? {
        isPad
            ? String(localized: "This swiplet requires iPadOS \(version) or later.")
            : String(localized: "This swiplet requires iOS \(version) or later.")
    }
}
