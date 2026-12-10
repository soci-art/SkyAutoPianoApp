import Combine
import Foundation
import SwiftUI

/// Native update check for the app itself (1.0.1 build 2), mirroring
/// the piano page's logic: resolve the newest version release that
/// carries app-update.json through the GitHub API, read the file's
/// {version, build}, and compare against this build. A higher version
/// is an update; the same version with a higher build is one too
/// (same-version replacement builds). Releases whose app-update.json
/// predates the build field fall back to a version-only comparison.
@MainActor
final class AppUpdateChecker: ObservableObject {
    static let shared = AppUpdateChecker()

    struct UpdateInfo: Equatable {
        var version: String
        var build: String?
        var pageURL: URL
        /// The release's IPA asset, resolved from the same release
        /// payload as the version info; feeds the in-app download.
        var ipaName: String?
        var ipaDownloadURL: URL?
        var ipaSize: Int64?

        var display: String {
            build.map { "\(version)(\($0))" } ?? version
        }
    }

    enum Outcome {
        case update(UpdateInfo)
        case latest
        case failed
    }

    /// Set when an automatic check finds an update the user has not
    /// been told about yet; the root view presents it as an alert.
    @Published var pendingUpdate: UpdateInfo?

    private static let lastAutoCheckKey = "AppUpdateChecker.lastAutoCheck"
    private static let remindedKey = "AppUpdateChecker.reminded"
    /// A-M9 (D3: "稍后提醒" = next cold launch): set when the
    /// user taps Remind Me Later. The remindedKey stays put so
    /// foreground returns do not re-prompt; the next launch
    /// check clears both keys and prompts again.
    private static let remindNextLaunchKey = "AppUpdateChecker.remindNextLaunch"

    /// Called from the update alert's "Remind Me Later" button.
    func snoozeUntilNextLaunch() {
        UserDefaults.standard.set(true, forKey: Self.remindNextLaunchKey)
    }

    /// Grace's fixed acceleration order for every GitHub fetch in
    /// the update path — her own proxy domain first, gh-proxy.com
    /// (the domestic accelerator) second, direct GitHub only as the
    /// fallback. Set by her on 2026-11-12 and locked on 2026-11-22;
    /// the same order her other apps use. One source failing moves
    /// to the next; the order itself never changes.
    static func acceleratedVariants(of urlString: String) -> [String] {
        [
            "https://gh.86419753.xyz/" + urlString,
            "https://gh-proxy.com/" + urlString,
            urlString,
        ]
    }

    private static let apiURLs = acceleratedVariants(
        of: "https://api.github.com/repos/soci-art/SkyAutoPianoApp/releases?per_page=30"
    )

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var currentBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    var currentDisplay: String {
        currentBuild.isEmpty ? currentVersion : "\(currentVersion)(\(currentBuild))"
    }

    /// Manual check (Settings): always produces a reportable outcome.
    func checkManually() async -> Outcome {
        await fetchOutcome()
    }

    /// Automatic check on launch and whenever the app returns to the
    /// foreground: at most once an hour, silent on failure, and each
    /// remote version+build is announced at most once — except a
    /// snoozed update, which is announced again on the next cold
    /// launch (A-M9 / D3).
    /// - Parameter launch: true for the launch check, false for a
    ///   foreground return. Only a launch check honours a snooze.
    func checkAutomatically(launch: Bool = false) async {
        let now = Date()
        // A-M9: a snoozed update is re-announced on the next cold
        // launch, and that launch check bypasses the hourly
        // throttle (the snooze, not the clock, is what held the
        // reminder back).
        let snoozed = launch && UserDefaults.standard.bool(forKey: Self.remindNextLaunchKey)
        if snoozed {
            UserDefaults.standard.removeObject(forKey: Self.remindNextLaunchKey)
            UserDefaults.standard.removeObject(forKey: Self.remindedKey)
        }
        if !snoozed,
           let last = UserDefaults.standard.object(forKey: Self.lastAutoCheckKey) as? Date,
           now.timeIntervalSince(last) < 3600 {
            return
        }
        let outcome = await fetchOutcome()
        if case .failed = outcome {
            // A-M9: a FAILED automatic check must not consume the
            // hourly slot — the timestamp is only stamped on a
            // check that actually reached the update source, so
            // going back online within the hour still checks.
            AppLogLine("Update", "automatic check failed; hourly slot not consumed")
            return
        }
        UserDefaults.standard.set(now, forKey: Self.lastAutoCheckKey)
        guard case .update(let info) = outcome else {
            return
        }
        if UserDefaults.standard.string(forKey: Self.remindedKey) == info.display {
            return
        }
        UserDefaults.standard.set(info.display, forKey: Self.remindedKey)
        pendingUpdate = info
    }

