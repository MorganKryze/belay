import Foundation

// Programs, their sessions and slots: one field per change, each merged on its own; a creation
// carries every field and is written once. A value the contract writes as null is a key always
// there: one left out does not read, as the web's rule refuses it.

private enum ProgramKey: String, CodingKey {
  case kind, id, field, at, value
  case name, schedule, programId, position
  case sessionId, rule, exerciseId, measure, sets, repRange, rirTarget, restSec, warmupSets
  case isMain, groupKey, added, skipped
}

private func unknownField(_ field: String, _ c: KeyedDecodingContainer<ProgramKey>)
  -> DecodingError
{
  .dataCorruptedError(forKey: .field, in: c, debugDescription: "no field \(field) in the contract")
}

/// A program: created with its name and schedule, then each on its own, or its removal.
public struct ProgramChange: Codable, Sendable, Equatable {
  public var id: String
  public var at: String
  public var edit: Edit

  public enum Edit: Sendable, Equatable {
    /// Nil: no name.
    case create(name: String?, schedule: Schedule)
    case name(String?)
    case schedule(Schedule)
    case removed(Bool)

    /// The contract's word for it, and the row's time is `<field>At`.
    public var field: String {
      switch self {
      case .create: "create"
      case .name: "name"
      case .schedule: "schedule"
      case .removed: "removed"
      }
    }
  }

  public init(id: String, at: String, edit: Edit) {
    self.id = id
    self.at = at
    self.edit = edit
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: ProgramKey.self)
    id = try c.decode(String.self, forKey: .id)
    at = try c.decode(String.self, forKey: .at)
    let field = try c.decode(String.self, forKey: .field)
    switch field {
    case "create":
      edit = .create(
        name: try c.decodeNullable(String.self, forKey: .name),
        schedule: try c.decode(Schedule.self, forKey: .schedule))
    case "name": edit = .name(try c.decodeNullable(String.self, forKey: .value))
    case "schedule": edit = .schedule(try c.decode(Schedule.self, forKey: .value))
    case "removed": edit = .removed(try c.decode(Bool.self, forKey: .value))
    default: throw unknownField(field, c)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: ProgramKey.self)
    try c.encode("program", forKey: .kind)
    try c.encode(id, forKey: .id)
    try c.encode(edit.field, forKey: .field)
    switch edit {
    case .create(let name, let schedule):
      try c.encode(name, forKey: .name)
      try c.encode(schedule, forKey: .schedule)
    case .name(let name): try c.encode(name, forKey: .value)
    case .schedule(let schedule): try c.encode(schedule, forKey: .value)
    case .removed(let removed): try c.encode(removed, forKey: .value)
    }
    try c.encode(at, forKey: .at)
  }
}

/// A session of a program: its name, its place (its program, nil when set aside, and its position
/// there, which travel together), or its removal.
public struct ProgramSessionChange: Codable, Sendable, Equatable {
  public var id: String
  public var at: String
  public var edit: Edit

  public enum Edit: Sendable, Equatable {
    case create(name: String?, programId: String?, position: Int)
    case name(String?)
    case place(programId: String?, position: Int)
    case removed(Bool)

    public var field: String {
      switch self {
      case .create: "create"
      case .name: "name"
      case .place: "place"
      case .removed: "removed"
      }
    }
  }

  public init(id: String, at: String, edit: Edit) {
    self.id = id
    self.at = at
    self.edit = edit
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: ProgramKey.self)
    id = try c.decode(String.self, forKey: .id)
    at = try c.decode(String.self, forKey: .at)
    let field = try c.decode(String.self, forKey: .field)
    switch field {
    case "create":
      edit = .create(
        name: try c.decodeNullable(String.self, forKey: .name),
        programId: try c.decodeNullable(String.self, forKey: .programId),
        position: try c.decode(Int.self, forKey: .position))
    case "name": edit = .name(try c.decodeNullable(String.self, forKey: .value))
    case "place":
      edit = .place(
        programId: try c.decodeNullable(String.self, forKey: .programId),
        position: try c.decode(Int.self, forKey: .position))
    case "removed": edit = .removed(try c.decode(Bool.self, forKey: .value))
    default: throw unknownField(field, c)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: ProgramKey.self)
    try c.encode("programSession", forKey: .kind)
    try c.encode(id, forKey: .id)
    try c.encode(edit.field, forKey: .field)
    switch edit {
    case .create(let name, let programId, let position):
      try c.encode(name, forKey: .name)
      try c.encode(programId, forKey: .programId)
      try c.encode(position, forKey: .position)
    case .name(let name): try c.encode(name, forKey: .value)
    case .place(let programId, let position):
      try c.encode(programId, forKey: .programId)
      try c.encode(position, forKey: .position)
    case .removed(let removed): try c.encode(removed, forKey: .value)
    }
    try c.encode(at, forKey: .at)
  }
}

