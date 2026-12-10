import Foundation
import GRDB
import os

enum AppDatabase {
    /// Set when the on-disk database could not be opened and the
    /// app is running on a throwaway in-memory database instead
    /// (A-G1 / A-G2, 1.0.4): the on-disk file is left untouched so
    /// a newer build — or a repaired install — can read it again.
    /// PianoStore surfaces this once at startup.
    static private(set) var degradedReason: String?

    /// Consumed once by PianoStore at startup so the warning is
    /// shown a single time per launch, not on every start() call.
    static func clearDegradedReason() {
        degradedReason = nil
    }

    private static let url: URL = {
        #if os(iOS)
        let directory = AppDirectory.support
        #else
        let directory = AppDirectory.group
        #endif
        return directory.appendingPathComponent("Swipt.sqlite")
    }()

    static let shared = open()

    private static func open() -> DatabaseQueue {
        do {
            do {
                return try load()
            } catch let error as DatabaseError where error.resultCode == .SQLITE_CORRUPT || error.resultCode == .SQLITE_NOTADB {
                AppDirectory.logger.error("reset \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
                AppLogLine("Database", "corrupt database, rebuilding empty: \(error)")
                try remove()
                return try load()
            }
        } catch is SupersededError {
            // A-G2 (D1: keep the data): an older build meeting a
            // newer database must NOT delete it — the old code
            // deleted the database and reset the whole support
            // directory (queue, calibration, my songs included).
            // Run on a throwaway in-memory database for this
            // session and leave the file exactly as it is.
            return fallbackQueue(reason: "This app is older than the data on this device, so it is running without the saved database. The data is untouched — reinstall the newer version to use it again.")
        } catch {
            // A-G1: any other open failure used to be a fatalError
            // at every launch. Log it where the app log can show
            // it and keep running on a throwaway in-memory
            // database; the on-disk file stays for recovery.
            AppDirectory.logger.error("cannot open \(url.lastPathComponent, privacy: .public): \(error, privacy: .public)")
            AppLogLine("Database", "cannot open \(url.lastPathComponent): \(error)")
            return fallbackQueue(reason: "The saved database could not be opened (\(error.localizedDescription)). The app is running with an empty database for this session; the saved file was left untouched.")
        }
    }

    /// An empty in-memory database with the current migrations
    /// applied, for sessions where the on-disk database is
    /// unusable. Nothing written here ever touches the disk.
    private static func fallbackQueue(reason: String) -> DatabaseQueue {
        degradedReason = reason
        AppLogLine("Database", "running on an in-memory database: \(reason)")
        do {
            let queue = try DatabaseQueue()
            try migrator.migrate(queue)
            return queue
        } catch {
            AppDirectory.logger.error("cannot migrate the in-memory database: \(error, privacy: .public)")
            // An in-memory database has no file to fail on, so
            // creating it essentially never throws — but GRDB marks
            // the initializer throwing, and open() is a static-let
            // initializer that cannot throw. If even an in-memory
            // database cannot be created, there is no database to
            // run on at all, so trap here rather than return nil.
            return try! DatabaseQueue()
        }
    }

    /// Thrown when the on-disk database was written by a newer
    /// build (migrations this build does not know). Carries no
    /// payload: the file must be left alone, not repaired.
    private struct SupersededError: Error {}

    private static func load() throws -> DatabaseQueue {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try DatabaseQueue(path: url.path)
        if try database.read(migrator.hasBeenSuperseded) {
            AppDirectory.logger.error("the database is newer than this app build; leaving it untouched")
            AppLogLine("Database", "the database is newer than this app build; leaving it untouched")
            try database.close()
            throw SupersededError()
        }
        try migrator.migrate(database)
        return database
    }

    private static func remove() throws {
        for path in [url.path, url.path + "-journal", url.path + "-wal", url.path + "-shm"] where FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }

    private static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("0.1.0", migrate: createTables)
        migrator.registerMigration("0.1.0-1", migrate: migrate0_1_0_1)
        return migrator
    }()

    private nonisolated static func createTables(_ db: Database) throws {
        try db.create(table: "preferences", options: .ifNotExists) { t in
            t.primaryKey("name", .text)
            t.column("data", .blob).notNull()
        }
        try db.create(table: "swiplets", options: .ifNotExists) { t in
            t.primaryKey("id", .text)
            t.column("position", .integer).notNull()
            t.column("etag", .text).notNull()
        }
        try db.create(table: "repositories", options: .ifNotExists) { t in
            t.primaryKey("url", .text)
            t.column("position", .integer).notNull()
            t.column("name", .text).notNull()
            t.column("localizedNames", .text)
            t.column("iconColor", .text)
            t.column("iconSymbol", .text)
            t.column("image", .blob)
            t.column("etag", .text).notNull()
        }
        try db.create(table: "repositorySwiplets", options: .ifNotExists) { t in
            t.column("repository", .text).notNull().references("repositories", onDelete: .cascade)
            t.column("position", .integer).notNull()
            t.column("id", .text).notNull()
            t.column("name", .text).notNull()
            t.column("localizedNames", .text).notNull()
            t.column("description", .text).notNull()
            t.column("version", .text).notNull()
            t.column("versionCode", .integer).notNull()
            t.column("iconColor", .text)
            t.column("iconSymbol", .text)
            t.column("url", .text).notNull()
            t.column("sha256", .text).notNull()
            t.primaryKey(["repository", "id"])
        }
    }

    private nonisolated static func migrate0_1_0_1(_ db: Database) throws {
        try db.alter(table: "swiplets") { t in
            t.drop(column: "etag")
            t.add(column: "repository", .text).notNull().defaults(to: "")
        }
        try db.execute(sql: "DELETE FROM repositorySwiplets")
        try db.execute(sql: "UPDATE repositories SET etag = ''")
        try db.alter(table: "repositorySwiplets") { t in
            t.add(column: "minimumAPILevel", .integer).notNull().defaults(to: 1)
            t.add(column: "minimumIOSVersion", .text).notNull().defaults(to: "")
        }
        for (oldName, name) in [
            ("serverRunsInBackground", "runsInBackground"),
            ("serverBackgroundMode", "backgroundMode"),
            ("serverAutoUnlocks", "autoUnlocks"),
            ("serverAutoUnlockPasscodeType", "autoUnlockPasscodeType"),
            ("serverAutoUnlockPasscode", "autoUnlockPasscode"),
        ] {
            try db.execute(sql: "UPDATE OR IGNORE preferences SET name = ? WHERE name = ?", arguments: [name, oldName])
            try db.execute(sql: "DELETE FROM preferences WHERE name = ?", arguments: [oldName])
        }
    }
}
