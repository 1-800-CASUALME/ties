import Foundation
import GRDB

/// The GRDB-backed persistence layer for Ties: people, channels, research
/// candidates, profiles, notes, and background jobs.
public final class Store: Sendable {
    public let writer: any DatabaseWriter

    init(writer: any DatabaseWriter) {
        self.writer = writer
    }

    /// Opens (creating if needed) a SQLite database file at `url`, running migrations.
    public static func open(at url: URL) throws -> Store {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try Migrations.migrator.migrate(pool)
        return Store(writer: pool)
    }

    /// Opens an existing database file for reading only — for a second process (the MCP server)
    /// that answers questions from the same file the app is writing to, without ever being the
    /// one that changes it. `busyMode` waits briefly rather than failing the moment the app holds
    /// a write lock.
    public static func openReadOnly(at url: URL) throws -> Store {
        // A read-only open of a path with nothing at it fails as a bare SQLite "unable to open
        // database file", which is the same message a permissions problem gives. Saying which it
        // is here is the difference between "point me at the app's database" and a bug report.
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw StoreError.missingFile
        }
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(2)
        let pool = try DatabasePool(path: url.path, configuration: config)
        // A reader cannot migrate. An older file is the app's to bring forward on its next launch.
        guard try pool.read({ db in try Migrations.migrator.hasCompletedMigrations(db) }) else {
            throw StoreError.schemaBehind
        }
        return Store(writer: pool)
    }

    /// An in-memory database, primarily for tests.
    public static func inMemory() throws -> Store {
        let queue = try DatabaseQueue()
        try Migrations.migrator.migrate(queue)
        return Store(writer: queue)
    }

    public static var defaultURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("Ties", isDirectory: true).appendingPathComponent("ties.sqlite")
    }

    /// Drops all rows from every table, then vacuums so the freed pages — and the data they
    /// held — leave the file too. The schema stays in place.
    public func deleteEverything() throws {
        try writer.write { db in
            _ = try Job.deleteAll(db)
            try db.execute(sql: "DELETE FROM profile_fts")
            // Smart lists hold personIds but have no foreign key to cascade from, so deleting
            // every person would otherwise leave lists of dangling ids behind.
            _ = try SmartListRow.deleteAll(db)
            _ = try Person.deleteAll(db)
        }
        try writer.vacuum()
    }

    public func databaseSizeBytes() -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: writer.path),
              let size = attrs[.size] as? Int64
        else { return 0 }
        return size
    }

    struct ExportEntry: Codable {
        var person: Person
        var channels: [Channel]
        var profile: ProfileFacts?
        var note: String?
    }

    /// Exports every person (with channels, profile facts, and note) as pretty-printed, sorted-key JSON.
    public func exportJSON() throws -> Data {
        let entries: [ExportEntry] = try writer.read { db in
            let people = try Person.order(Column("displayName")).fetchAll(db)
            return try people.map { person in
                let channels = try Channel
                    .filter(Column("personId") == person.id)
                    .fetchAll(db)
                let profileRow = try ProfileRow.fetchOne(db, key: person.id)
                let note = try Note.fetchOne(db, key: person.id)
                return ExportEntry(
                    person: person,
                    channels: channels,
                    profile: try profileRow?.asProfile().facts,
                    note: note?.body
                )
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(entries)
    }
}

/// Why a `Store` could not be opened.
public enum StoreError: Error, Equatable, Sendable {
    /// The file on disk is older than the migrations this build knows about, and the opener is a
    /// reader with no business migrating it.
    case schemaBehind
    /// There is no database at that path. A reader never creates one — the app owns the file, and
    /// an empty database invented here would answer every question with nothing.
    case missingFile
}
