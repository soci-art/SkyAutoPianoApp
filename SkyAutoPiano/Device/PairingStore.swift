import Foundation
import LibSwipt
import Perception
import os

struct PairedDevice {
    var name: String
    var canMatchService: Bool
}

@Perceptible
final class PairingStore {
    static let shared = PairingStore()

    private(set) var record: Data?
    private(set) var device: PairedDevice?
    private(set) var revision = 0

    var isPaired: Bool { record != nil }

    init() {
        let record: Data
        do {
            record = try Data(contentsOf: AppDirectory.pairingRecord)
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            ErrorAlert.shared.report(String(localized: "Couldn’t Read the Pairing Record"), error: error)
            return
        }
        do {
            device = try Self.check(record)
            self.record = record
        } catch {
            AppDirectory.logger.error("remove unreadable pairing record: \(error, privacy: .public)")
            try? FileManager.default.removeItem(at: AppDirectory.pairingRecord)
        }
    }

    private static func check(_ record: Data) throws -> PairedDevice {
        LibSwiptLog.installed
        var error: NSError?
        guard let info = LibSwiptParsePairingRecord(record, &error) else {
            throw error ?? MessageError("no pairing record information was returned")
        }
        return PairedDevice(name: info.deviceName, canMatchService: info.canMatchService)
    }

    func clear() {
        try? FileManager.default.removeItem(at: AppDirectory.pairingRecord)
        record = nil
        device = nil
        revision += 1
    }

    func save(_ record: Data) throws {
        let device = try Self.check(record)
        var url = AppDirectory.pairingRecord
        try record.write(to: url, options: .atomic)
        // A-L3: the in-memory record used to be written only
        // AFTER setResourceValues, so a failure there left the
        // disk holding the new record while memory still held the
        // old one until restart. Memory now moves first, while the
        // write is known good; the backup-exclusion flag is
        // best-effort after that — a failure there changes only
        // backup behaviour, never the record itself, so it is
        // logged, not thrown.
        self.record = record
        self.device = device
        revision += 1
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try url.setResourceValues(values)
        } catch {
            AppLogLine("Pairing", "save: record written but exclude-from-backup failed: \(error.localizedDescription)")
        }
    }
}
