import Foundation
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

  /// A store as the build before this one left it: `ended` sessions ended at minute 30, the
  /// efforts it kept on this phone, and a pull well under way.
  private func upgraded(
    _ db: some DatabaseWriter, efforts: [SessionEffort], held: [String: Int] = [:], open: [String] = [],
    endedAt: String = Fixture.time(30)
  ) throws {
    try Schema.migrator.migrate(db, upTo: "v5")
    try db.write { db in
      for effort in efforts {
        var row = Fixture.workoutRow(
          effort.workoutId, ended: open.contains(effort.workoutId) ? nil : endedAt)
        if let floor = held[effort.workoutId] { (row.effort, row.effortAt) = (floor, Fixture.time(35)) }
        try Rows.put(db, "workouts", id: effort.workoutId, row)
        try db.execute(
          sql: "INSERT INTO efforts (workoutId, row) VALUES (?, ?)",
          arguments: [effort.workoutId, Rows.encode(effort)])
      }
      try db.execute(sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', '42')")
    }
  }

  private func queued(_ db: DatabaseQueue) throws -> [WorkoutChange] {
    try db.read { try AccountStore.outbox($0, limit: nil) }.compactMap {
      if case .workout(let c) = $0.change { c } else { nil }
    }
  }

  @Test func anUpgradedStoreQueuesEachSettledEffortOnceDatedAtItsSessionsEnd() throws {
    let db = try DatabaseQueue()
    let a = Fixture.id(1), b = Fixture.id(2), none = Fixture.id(3), draft = Fixture.id(4)
    let unsettled = Fixture.id(5)
    try upgraded(
      db,
      efforts: [
        SessionEffort(workoutId: a, floor: 4, settled: true, relatedAt: Fixture.time(32)),
        SessionEffort(workoutId: b, floor: 2, settled: true, relatedAt: nil),
        SessionEffort(workoutId: none, floor: nil, settled: true, relatedAt: nil),
        SessionEffort(workoutId: draft, floor: 5, settled: false, relatedAt: nil),
        // Left to the launch's own settle, which dates it then.
        SessionEffort(workoutId: unsettled, floor: 1, settled: false, relatedAt: nil),
      ], open: [draft])
    try Schema.migrator.migrate(db)
    #expect(
      try queued(db) == [
        WorkoutChange(id: a, at: Fixture.time(30), edit: .effort(4)),
        WorkoutChange(id: b, at: Fixture.time(30), edit: .effort(2)),
      ])
    let row = try db.read { try Rows.get(WorkoutRow.self, $0, "workouts", id: a) }
    #expect(row?.effort == 4)
    #expect(row?.effortAt == Fixture.time(30))
  }

  @Test func aSecondLaunchQueuesNothing() throws {
    let db = try DatabaseQueue()
    try upgraded(db, efforts: [SessionEffort(workoutId: Fixture.id(1), floor: 3, settled: true, relatedAt: nil)])
    try Schema.migrator.migrate(db)
    try Schema.migrator.migrate(db)
    #expect(try queued(db).count == 1)
  }

  @Test func aStoreWithNoEffortsQueuesNothing() throws {
    let db = try DatabaseQueue()
    try upgraded(db, efforts: [])
    try Schema.migrator.migrate(db)
    #expect(try queued(db).isEmpty)
  }

  @Test func aRowThatAlreadyHoldsAnEffortKeepsIt() throws {
    let db = try DatabaseQueue()
    let id = Fixture.id(1)
    try upgraded(
      db, efforts: [SessionEffort(workoutId: id, floor: 3, settled: true, relatedAt: nil)], held: [id: 5])
    try Schema.migrator.migrate(db)
    #expect(try queued(db).isEmpty)
    let row = try db.read { try Rows.get(WorkoutRow.self, $0, "workouts", id: id) }
    #expect(row?.effort == 5)
    #expect(row?.effortAt == Fixture.time(35))
  }

  @Test func theCursorReadsZeroAfterTheStep() throws {
    let db = try DatabaseQueue()
    try upgraded(db, efforts: [SessionEffort(workoutId: Fixture.id(1), floor: 3, settled: true, relatedAt: nil)])
    try db.write { try $0.execute(sql: "INSERT INTO meta (key, value) VALUES ('lastSync', '2026-11-20T08:00:00.000Z')") }
    try Schema.migrator.migrate(db)
    #expect(try db.read(AccountStore.cursor) == "0")
    #expect(try db.read(AccountStore.lastSync) == nil)
  }

  /// A session's end kept in another ISO form is queued as the contract writes a time.
  @Test func anEndInAnotherFormIsQueuedAsTheContractWritesIt() throws {
    let db = try DatabaseQueue()
    let id = Fixture.id(1)
    let end = Fixture.time(30)
    let other = end.replacingOccurrences(of: ".000Z", with: "+00:00")
    try #require(other != end)
    try upgraded(
      db, efforts: [SessionEffort(workoutId: id, floor: 3, settled: true, relatedAt: nil)], endedAt: other)
    try Schema.migrator.migrate(db)
    #expect(try queued(db) == [WorkoutChange(id: id, at: end, edit: .effort(3))])
  }

  /// A step killed partway leaves no marker and no change; run again, it queues each effort once.
  @Test func aStepKilledPartwayQueuesOnceWhenRunAgain() throws {
    let db = try DatabaseQueue()
    try upgraded(db, efforts: [SessionEffort(workoutId: Fixture.id(1), floor: 3, settled: true, relatedAt: nil)])
    try db.write {
      try $0.execute(
        sql: "CREATE TRIGGER refuse BEFORE INSERT ON outbox BEGIN SELECT RAISE(ABORT, 'refused'); END")
    }
    #expect(throws: (any Error).self) { try Schema.migrator.migrate(db) }
    #expect(try db.read { try Schema.migrator.appliedIdentifiers($0) }.contains("v6") == false)
    #expect(try queued(db).isEmpty)

    try db.write { try $0.execute(sql: "DROP TRIGGER refuse") }
    try Schema.migrator.migrate(db)
    #expect(try queued(db).count == 1)
  }

  /// The pull that starts over after the step brings the row without the effort: the queued
  /// effort stays on top, and a relaunch queues no second one.
  @Test func aPullFromTheStartKeepsTheQueuedEffort() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let origin = URL(string: "https://belay.example")!
    let url = AccountStore.fileURL(userId: "u1", origin: origin, in: folder)
    let id = Fixture.id(1)
    do {
      let old = try DatabasePool(path: url.path)
      try upgraded(old, efforts: [SessionEffort(workoutId: id, floor: 3, settled: true, relatedAt: nil)])
      try old.close()
    }
    let queuedEffort = WorkoutChange(id: id, at: Fixture.time(30), edit: .effort(3))
    do {
      let store = try AccountStore.open(userId: "u1", origin: origin, in: folder)
      #expect(try store.cursor() == "0")
      let server = Fixture.workoutRow(id, ended: Fixture.time(30))
      try store.applyServer(sent: [], response: Fixture.response(workouts: [server]))
      let row = try store.history().workouts.first { $0.id == id }
      #expect(row?.effort == 3)
      #expect(try Fixture.changes(store) == [.workout(queuedEffort)])
    }
    let again = try AccountStore.open(userId: "u1", origin: origin, in: folder)
    #expect(try Fixture.changes(again) == [.workout(queuedEffort)])
  }
}
