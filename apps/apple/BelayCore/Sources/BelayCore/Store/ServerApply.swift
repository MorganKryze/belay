import Foundation
import GRDB

// What the server's answer does to the store, in one transaction, so a closed app never keeps
// half of it.

extension AccountStore {
  /// The oldest `limit` queued changes and the cursor, read together.
  public func syncBatch(limit: Int) throws -> (entries: [OutboxEntry], cursor: String) {
    try writer.read { db in (try Self.outbox(db, limit: limit), try Self.cursor(db)) }
  }

  /// « Effacer la liste »: the refusals the person has read leave the phone, `ids` those on
  /// screen; one recorded by a sync since stays until it is shown. Nothing is queued: the list
  /// was never the server's.
  public func clearRejected(ids: [Int64]) throws {
    try writer.write { db in
      for id in ids { try db.execute(sql: "DELETE FROM rejected WHERE id = ?", arguments: [id]) }
    }
  }

  /// After a 200: drops exactly the changes that were sent, keeps a trace of the refused ones and
  /// takes back what they showed, takes the server's rows, then puts back on top the changes
  /// queued meanwhile unless the server holds a later write, and keeps the cursor. Kinds the
  /// store does not keep are not even read.
  public func applyServer(sent: [OutboxEntry], response: SyncResponse, now: Date = Date()) throws {
    try writer.write { db in
      for entry in sent {
        try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [entry.id])
      }
      // One after the other, in the answer's order: two changes of one row each read it, then
      // write it.
      for refusal in response.rejected {
        guard sent.indices.contains(refusal.index) else { continue }
        let entry = sent[refusal.index]
        try db.execute(
          sql: "INSERT INTO rejected (bytes, reason) VALUES (?, ?)",
          arguments: [entry.bytes, refusal.reason])
        try Self.revert(db, entry.change)
      }
      for row in response.workouts { try Rows.put(db, "workouts", id: row.id, row) }
      for row in response.sets { try Rows.putSet(db, row) }
      // Absent from an older server's answer: nothing to take.
      for row in response.programs ?? [] { try Rows.put(db, "programs", id: row.id, row) }
      for row in response.programSessions ?? [] {
        try Rows.put(db, "programSessions", id: row.id, row)
      }
      for row in response.programSlots ?? [] { try Rows.put(db, "programSlots", id: row.id, row) }
      if let pointer = response.activeProgram { try Rows.putSingle(db, "activeProgram", pointer) }
      for row in response.activities { try Rows.put(db, "activities", id: row.id, row) }
      for row in response.weights ?? [] { try BodyRows.put(db, row) }
      for row in response.measures ?? [] { try BodyRows.put(db, row) }
      for row in response.intake ?? [] { try BodyRows.put(db, row) }
      for row in response.supplements ?? [] { try Rows.put(db, "supplements", id: row.id, row) }
      for row in response.supplementLogs ?? [] { try BodyRows.put(db, row) }
      for row in response.annotations ?? [] { try Rows.put(db, "annotations", id: row.id, row) }
      // A pulled day the import wrote that is not the answer to what this phone sent was
      // typed elsewhere, even with the import's own value.
      var typedElsewhere: [StepsRow] = []
      for row in response.steps ?? [] {
        if try BodyRows.steps(db, date: row.date) != row, !Self.echoes(row, sent) {
          typedElsewhere.append(row)
        }
        try BodyRows.put(db, row)
      }
      if let target = response.target { try Rows.putSingle(db, "target", target) }
      if let profile = response.profile { try Rows.putSingle(db, "profile", profile) }
      // Only after the rows: a change queued while the request was out is newer than what the
      // server sent, and must stay what the screen shows.
      // A slot change merges as on the server, the queue as one batch: one written for another
      // measure than the server's row stays out, as the server will refuse it.
      var batch = Set<String>()
      for entry in try Self.outbox(db, limit: nil) {
        if case .programSlot = entry.change {
          _ = try Self.applyProgram(db, entry.change, batch: &batch)
        } else if isNewer(entry.change.at, try Self.localAt(db, entry.change)) {
          try Self.applyLocal(db, entry.change)
        }
      }
      // Unless a change queued since is newer and still stands.
      for row in typedElsewhere where try BodyRows.steps(db, date: row.date) == row {
        try BodyRows.putStepsWritten(db, date: row.date, value: nil)
      }
      // The open session was finished or removed on another device: this one lets it go.
      if let active = try Rows.single(ActiveSession.self, db, "activeSession") {
        let session = try Rows.get(WorkoutRow.self, db, "workouts", id: active.workoutId)
        if session == nil || session?.endedAt != nil || session?.removed == true {
          try Rows.clearSingle(db, "activeSession")
        }
      }
      try db.execute(
        sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('cursor', ?)",
        arguments: [response.cursor])
      // Nothing more to pull and nothing left to send: the store holds what the server holds, as
      // of now. The export says how fresh it is from this.
      if !response.hasMore, try Self.queued(db) == 0 {
        try db.execute(
          sql: "INSERT OR REPLACE INTO meta (key, value) VALUES ('lastSync', ?)",
          arguments: [ISO8601DateFormatter.withMilliseconds.string(from: now)])
      }
    }
  }

  /// Whether `row` is the server's answer to a steps change in `sent`: the same value, at the
  /// time it was sent or the earlier one the server clamped it to. A later time is a write that
  /// won over it.
  private static func echoes(_ row: StepsRow, _ sent: [OutboxEntry]) -> Bool {
    sent.contains {
      guard case .steps(let c) = $0.change, c.date == row.date, c.value == row.steps,
        let at = row.stepsAt
      else { return false }
      return !isNewer(at, c.at)
    }
  }

  /// What a refused change put on screen goes, unless something later replaced it. The server
  /// sends back what it holds for that row, if anything, in the same answer.
  static func revert(_ db: Database, _ change: Change) throws {
    guard try localAt(db, change) == change.at else { return }
    switch change {
    case .workout(let c):
      // A refused start takes its session away; a refused field goes back to unwritten. A
      // refused plan or start time keeps the value shown until the server's row replaces it.
      if case .start = c.edit { return try Rows.delete(db, "workouts", id: c.id) }
      guard var row = try Rows.get(WorkoutRow.self, db, "workouts", id: c.id) else { return }
      switch c.edit {
      case .start: return
      case .plan: row.planAt = nil
      case .startedAt: row.startedAtAt = nil
      case .ended: (row.endedAt, row.endedAtAt) = (nil, nil)
      case .note: (row.note, row.noteAt) = (nil, nil)
      case .effort: (row.effort, row.effortAt) = (nil, nil)
      case .exerciseNotes: (row.exerciseNotes, row.exerciseNotesAt) = ([:], nil)
      case .removed: (row.removed, row.removedAt) = (false, nil)
      }
      try Rows.put(db, "workouts", id: c.id, row)
    case .set(let c):
      switch c.edit {
      case .create: try Rows.delete(db, "sets", id: c.id)
      // A refused correction is replaced by the stored set, which the server sends back.
      case .values: return
      case .removed:
        guard var row = try Rows.get(SetRow.self, db, "sets", id: c.id) else { return }
        (row.removed, row.removedAt) = (false, nil)
        try Rows.putSet(db, row)
      }
    // As the web does: the pointer goes, the starting one shows until the server's comes back.
    case .activeProgram: try Rows.clearSingle(db, "activeProgram")
    case .program, .programSession, .programSlot: try revertProgram(db, change)
    case .weight, .measure, .intake, .supplementLog, .annotation, .profile, .target, .supplement,
      .activity, .steps:
      try revertBody(db, change)
    }
  }
}

extension Change {
  /// When the change was written.
  var at: String {
    switch self {
    case .workout(let c): c.at
    case .set(let c): c.at
    case .activeProgram(let c): c.at
    case .weight(let c): c.at
    case .measure(let c): c.at
    case .intake(let c): c.at
    case .supplementLog(let c): c.at
    case .annotation(let c): c.at
    case .profile(let c): c.at
    case .target(let c): c.at
    case .supplement(let c): c.at
    case .activity(let c): c.at
    case .steps(let c): c.at
    case .program(let c): c.at
    case .programSession(let c): c.at
    case .programSlot(let c): c.at
    }
  }
}