/// A slot of a session: created whole; then its exercise with its measure, rep range and
/// warm-ups (one write), or one value at a time. A rep range or warm-ups carry the measure they
/// were written for (nil: repetitions), so the merge refuses them on a slot now in another.
public struct ProgramSlotChange: Codable, Sendable, Equatable {
  public var id: String
  public var at: String
  public var edit: Edit

  public struct Create: Sendable, Equatable {
    public var sessionId: String
    public var position: Int
    /// Nil: the normal section.
    public var rule: SlotRule?
    public var exerciseId: String
    /// Nil: repetitions, the key left out.
    public var measure: Measure?
    public var sets: Int
    public var repRange: [Int]
    public var rirTarget: [Int]
    public var restSec: Int
    public var warmupSets: Int
    public var isMain: Bool
    public var groupKey: String?

    public init(
      sessionId: String, position: Int, rule: SlotRule?, exerciseId: String, measure: Measure?,
      sets: Int, repRange: [Int], rirTarget: [Int], restSec: Int, warmupSets: Int, isMain: Bool,
      groupKey: String?
    ) {
      self.sessionId = sessionId
      self.position = position
      self.rule = rule
      self.exerciseId = exerciseId
      self.measure = measure
      self.sets = sets
      self.repRange = repRange
      self.rirTarget = rirTarget
      self.restSec = restSec
      self.warmupSets = warmupSets
      self.isMain = isMain
      self.groupKey = groupKey
    }

    /// Its values as a slot of a plan, to be judged by the same rule.
    var slot: Slot {
      Slot(
        exerciseId: exerciseId, sets: sets, repRange: repRange, rirTarget: rirTarget,
        restSec: restSec, warmupSets: warmupSets, isMain: isMain, groupKey: groupKey,
        measure: measure, rule: rule)
    }
  }

  public enum Edit: Sendable, Equatable {
    case create(Create)
    case exercise(exerciseId: String, measure: Measure?, repRange: [Int], warmupSets: Int)
    case reps([Int], measure: Measure?)
    case sets(Int)
    case rir([Int])
    case rest(Int)
    case warmups(Int, measure: Measure?)
    case main(Bool)
    case group(String?)
    case rule(SlotRule?)
    case position(Int)
    case removed(Bool)

    public var field: String {
      switch self {
      case .create: "create"
      case .exercise: "exercise"
      case .reps: "reps"
      case .sets: "sets"
      case .rir: "rir"
      case .rest: "rest"
      case .warmups: "warmups"
      case .main: "main"
      case .group: "group"
      case .rule: "rule"
      case .position: "position"
      case .removed: "removed"
      }
    }
  }

