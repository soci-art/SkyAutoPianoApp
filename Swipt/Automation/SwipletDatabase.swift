import Foundation
import GRDB

enum SwipletDatabase {
    private nonisolated struct SwipletRow: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "swiplets"

        var id: String
        var position: Int
        // Legacy column from the removed repository mechanism (spec item
        // 13). The schema keeps it — existing installs already have the
        // column — but nothing reads or writes a meaningful value anymore.
        var repository: String
    }

    private static let database = AppDatabase.shared

    static func swiplets() throws -> [String] {
        try database.read { db in
            try SwipletRow.order(Column("position")).fetchAll(db).map(\.id)
        }
    }

    static func setSwipletIDs(_ ids: [String]) throws {
        try database.write { db in
            try SwipletRow.filter(!ids.contains(Column("id"))).deleteAll(db)
            for (position, id) in ids.enumerated() {
                let repository = try SwipletRow.fetchOne(db, key: id)?.repository ?? ""
                try SwipletRow(id: id, position: position, repository: repository).save(db)
            }
        }
    }
}
