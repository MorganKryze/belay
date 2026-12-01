import Foundation

/// What one change does to a slot's row.
public enum SlotMerge: Sendable, Equatable {
  /// Nothing written: the row holds a time as recent, or the change is a creation.
  case kept
  /// A rep range or warm-ups written for another measure than the row's, or a slot out of its
  /// bounds: the server refuses it, and the phone takes it back.
  case refused
  case merged(ProgramSlotRow)
}

extension ProgramSlotRow {
  /// The time of the field a change writes, `<field>At`; nil for a creation, which has none.
  func time(of field: String) -> String? {
    switch field {
    case "exercise": exerciseAt
    case "reps": repsAt
    case "sets": setsAt
    case "rir": rirAt
    case "rest": restAt
    case "warmups": warmupsAt
    case "main": mainAt
    case "group": groupAt
    case "rule": ruleAt
    case "position": positionAt
    case "removed": removedAt
    default: nil
    }
  }

  mutating func setTime(of field: String, _ time: String?) {
    switch field {
    case "exercise": exerciseAt = time
    case "reps": repsAt = time
    case "sets": setsAt = time
    case "rir": rirAt = time
    case "rest": restAt = time
    case "warmups": warmupsAt = time
    case "main": mainAt = time
    case "group": groupAt = time
    case "rule": ruleAt = time
    case "position": positionAt = time
    case "removed": removedAt = time
    default: return
    }
  }

  /// Its values as a slot of a plan, to be judged by the same rule.
  var slot: Slot {
    Slot(
      exerciseId: exerciseId, sets: sets, repRange: repRange, rirTarget: rirTarget,
      restSec: restSec, warmupSets: warmupSets, isMain: isMain, groupKey: groupKey,
      measure: measure, rule: rule)
  }
}

/// One change over a slot's stored row, field by field, as the server and the web merge it. In
/// another measure the row's range and warm-ups mean nothing, so an exercise in another measure
/// replaces them however recent; in the same one they stay, as the change carries the sender's
/// unedited values. A range or warm-ups built on a view from before a change of measure is
/// refused whatever its time, never dropped as merely stale, so the sender learns it did not land.
public func mergeSlotChange(_ row: ProgramSlotRow, _ change: ProgramSlotChange) -> SlotMerge {
  let at = change.at
  var next = row
  switch change.edit {
  case .create: return .kept
  case .exercise(let exerciseId, let measure, let repRange, let warmupSets):
    guard isNewer(at, row.exerciseAt) else { return .kept }
    (next.exerciseId, next.measure, next.exerciseAt) = (exerciseId, measure, at)
    if measure != row.measure {
      (next.repRange, next.repsAt) = (repRange, at)
      (next.warmupSets, next.warmupsAt) = (warmupSets, at)
    }
  default:
    switch change.edit {
    case .reps(_, let measure), .warmups(_, let measure):
      guard measure == row.measure else { return .refused }
    default: break
    }
    guard isNewer(at, row.time(of: change.edit.field)) else { return .kept }
    switch change.edit {
    case .reps(let range, _): next.repRange = range
    case .sets(let n): next.sets = n
    case .rir(let range): next.rirTarget = range
    case .rest(let n): next.restSec = n
    case .warmups(let n, _): next.warmupSets = n
    case .main(let main): next.isMain = main
    case .group(let key): next.groupKey = key
    case .rule(let rule): next.rule = rule
    case .position(let position): next.position = position
    case .removed(let removed): next.removed = removed
    case .create, .exercise: return .kept
    }
    next.setTime(of: change.edit.field, at)
  }
  // A timed slot takes no warm-up, whichever change brought it.
  if next.measure == .seconds && next.warmupSets > 0 { return .refused }
  return isSlot(next.slot) ? .merged(next) : .refused
}

/// One change of a batch over a slot's row, as `mergeSlotChange`, but a later change wins a tie
/// with a time an earlier change of the same batch wrote: two edits at one instant still arrive
/// in the order made. Against what was stored before the batch the rule stays strict. `written`
/// gathers the times the batch wrote, by slot.
public func mergeSlotInBatch(
  _ row: ProgramSlotRow, _ change: ProgramSlotChange, written: inout Set<String>
) -> SlotMerge {
  let field = change.edit.field
  let key = row.id + field + "At"
  var base = row
  if written.contains(key), let held = row.time(of: field), !isNewer(held, change.at) {
    base.setTime(of: field, nil)
  }
  let outcome = mergeSlotChange(base, change)
  guard case .merged(let next) = outcome else { return outcome }
  written.insert(key)
  // An exercise in another measure writes the range's and the warm-ups' times too.
  if next.measure != row.measure {
    written.insert(row.id + "repsAt")
    written.insert(row.id + "warmupsAt")
  }
  return outcome
}
