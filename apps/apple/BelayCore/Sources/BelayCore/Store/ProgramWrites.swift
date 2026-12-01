import Foundation
import GRDB

// The programs, their sessions and slots in this device's copy, merged as the web merges them: a
// creation writes its row once, a field change its value and time, a slot's through the slot
// merge. A starting program's row this device never wrote reads from the seed, every field
// unwritten, as the server seeds it.

/// What merging one program change did.
enum ProgramMerge: Equatable {
  case written
  /// Nothing written: the row holds the change already, or a later time, or is held nowhere.
  case kept
  /// The server refuses it: a rep range or warm-ups written for another measure than the slot's.
  case refused
}

extension AccountStore {
  /// An import's or an attach's change, which carries its own time: merged only where it is
  /// later than what this store holds, so an older one never replaces a later value. `batch`
  /// gathers the slot times written so far by the same batch.
  static func mergeProgram(_ db: Database, _ change: Change, batch: inout Set<String>) throws
    -> ProgramMerge
  {
    guard isNewer(change.at, try programLocalAt(db, change)) else { return .kept }
    return try applyProgram(db, change, batch: &batch)
  }

  /// The time of the field a program change writes, as this device holds it; nil: never written.
  /// A creation's is its own time once the row is there: it is written once.
  static func programLocalAt(_ db: Database, _ change: Change) throws -> String? {
    switch change {
    case .program(let c):
      let row = try programRow(db, id: c.id)
      switch c.edit {
      case .create: return row == nil ? nil : c.at
      case .name: return row?.nameAt
      case .schedule: return row?.scheduleAt
      case .removed: return row?.removedAt
      }
    case .programSession(let c):
      let row = try sessionRow(db, id: c.id)
      switch c.edit {
      case .create: return row == nil ? nil : c.at
      case .name: return row?.nameAt
      case .place: return row?.placeAt
      case .removed: return row?.removedAt
      }
    case .programSlot(let c):
      let row = try slotRow(db, id: c.id)
      if case .create = c.edit { return row == nil ? nil : c.at }
      return row?.time(of: c.edit.field)
    default: return nil
    }
  }

  /// Writes a program change into this device's copy, with no check of its time against the row's
  /// but the slot merge's own.
  static func applyProgram(_ db: Database, _ change: Change, batch: inout Set<String>) throws
    -> ProgramMerge
  {
    switch change {
    case .program(let c):
      if case .create(let name, let schedule) = c.edit {
        guard try programRow(db, id: c.id) == nil else { return .kept }
        let row = ProgramRow(
          id: c.id, name: name, nameAt: nil, schedule: schedule, scheduleAt: nil, removed: false,
          removedAt: nil)
        try Rows.put(db, "programs", id: c.id, row)
        return .written
      }
      guard var row = try programRow(db, id: c.id) else { return .kept }
      switch c.edit {
      case .create: return .kept
      case .name(let name): (row.name, row.nameAt) = (name, c.at)
      case .schedule(let schedule): (row.schedule, row.scheduleAt) = (schedule, c.at)
      case .removed(let removed): (row.removed, row.removedAt) = (removed, c.at)
      }
      try Rows.put(db, "programs", id: c.id, row)
      return .written
    case .programSession(let c):
      if case .create(let name, let programId, let position) = c.edit {
        guard try sessionRow(db, id: c.id) == nil else { return .kept }
        let row = ProgramSessionRow(
          id: c.id, name: name, nameAt: nil, programId: programId, position: position,
          placeAt: nil, removed: false, removedAt: nil)
        try Rows.put(db, "programSessions", id: c.id, row)
        return .written
      }
      guard var row = try sessionRow(db, id: c.id) else { return .kept }
      switch c.edit {
      case .create: return .kept
      case .name(let name): (row.name, row.nameAt) = (name, c.at)
      case .place(let programId, let position):
        (row.programId, row.position, row.placeAt) = (programId, position, c.at)
      case .removed(let removed): (row.removed, row.removedAt) = (removed, c.at)
      }
      try Rows.put(db, "programSessions", id: c.id, row)
      return .written
    case .programSlot(let c):
      if case .create(let s) = c.edit {
        guard try slotRow(db, id: c.id) == nil else { return .kept }
        let row = ProgramSlotRow(
          id: c.id, sessionId: s.sessionId, position: s.position, positionAt: nil,
          exerciseId: s.exerciseId, measure: s.measure, exerciseAt: nil, repRange: s.repRange,
          repsAt: nil, sets: s.sets, setsAt: nil, rirTarget: s.rirTarget, rirAt: nil,
          restSec: s.restSec, restAt: nil, warmupSets: s.warmupSets, warmupsAt: nil,
          isMain: s.isMain, mainAt: nil, groupKey: s.groupKey, groupAt: nil, rule: s.rule,
          ruleAt: nil, removed: false, removedAt: nil)
        try Rows.put(db, "programSlots", id: c.id, row)
        return .written
      }
      guard let row = try slotRow(db, id: c.id) else { return .kept }
      switch mergeSlotInBatch(row, c, written: &batch) {
      case .kept: return .kept
      case .refused: return .refused
      case .merged(let next):
        try Rows.put(db, "programSlots", id: c.id, next)
        return .written
      }
    default: return .kept
    }
  }

  /// What a refused program change put on screen goes: a creation takes its row away, a field
  /// goes back to unwritten, its value shown until the server's row (sent back in the same
  /// answer) replaces it, a removal or restore is taken back. Called once `localAt` showed the
  /// refused write is still the one held.
  static func revertProgram(_ db: Database, _ change: Change) throws {
    switch change {
    case .program(let c):
      if case .create = c.edit { return try Rows.delete(db, "programs", id: c.id) }
      guard var row = try programRow(db, id: c.id) else { return }
      switch c.edit {
      case .create: return
      case .name: row.nameAt = nil
      case .schedule: row.scheduleAt = nil
      case .removed(let removed): (row.removed, row.removedAt) = (!removed, nil)
      }
      try Rows.put(db, "programs", id: c.id, row)
    case .programSession(let c):
      if case .create = c.edit { return try Rows.delete(db, "programSessions", id: c.id) }
      guard var row = try sessionRow(db, id: c.id) else { return }
      switch c.edit {
      case .create: return
      case .name: row.nameAt = nil
      case .place: row.placeAt = nil
      case .removed(let removed): (row.removed, row.removedAt) = (!removed, nil)
      }
      try Rows.put(db, "programSessions", id: c.id, row)
    case .programSlot(let c):
      if case .create = c.edit { return try Rows.delete(db, "programSlots", id: c.id) }
      guard var row = try slotRow(db, id: c.id) else { return }
      row.setTime(of: c.edit.field, nil)
      if case .removed(let removed) = c.edit { row.removed = !removed }
      try Rows.put(db, "programSlots", id: c.id, row)
    default: return
    }
  }

  // A row as this device holds it: written here or received, else the starting row.

  private static func programRow(_ db: Database, id: String) throws -> ProgramRow? {
    if let row = try Rows.get(ProgramRow.self, db, "programs", id: id) { return row }
    return Seed.programs.programs.first { $0.id == id }
  }

  private static func sessionRow(_ db: Database, id: String) throws -> ProgramSessionRow? {
    if let row = try Rows.get(ProgramSessionRow.self, db, "programSessions", id: id) { return row }
    return Seed.programs.sessions.first { $0.id == id }
  }

  private static func slotRow(_ db: Database, id: String) throws -> ProgramSlotRow? {
    if let row = try Rows.get(ProgramSlotRow.self, db, "programSlots", id: id) { return row }
    return Seed.programs.slots.first { $0.id == id }
  }
}
