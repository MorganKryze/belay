import Foundation
import GRDB

// The store's tables. A row is kept as JSON beside the keys it is found by, so a field needs no
// column. The JSON is the row as this build reads it, not as the server sent it: a field this
// build does not read is dropped, and a null may come back left out (reads take both as no
// value). Only a session's plan keeps the server's own JSON (WorkoutRow.planJSON).

enum Schema {
  /// Append only: a store already on a phone has run every earlier step and runs only the new
  /// ones. A step that starts keeping a new kind of row, or reading a new field of a kind already
  /// kept, sets the cursor back to "0": the rows stored before it never had that kind or that
  /// field, and would never come again. Such a step also forgets the last complete sync: until
  /// the pull ends again, this phone does not hold all the server does, and an export says so.
  /// `restartPull` does both. A start copies the stored slots into the session's plan,
  /// so a field missing there would be missing from that session's history for good.
  static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1") { db in
      for table in ["workouts", "programs", "programSessions", "programSlots", "activities"] {
        try db.create(table: table) { t in
          t.primaryKey("id", .text)
          t.column("row", .blob).notNull()
        }
      }
      try db.create(table: "sets") { t in
        t.primaryKey("id", .text)
        t.column("workoutId", .text).notNull().indexed()
        t.column("row", .blob).notNull()
      }
      // One row each, at key 1.
      for table in ["activeProgram", "activeSession"] {
        try db.create(table: table) { t in
          t.primaryKey("key", .integer).check { $0 == 1 }
          t.column("row", .blob).notNull()
        }
      }
      // AUTOINCREMENT: an id is never given twice, so an entry written while a request is out
      // never takes the id of one sent and dropped when the answer lands.
      try db.create(table: "outbox") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("bytes", .blob).notNull()
      }
      try db.create(table: "rejected") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("bytes", .blob).notNull()
        t.column("reason", .text).notNull()
      }
      try db.create(table: "meta") { t in
        t.primaryKey("key", .text)
        t.column("value", .text).notNull()
      }
    }
    // The effort given on a session's summary. The server has no field for it, so it lives on
    // this phone only and never enters the queue; the cursor stays where it is.
    migrator.registerMigration("v2") { db in
      try db.create(table: "efforts") { t in
        t.primaryKey("workoutId", .text)
        t.column("row", .blob).notNull()
      }
    }
    // Apple Health: the switch, at key 1, and what this phone wrote there, by session key. Both
    // belong to this phone and this account only, so neither is queued; the cursor stays.
    migrator.registerMigration("v3") { db in
      try db.create(table: "healthSettings") { t in
        t.primaryKey("key", .integer).check { $0 == 1 }
        t.column("row", .blob).notNull()
      }
      try db.create(table: "healthWritten") { t in
        t.primaryKey("key", .text)
        t.column("row", .blob).notNull()
      }
    }
    // The body entries, each table keyed as the server keys the kind: a day, a supplement's day,
    // an id; the loss range and the profile at key 1. The rows pulled so far never held them, so
    // the pull starts over.
    migrator.registerMigration("v4") { db in
      for table in ["weights", "measures", "intake"] {
        try db.create(table: table) { t in
          t.primaryKey("date", .text)
          t.column("row", .blob).notNull()
        }
      }
      for table in ["supplements", "annotations"] {
        try db.create(table: table) { t in
          t.primaryKey("id", .text)
          t.column("row", .blob).notNull()
        }
      }
      try db.create(table: "supplementLogs") { t in
        t.column("supplementId", .text).notNull()
        t.column("date", .text).notNull()
        t.column("row", .blob).notNull()
        t.primaryKey(["supplementId", "date"])
      }
      for table in ["target", "profile"] {
        try db.create(table: table) { t in
          t.primaryKey("key", .integer).check { $0 == 1 }
          t.column("row", .blob).notNull()
        }
      }
      try restartPull(db)
    }
    // Every field of an activity is read from here on, a day's steps are kept by day, and the
    // steps import notes the value it last wrote for a day (this phone's own, never queued). The
    // activities kept so far held only what the plan read. Each stays, so a session started
    // before the pull lands still sees the week's climb, with no duration and its fields at the
    // epoch: the pull, started over, brings it back whole and the server's row replaces it. The
    // previous version wrote none, so no queued change is lost.
    migrator.registerMigration("v5") { db in
      struct Kept: Decodable {
        var id: String
        var date: String
        var type: String
        var removed: Bool
      }
      for data in try Data.fetchAll(db, sql: "SELECT row FROM activities") {
        let kept = try Rows.decode(Kept.self, data)
        try Rows.put(
          db, "activities", id: kept.id,
          ActivityRow(
            id: kept.id, date: kept.date, kind: kept.type, durationMin: 0, cardioType: nil,
            climbStyle: nil, climbRuns: nil, climbGrade: nil, climbColor: nil,
            fieldsAt: "1970-01-01T00:00:00.000Z", removed: kept.removed, removedAt: nil))
      }
      try db.create(table: "steps") { t in
        t.primaryKey("date", .text)
        t.column("row", .blob).notNull()
      }
      try db.create(table: "stepsWritten") { t in
        t.primaryKey("date", .text)
        t.column("value", .integer).notNull()
      }
      try restartPull(db)
    }
    // A session's effort is the contract's field from here on. Each floor the summary settled
    // before, kept on this phone only, becomes that session's effort, dated at the session's end
    // (when it was felt, and never later than an edit made elsewhere), and only where the row
    // holds none. The step runs once, in one transaction with its changes, so a relaunch or a
    // kill never queues one twice. A floor whose session holds no end (its end refused and
    // reverted) is left on the phone: the draft keeps no time to date it with. The pull starts over to bring down the efforts given elsewhere.
    migrator.registerMigration("v6") { db in
      for effort in try AccountStore.efforts(db) where effort.settled {
        guard let floor = effort.floor,
          let row = try Rows.get(WorkoutRow.self, db, "workouts", id: effort.workoutId),
          let endedAt = row.endedAt.flatMap(Instant.date).map(Instant.string),
          row.effort == nil, row.effortAt == nil
        else { continue }
        try AccountStore.record(
          db, .workout(WorkoutChange(id: row.id, at: endedAt, edit: .effort(floor))))
      }
      try restartPull(db)
    }
    return migrator
  }

  /// The pull starts over from the first row, and no sync counts as complete until it ends.
  static func restartPull(_ db: Database) throws {
    try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', '0')")
    try db.execute(sql: "DELETE FROM meta WHERE key = 'lastSync'")
  }
}

