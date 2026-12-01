import Foundation
public import GRDB

/// This phone's bookkeeping of how hard a session felt: `floor` is the draft the summary's steps
/// change, from 1 to 5 or none, and never leaves the phone. `settled` once the summary is left:
/// the draft then becomes the session's effort, written and queued once, so a tap never reaches
/// the account or Health on its own. `relatedAt` when Health took a score, `relatedFloor` the
/// session's effort that score mirrors: Health is written again when the session's effort no
/// longer matches it. A store from before `relatedFloor` reads it as nil.
public struct SessionEffort: Codable, Sendable, Equatable {
  public let workoutId: String
  public var floor: Int?
  public var settled: Bool
  public var relatedAt: String?
  public var relatedFloor: Int?
  /// Its floor was queued again once for a session's row that had lost it: never again, so a
  /// refusal stays reverted.
  public var requeued: Bool?

  public init(
    workoutId: String, floor: Int?, settled: Bool, relatedAt: String?, relatedFloor: Int? = nil
  ) {
    self.workoutId = workoutId
    self.floor = floor
    self.settled = settled
    self.relatedAt = relatedAt
    self.relatedFloor = relatedFloor
  }

  public static let floors = 1...5
}

extension AccountStore {
  /// Gives, changes or clears (nil) the effort of `workoutId`. A floor off 1...5 writes nothing.
  public func giveEffort(workoutId: String, floor: Int?) throws {
    if let floor, !SessionEffort.floors.contains(floor) { throw StoreError.invalidEffort }
    try update(workoutId) { $0.floor = floor }
  }

  /// The summary was left at `at`: the draft, given or not, becomes the session's effort. A time
  /// no reader takes settles nothing.
  public func settleEffort(workoutId: String, at: String) throws {
    try writer.write { db in
      let effort =
        try Self.effort(db, workoutId: workoutId)
        ?? SessionEffort(workoutId: workoutId, floor: nil, settled: false, relatedAt: nil)
      _ = try Self.settle(db, effort, at: at)
    }
  }

  /// Settles every effort left unsettled on a session that has ended, but `except`'s, still on
  /// screen: a summary closed by the app's end, or by a write that failed, would otherwise hold
  /// its effort back for good. A settled floor whose session's row holds no effort at all is queued
  /// again, dated at that end. Returns whether a change was queued.
  @discardableResult
  public func settleEndedEfforts(except: String?, at: String) throws -> Bool {
    try writer.write { db in
      var queued = false
      for effort in try Self.efforts(db) where effort.workoutId != except {
        guard let row = try Rows.get(WorkoutRow.self, db, "workouts", id: effort.workoutId),
          let endedAt = row.endedAt
        else { continue }
        if !effort.settled {
          if try Self.settle(db, effort, at: at) { queued = true }
        } else if effort.floor != nil, effort.requeued != true, row.effort == nil,
          row.effortAt == nil
        {
          // A settled floor the session's row lost (sent back from before its effort): queued
          // again once, at the session's end. A clear made anywhere carries its time, so is never
          // this; a refusal of the change sent again reverts it to this, and stays so.
          var marked = effort
          marked.requeued = true
          if try Self.settle(db, marked, at: endedAt) { queued = true }
        }
      }
      return queued
    }
  }

  /// Marks `effort` settled and, in the same write, records its floor as the session's effort
  /// at `at`, unless the session already holds that floor (none over none included): settling
  /// twice, or leaving a summary untouched, queues nothing. The time is queued as the contract
  /// writes it; one no reader takes leaves the draft as it is. Returns whether it queued.
  private static func settle(_ db: Database, _ effort: SessionEffort, at: String) throws -> Bool {
    guard let at = Instant.date(at).map(Instant.string) else { return false }
    var settled = effort
    settled.settled = true
    try db.execute(
      sql: "INSERT OR REPLACE INTO efforts (workoutId, row) VALUES (?, ?)",
      arguments: [effort.workoutId, Rows.encode(settled)])
    guard let row = try Rows.get(WorkoutRow.self, db, "workouts", id: effort.workoutId),
      row.effort != effort.floor
    else { return false }
    try record(db, .workout(WorkoutChange(id: effort.workoutId, at: at, edit: .effort(effort.floor))))
    return true
  }

  /// Health holds a score mirroring `floor`, the session's effort, since `at`.
  public func markEffortRelated(workoutId: String, floor: Int, at: String) throws {
    try update(workoutId, mark: true) {
      $0.relatedAt = at
      $0.relatedFloor = floor
    }
  }

  /// Health holds no score for the session any more.
  public func markEffortUnrelated(workoutId: String) throws {
    try update(workoutId, mark: true) {
      $0.relatedAt = nil
      $0.relatedFloor = nil
    }
  }

  public func effort(workoutId: String) throws -> SessionEffort? {
    try writer.read { try Self.effort($0, workoutId: workoutId) }
  }

  public func efforts() throws -> [SessionEffort] {
    try writer.read(Self.efforts)
  }

  public static func effort(_ db: Database, workoutId: String) throws -> SessionEffort? {
    try Data.fetchOne(db, sql: "SELECT row FROM efforts WHERE workoutId = ?", arguments: [workoutId])
      .map { try Rows.decode(SessionEffort.self, $0) }
  }

  public static func efforts(_ db: Database) throws -> [SessionEffort] {
    try Data.fetchAll(db, sql: "SELECT row FROM efforts ORDER BY workoutId")
      .map { try Rows.decode(SessionEffort.self, $0) }
  }

  /// One write: the row read, changed and put back, so two edits never lose each other. An entry
  /// created for Health's `mark` is settled: it holds no draft, and a later settle would otherwise
  /// queue its empty floor over the session's synced effort.
  private func update(
    _ workoutId: String, mark: Bool = false, _ change: @Sendable (inout SessionEffort) -> Void
  ) throws {
    try writer.write { db in
      var effort =
        try Self.effort(db, workoutId: workoutId)
        ?? SessionEffort(workoutId: workoutId, floor: nil, settled: mark, relatedAt: nil)
      change(&effort)
      try db.execute(
        sql: "INSERT OR REPLACE INTO efforts (workoutId, row) VALUES (?, ?)",
        arguments: [workoutId, Rows.encode(effort)])
    }
  }
}
