import GRDB
import Testing

@testable import BelayCore

@Suite struct SchemaResetTests {
  @Test func aStepThatStartsThePullOverForgetsTheLastCompleteSync() throws {
    let db = try DatabaseQueue()
    try Schema.migrator.migrate(db)
    try db.write { db in
      try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', '42')")
      try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('lastSync', '2026-11-20T08:00:00.000Z')")
    }
    var later = Schema.migrator
    later.registerMigration("a later step that reads a new field") { try Schema.restartPull($0) }
    try later.migrate(db)
    let (cursor, lastSync) = try db.read { db in
      (try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'cursor'"), try AccountStore.lastSync(db))
    }
    #expect(cursor == "0")
    #expect(lastSync == nil)
  }
}