/// Row storage: each kind's JSON by id.
enum Rows {
  static func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return try encoder.encode(value)
  }

  static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
    try JSONDecoder().decode(type, from: data)
  }

  static func get<T: Decodable>(_ type: T.Type, _ db: Database, _ table: String, id: String)
    throws -> T?
  {
    try Data.fetchOne(db, sql: "SELECT row FROM \(table) WHERE id = ?", arguments: [id])
      .map { try decode(type, $0) }
  }

  static func all<T: Decodable>(_ type: T.Type, _ db: Database, _ table: String) throws -> [T] {
    try Data.fetchAll(db, sql: "SELECT row FROM \(table) ORDER BY id").map { try decode(type, $0) }
  }

  static func put<T: Encodable>(_ db: Database, _ table: String, id: String, _ row: T) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO \(table) (id, row) VALUES (?, ?)", arguments: [id, encode(row)])
  }

  static func delete(_ db: Database, _ table: String, id: String) throws {
    try db.execute(sql: "DELETE FROM \(table) WHERE id = ?", arguments: [id])
  }

  static func putSet(_ db: Database, _ row: SetRow) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO sets (id, workoutId, row) VALUES (?, ?, ?)",
      arguments: [row.id, row.workoutId, encode(row)])
  }

  static func single<T: Decodable>(_ type: T.Type, _ db: Database, _ table: String) throws -> T? {
    try Data.fetchOne(db, sql: "SELECT row FROM \(table) WHERE key = 1").map {
      try decode(type, $0)
    }
  }

  static func putSingle<T: Encodable>(_ db: Database, _ table: String, _ row: T) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO \(table) (key, row) VALUES (1, ?)", arguments: [encode(row)])
  }

  static func clearSingle(_ db: Database, _ table: String) throws {
    try db.execute(sql: "DELETE FROM \(table)")
  }

  static func enqueue(_ db: Database, _ change: Change) throws {
    try db.execute(
      sql: "INSERT INTO outbox (bytes) VALUES (?)", arguments: [ChangeJSON.encode(change)])
  }
}