  public init(id: String, at: String, edit: Edit) {
    self.id = id
    self.at = at
    self.edit = edit
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: ProgramKey.self)
    id = try c.decode(String.self, forKey: .id)
    at = try c.decode(String.self, forKey: .at)
    let field = try c.decode(String.self, forKey: .field)
    switch field {
    case "create":
      // A program slot is never added or skipped: those belong to one session's copy.
      guard !c.contains(.added), !c.contains(.skipped) else {
        throw DecodingError.dataCorruptedError(
          forKey: .field, in: c, debugDescription: "a program slot is never added or skipped")
      }
      // Its measure is left out for repetitions, never null.
      if c.contains(.measure), try c.decodeNil(forKey: .measure) {
        throw DecodingError.dataCorruptedError(
          forKey: .measure, in: c, debugDescription: "left out, never null")
      }
      edit = .create(
        Create(
          sessionId: try c.decode(String.self, forKey: .sessionId),
          position: try c.decode(Int.self, forKey: .position),
          rule: try c.decodeNullable(SlotRule.self, forKey: .rule),
          exerciseId: try c.decode(String.self, forKey: .exerciseId),
          measure: try c.decodeUnlessAbsent(Measure.self, forKey: .measure),
          sets: try c.decode(Int.self, forKey: .sets),
          repRange: try c.decode([Int].self, forKey: .repRange),
          rirTarget: try c.decode([Int].self, forKey: .rirTarget),
          restSec: try c.decode(Int.self, forKey: .restSec),
          warmupSets: try c.decode(Int.self, forKey: .warmupSets),
          isMain: try c.decode(Bool.self, forKey: .isMain),
          groupKey: try c.decodeNullable(String.self, forKey: .groupKey)))
    case "exercise":
      edit = .exercise(
        exerciseId: try c.decode(String.self, forKey: .exerciseId),
        measure: try c.decodeNullable(Measure.self, forKey: .measure),
        repRange: try c.decode([Int].self, forKey: .repRange),
        warmupSets: try c.decode(Int.self, forKey: .warmupSets))
    case "reps":
      edit = .reps(
        try c.decode([Int].self, forKey: .value),
        measure: try c.decodeNullable(Measure.self, forKey: .measure))
    case "sets": edit = .sets(try c.decode(Int.self, forKey: .value))
    case "rir": edit = .rir(try c.decode([Int].self, forKey: .value))
    case "rest": edit = .rest(try c.decode(Int.self, forKey: .value))
    case "warmups":
      edit = .warmups(
        try c.decode(Int.self, forKey: .value),
        measure: try c.decodeNullable(Measure.self, forKey: .measure))
    case "main": edit = .main(try c.decode(Bool.self, forKey: .value))
    case "group": edit = .group(try c.decodeNullable(String.self, forKey: .value))
    case "rule": edit = .rule(try c.decodeNullable(SlotRule.self, forKey: .value))
    case "position": edit = .position(try c.decode(Int.self, forKey: .value))
    case "removed": edit = .removed(try c.decode(Bool.self, forKey: .value))
    default: throw unknownField(field, c)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: ProgramKey.self)
    try c.encode("programSlot", forKey: .kind)
    try c.encode(id, forKey: .id)
    try c.encode(edit.field, forKey: .field)
    switch edit {
    case .create(let s):
      try c.encode(s.sessionId, forKey: .sessionId)
      try c.encode(s.position, forKey: .position)
      try c.encode(s.rule, forKey: .rule)
      try c.encode(s.exerciseId, forKey: .exerciseId)
      try c.encodeIfPresent(s.measure, forKey: .measure)
      try c.encode(s.sets, forKey: .sets)
      try c.encode(s.repRange, forKey: .repRange)
      try c.encode(s.rirTarget, forKey: .rirTarget)
      try c.encode(s.restSec, forKey: .restSec)
      try c.encode(s.warmupSets, forKey: .warmupSets)
      try c.encode(s.isMain, forKey: .isMain)
      try c.encode(s.groupKey, forKey: .groupKey)
    case .exercise(let exerciseId, let measure, let repRange, let warmupSets):
      try c.encode(exerciseId, forKey: .exerciseId)
      try c.encode(measure, forKey: .measure)
      try c.encode(repRange, forKey: .repRange)
      try c.encode(warmupSets, forKey: .warmupSets)
    case .reps(let range, let measure):
      try c.encode(range, forKey: .value)
      try c.encode(measure, forKey: .measure)
    case .sets(let sets): try c.encode(sets, forKey: .value)
    case .rir(let range): try c.encode(range, forKey: .value)
    case .rest(let seconds): try c.encode(seconds, forKey: .value)
    case .warmups(let count, let measure):
      try c.encode(count, forKey: .value)
      try c.encode(measure, forKey: .measure)
    case .main(let main): try c.encode(main, forKey: .value)
    case .group(let key): try c.encode(key, forKey: .value)
    case .rule(let rule): try c.encode(rule, forKey: .value)
    case .position(let position): try c.encode(position, forKey: .value)
    case .removed(let removed): try c.encode(removed, forKey: .value)
    }
    try c.encode(at, forKey: .at)
  }
}