    private func fetchOutcome() async -> Outcome {
        guard let target = await resolveTargetRelease() else {
            AppLogLine("Update", "check failed: no target release found")
            return .failed
        }
        let base = "https://github.com/soci-art/SkyAutoPianoApp/releases/download/\(target.tag)/app-update.json"
        for urlString in Self.acceleratedVariants(of: base) {
            guard let url = URL(string: urlString),
                  let parsed = await fetchUpdate(url) else {
                continue
            }
            let info = UpdateInfo(
                version: parsed.version,
                build: parsed.build,
                pageURL: URL(string: "https://github.com/soci-art/SkyAutoPianoApp/releases/tag/\(target.tag)")!,
                ipaName: target.ipaName,
                ipaDownloadURL: target.ipaDownloadURL,
                ipaSize: target.ipaSize
            )
            let newer = isNewer(info)
            AppLogLine("Update", "check: release \(parsed.version) (\(parsed.build ?? "-")) -> \(newer ? "update available" : "already latest")")
            return newer ? .update(info) : .latest
        }
        AppLogLine("Update", "check failed: update file unreachable on all sources")
        return .failed
    }

    private struct TargetRelease {
        var tag: String
        var ipaName: String?
        var ipaDownloadURL: URL?
        var ipaSize: Int64?
    }

    /// The newest FORMAL release whose tag looks like a version
    /// and which carries app-update.json — the daily charts
    /// releases carry only hot.json and are skipped, exactly like
    /// on the piano page, and prereleases / drafts never count
    /// (A-L9). The release's IPA asset is picked up along the way
    /// so the update can be downloaded in-app without a second
    /// lookup.
    private func resolveTargetRelease() async -> TargetRelease? {
        for urlString in Self.apiURLs {
            guard let url = URL(string: urlString),
                  let data = await fetchData(url),
                  let releases = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                continue
            }
            for release in releases {
                // A-L9 (default: automatic checks only recognise
                // formal releases): a prerelease or draft carrying
                // app-update.json must never be offered as the
                // latest formal version.
                if release["prerelease"] as? Bool == true { continue }
                if release["draft"] as? Bool == true { continue }
                guard let tag = release["tag_name"] as? String,
                      tag.hasPrefix("v"),
                      tag.dropFirst().first?.isNumber == true,
                      let assets = release["assets"] as? [[String: Any]],
                      assets.contains(where: { $0["name"] as? String == "app-update.json" }) else {
                    continue
                }
                var target = TargetRelease(tag: tag)
                if let asset = assets.first(where: {
                    guard let name = $0["name"] as? String else { return false }
                    return name.hasPrefix("SkyAutoPiano-") && name.hasSuffix(".ipa")
                }) {
                    target.ipaName = asset["name"] as? String
                    if let download = asset["browser_download_url"] as? String {
                        target.ipaDownloadURL = URL(string: download)
                    }
                    if let size = asset["size"] as? NSNumber {
                        target.ipaSize = size.int64Value
                    }
                }
                return target
            }
        }
        return nil
    }

    private func fetchUpdate(_ url: URL) async -> (version: String, build: String?)? {
        guard let data = await fetchData(url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String else {
            return nil
        }
        var build: String?
        if let number = object["build"] as? NSNumber {
            build = number.stringValue
        } else if let string = object["build"] as? String {
            build = string
        }
        return (version, build)
    }

    private func fetchData(_ url: URL) async -> Data? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            return nil
        }
        return data
    }

    private func isNewer(_ info: UpdateInfo) -> Bool {
        if Self.version(info.version, isNewerThan: currentVersion) {
            return true
        }
        guard info.version == currentVersion,
              let remoteBuild = info.build,
              let remote = Int(remoteBuild),
              let local = Int(currentBuild) else {
            return false
        }
        return remote > local
    }

    /// Dotted-numeric compare ("1.0.1" is not newer than "1.0.1").
    private static func version(_ a: String, isNewerThan b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0 ..< max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}
