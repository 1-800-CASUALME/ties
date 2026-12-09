import Foundation
import GRDB

enum Migrations {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "person") { t in
                t.primaryKey("id", .text)
                t.column("cnIdentifier", .text).unique()
                t.column("givenName", .text).notNull()
                t.column("familyName", .text).notNull()
                t.column("displayName", .text).notNull()
                t.column("organization", .text)
                t.column("jobTitle", .text)
                t.column("thumbnail", .blob)
                t.column("source", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "channel") { t in
                t.autoIncrementedPrimaryKey("rowid")
                t.belongsTo("person", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("label", .text)
                t.column("value", .text).notNull()
                t.column("normalized", .text).notNull()
            }
            try db.create(table: "candidate") { t in
                t.primaryKey("id", .text)
                t.belongsTo("person", onDelete: .cascade).notNull()
                t.column("score", .double).notNull()
                t.column("status", .text).notNull()
                t.column("displayName", .text)
                t.column("headline", .text)
                t.column("company", .text)
                t.column("location", .text)
                t.column("avatarURL", .text)
                t.column("primaryURL", .text).notNull()
            }
            try db.create(table: "evidence") { t in
                t.primaryKey("id", .text)
                t.belongsTo("candidate", onDelete: .cascade).notNull()
                t.column("kind", .text).notNull()
                t.column("weight", .double).notNull()
                t.column("detail", .text).notNull()
                t.column("sourceURL", .text)
            }
            try db.create(table: "sourcePage") { t in
                t.primaryKey("id", .text)
                t.belongsTo("candidate", onDelete: .cascade).notNull()
                t.column("url", .text).notNull()
                t.column("title", .text)
                t.column("snippet", .text)
                t.column("bodyText", .text)
                t.column("fetchedAt", .datetime).notNull()
                t.column("kind", .text).notNull()
            }
            try db.create(table: "profile") { t in
                t.primaryKey("personId", .text).references("person", onDelete: .cascade)
                t.column("facts", .text).notNull()
                t.column("confidence", .double).notNull()
                t.column("providerId", .text).notNull()
                t.column("model", .text)
                t.column("extractedAt", .datetime).notNull()
                t.column("embedding", .blob)
            }
            try db.create(table: "note") { t in
                t.primaryKey("personId", .text).references("person", onDelete: .cascade)
                t.column("body", .text).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(virtualTable: "profile_fts", using: FTS5()) { t in
                t.tokenizer = .unicode61(diacritics: .remove)
                t.column("personId").notIndexed()
                t.column("content")
            }
            try db.create(table: "job") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("personId", .text).notNull()
                t.column("state", .text).notNull()
                t.column("error", .text)
                t.column("updatedAt", .datetime).notNull()
                t.uniqueKey(["kind", "personId"])
            }
        }

        migrator.registerMigration("v2") { db in
            try db.create(table: "signal") { t in
                t.primaryKey("personId", .text).references("person", onDelete: .cascade)
                let jsonColumns = [
                    "aliases", "strongAliases", "honorifics", "honorificsAsWritten",
                    "titles", "companies", "links", "phones", "emails", "sources",
                ]
                for c in jsonColumns {
                    t.column(c, .text).notNull().defaults(to: "[]")
                }
                t.column("location", .text)
                t.column("lastContact", .datetime)
                t.column("interactions", .integer).notNull().defaults(to: 0)
                t.column("collectedAt", .datetime).notNull()
                // The address book's own contribution, as a JSON `LocalSignals`, kept apart from
                // the merged columns. `ContactSync` writes it when contacts are imported and
                // `ContactsCollector` reads it back, so a collection pass can rebuild the merged
                // columns from nothing without either losing what Contacts knows or re-injecting
                // the previous pass's chat and mail values forever.
                t.column("contactsSignals", .text)
            }
            try db.create(table: "smartList") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("systemImage", .text).notNull()
                t.column("personIds", .text).notNull()
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "judgement") { t in
                t.primaryKey("personId", .text).references("person", onDelete: .cascade)
                t.column("candidateId", .text).notNull()
                t.column("confidence", .double).notNull()
                t.column("reason", .text).notNull()
                t.column("providerId", .text).notNull()
                t.column("judgedAt", .datetime).notNull()
            }
        }

        // v2 was edited during 0.2's development, so a database from an earlier dev build has the
        // table without the columns added later. Migrations never re-run, so the missing ones are
        // added here; on a database created by the final v2 there is nothing to do.
        migrator.registerMigration("v3") { db in
            let existing = Set(try db.columns(in: "signal").map(\.name))
            for column in ["strongAliases", "honorificsAsWritten"] where !existing.contains(column) {
                try db.alter(table: "signal") { t in
                    t.add(column: column, .text).notNull().defaults(to: "[]")
                }
            }
            if !existing.contains("contactsSignals") {
                try db.alter(table: "signal") { t in
                    t.add(column: "contactsSignals", .text)
                }
            }
        }

        // The vector a profile carries is only comparable to one from the same embedder, so v4
        // writes the embedder's name beside it; rows from before this migration keep a null
        // `embedderId` and are read as unusable rather than silently compared. `personGroup`
        // joins the duplicate rows one human being ended up with across imports.
        migrator.registerMigration("v4") { db in
            try db.alter(table: "profile") { t in t.add(column: "embedderId", .text) }
            try db.create(table: "personGroup") { t in
                t.column("groupId", .text).notNull()
                t.belongsTo("person", onDelete: .cascade).notNull()
                t.column("position", .integer).notNull()          // 0 is the primary
                t.column("joinedBy", .text).notNull()
                t.column("confirmed", .boolean).notNull().defaults(to: false)
                t.primaryKey(["groupId", "personId"])
            }
            try db.create(index: "personGroup_person", on: "personGroup", columns: ["personId"])
        }

        // Splitting a group deleted its rows and recorded nothing, so the grouper — which
        // regroups from nothing every pass and keeps re-finding the number the two cards share —
        // proposed the join again on the very next pass. `personGroupSplit` is the user's "no",
        // kept per pair so pulling one card out of a group of three leaves the other two joined.
        // The pair is stored sorted, which is what makes the primary key the pair itself.
        migrator.registerMigration("v5") { db in
            try db.create(table: "personGroupSplit") { t in
                t.column("personA", .text).notNull().references("person", onDelete: .cascade)
                t.column("personB", .text).notNull().references("person", onDelete: .cascade)
                t.primaryKey(["personA", "personB"])
                // The sort is the whole key: a row written the other way round would be looked up
                // and missed, and the split would stop holding with nothing to see. A convention
                // the schema does not enforce is one nobody notices breaking.
                t.check(sql: "personA < personB")
            }
            // The primary key indexes `personA` only, so without this the `personB` cascade scans
            // the table on every delete — `personGroup` carries the same index for the same reason.
            try db.create(index: "personGroupSplit_personB", on: "personGroupSplit", columns: ["personB"])
        }

        return migrator
    }
}
