import Foundation

/// The phone's own check before a change enters its queue, the web's rule ported: stricter than
/// what the server accepts, so a queued change is never refused for its shape, which would block
/// the whole queue. A body entry is never dated after the person's today: `now` read in
/// `timeZone`, as the web reads the device's clock where it is.
public func isValid(_ change: Change, now: Date, timeZone: TimeZone) -> Bool {
  switch change {
  case .workout(let c):
    return Instant.isCanonical(c.at) && isId(c.id) && isValid(c.edit, at: c.at)
  case .set(let c):
    return Instant.isCanonical(c.at) && isId(c.id) && isId(c.workoutId)
      && isValid(c.edit, at: c.at)
  case .activeProgram(let c):
    return Instant.isCanonical(c.at) && isId(c.programId)
  case .weight(let c):
    return Instant.isCanonical(c.at) && isDay(c.date, now, timeZone)
      && (c.weightKg.map(isWeighingKg) ?? true)
  case .measure(let c):
    return Instant.isCanonical(c.at) && isDay(c.date, now, timeZone)
      && (c.value.map { isMeasureCm(c.field, $0) } ?? true)
  case .intake(let c):
    let most = c.field == .kcal ? Bounds.kcalMax : Bounds.proteinGMax
    return Instant.isCanonical(c.at) && isDay(c.date, now, timeZone)
      && (c.value.map { (0...most).contains($0) } ?? true)
  case .supplementLog(let c):
    return Instant.isCanonical(c.at) && isId(c.supplementId) && isDay(c.date, now, timeZone)
  case .annotation(let c):
    guard Instant.isCanonical(c.at), isId(c.id) else { return false }
    switch c.edit {
    case .fields(let date, let type, let label):
      return isDay(date, now, timeZone)
        && [AnnotationKind.deload, .dietBreak, .note].contains(type)
        && isAnnotationLabel(label)
    case .removed: return true
    }
  case .profile(let c):
    guard Instant.isCanonical(c.at) else { return false }
    switch c.edit {
    case .formula(let formula): return formula.map { [.female, .male].contains($0) } ?? true
    // The birth year against the year of the change: the server allows one year either way.
    case .birthYear(let year):
      return year.map { isBirthYear($0, today: String(c.at.prefix(10))) } ?? true
    case .height(let cm): return cm.map(isProfileHeight) ?? true
    }
  case .target(let c):
    return Instant.isCanonical(c.at)
      && isTargetRange(TargetRange(minPct: c.minPct, maxPct: c.maxPct))
  case .supplement(let c):
    guard Instant.isCanonical(c.at), isId(c.id) else { return false }
    switch c.edit {
    case .name(let name): return isSupplementName(name) && jsTrim(name) == name
    case .removed: return true
    }
  case .activity(let c):
    guard Instant.isCanonical(c.at), isId(c.id) else { return false }
    switch c.edit {
    case .fields(let date, let fields):
      return isDay(date, now, timeZone) && isActivityFields(fields)
    case .removed: return true
    }
  case .steps(let c):
    return Instant.isCanonical(c.at) && isDay(c.date, now, timeZone)
      && (c.value.map(isSteps) ?? true)
  case .program(let c):
    guard Instant.isCanonical(c.at), isId(c.id) else { return false }
    switch c.edit {
    case .create(let name, let schedule):
      return (name.map(isProgramName) ?? true) && isSchedule(schedule)
    case .name(let name): return name.map(isProgramName) ?? true
    case .schedule(let schedule): return isSchedule(schedule)
    case .removed: return true
    }
  case .programSession(let c):
    guard Instant.isCanonical(c.at), isId(c.id) else { return false }
    switch c.edit {
    case .create(let name, let programId, let position):
      return (name.map(isSessionName) ?? true) && isPlace(programId, position)
    case .name(let name): return name.map(isSessionName) ?? true
    case .place(let programId, let position): return isPlace(programId, position)
    case .removed: return true
    }
  case .programSlot(let c):
    return Instant.isCanonical(c.at) && isId(c.id) && isValid(c.edit)
  }
}

// The programs' rules, as the shared stored-program rules hold them.

/// A program's name: 1 to 60 units, nothing `trim()` would take away, no control character.
public func isProgramName(_ name: String) -> Bool { isName(name, max: Bounds.programNameMax) }

/// A session's or slot's place: 0 to 999.
public func isPosition(_ position: Int) -> Bool { (0...Bounds.positionMax).contains(position) }

/// In turn or on fixed days, a session id or nil for each of the seven days.
public func isSchedule(_ schedule: Schedule) -> Bool {
  [Schedule.Mode.rotation, .fixed].contains(schedule.mode)
    && schedule.days.count == Bounds.scheduleDays
    && schedule.days.allSatisfy { $0.map(isId) ?? true }
}

/// A program, or none (set aside), and a position there.
private func isPlace(_ programId: String?, _ position: Int) -> Bool {
  (programId.map(isId) ?? true) && isPosition(position)
}

/// The slot values a change sets one at a time.
enum SlotField { case reps, sets, rir, rest, warmups, group }

/// One value within a slot's bounds, judged on a valid slot that differs by that value alone, in
/// the measure given (nil: repetitions). The shared rule's default measure is seconds: a rep range
/// and warm-ups say theirs, the other values are bounded alike in either.
func isSlotValue(_ field: SlotField, _ value: SlotValue, measure: Measure? = .seconds) -> Bool {
  var slot = Slot(
    exerciseId: "ds:0001", sets: 1, repRange: [1, 1], rirTarget: [0, 0], restSec: 0,
    warmupSets: 0, isMain: false, groupKey: nil, measure: measure)
  switch (field, value) {
  case (.reps, .range(let range)): slot.repRange = range
  case (.rir, .range(let range)): slot.rirTarget = range
  case (.sets, .count(let n)): slot.sets = n
  case (.rest, .count(let n)): slot.restSec = n
  case (.warmups, .count(let n)): slot.warmupSets = n
  case (.group, .key(let key)): slot.groupKey = key
  default: return false
  }
  return isSlot(slot)
}

enum SlotValue {
  case range([Int])
  case count(Int)
  case key(String?)
}

private func isValid(_ edit: ProgramSlotChange.Edit) -> Bool {
  // Only the measures this version knows: nil (repetitions) or seconds.
  let isMeasure = { (m: Measure?) in m.map { $0 == .seconds } ?? true }
  switch edit {
  case .create(let c):
    // The server refuses a timed slot created with warm-ups.
    return isId(c.sessionId) && isPosition(c.position) && isSlot(c.slot)
      && (c.slot.measure != .seconds || c.slot.warmupSets == 0)
  case .exercise(let exerciseId, let measure, let repRange, let warmupSets):
    return isExerciseId(exerciseId) && isMeasure(measure)
      && isSlotValue(.reps, .range(repRange), measure: measure)
      && isSlotValue(.warmups, .count(warmupSets), measure: measure)
  case .reps(let range, let measure):
    return isMeasure(measure) && isSlotValue(.reps, .range(range), measure: measure)
  case .warmups(let count, let measure):
    return isMeasure(measure) && isSlotValue(.warmups, .count(count), measure: measure)
  case .sets(let n): return isSlotValue(.sets, .count(n))
  case .rir(let range): return isSlotValue(.rir, .range(range))
  case .rest(let n): return isSlotValue(.rest, .count(n))
  case .group(let key): return isSlotValue(.group, .key(key))
  case .rule(let rule): return rule.map { $0 == .noClimbing } ?? true
  case .position(let position): return isPosition(position)
  case .main, .removed: return true
  }
}

// The rules behind the kinds written from the settings and the tools, as the shared rules hold
// them; screens and rules call these, never a copy.

/// The birth years the tools take on `today` (`YYYY-MM-DD`): ages 15 to 100.
public func birthYearRange(today: String) -> ClosedRange<Int> {
  let year = calendarYear(today)
  return (year - Bounds.ageYears.upperBound)...(year - Bounds.ageYears.lowerBound)
}

/// The year of a local day (`YYYY-MM-DD`), 0 when it does not read: the age and the birth years
/// both count from it.
func calendarYear(_ today: String) -> Int { Int(today.prefix(4)) ?? 0 }

public func isBirthYear(_ year: Int, today: String) -> Bool {
  birthYearRange(today: today).contains(year)
}

/// In whole centimetres, within the tools' range.
public func isProfileHeight(_ cm: Int) -> Bool { Bounds.heightCm.contains(cm) }

/// 1 to 40 units once trimmed, on one line.
public func isSupplementName(_ name: String) -> Bool {
  let trimmed = jsTrim(name).utf16.count
  return (1...Bounds.supplementNameMax).contains(trimmed)
    && !name.unicodeScalars.contains { $0 == "\n" || $0 == "\r" }
}

public func isActivityMinutes(_ minutes: Int) -> Bool {
  Bounds.activityMinutes.contains(minutes) && minutes % Bounds.activityMinutesStep == 0
}

public func isClimbRuns(_ runs: Int) -> Bool { Bounds.climbRuns.contains(runs) }

public func isSteps(_ steps: Int) -> Bool { Bounds.steps.contains(steps) }

/// A cardio type for cardio only, the climbing fields for climbing only, each optional there, a
/// grade or a colour but not both.
public func isActivityFields(_ f: ActivityFields) -> Bool {
  guard Bounds.activityKinds.contains(f.type), isActivityMinutes(f.durationMin) else {
    return false
  }
  if f.type == "cardio" {
    return f.cardioType.map(Bounds.cardioTypes.contains) == true && f.climbStyle == nil
      && f.climbRuns == nil && f.climbGrade == nil && f.climbColor == nil
  }
  return f.cardioType == nil
    && (f.climbStyle.map(Bounds.climbStyles.contains) ?? true)
    && (f.climbRuns.map(isClimbRuns) ?? true)
    && (f.climbGrade.map(Bounds.climbGrades.contains) ?? true)
    && (f.climbColor.map(Bounds.climbColors.contains) ?? true)
    && (f.climbGrade == nil || f.climbColor == nil)
}

/// A real calendar day as `YYYY-MM-DD`, from 1900 on and not after today where the person is.
/// The text compares as the days do.
private func isDay(_ date: String, _ now: Date, _ timeZone: TimeZone) -> Bool {
  let bytes = Array(date.utf8)
  guard bytes.count == 10, bytes[4] == UInt8(ascii: "-"), bytes[7] == UInt8(ascii: "-"),
    bytes.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || isDigit($0.element) }),
    let year = Int(date.prefix(4)), let month = Int(date.dropFirst(5).prefix(2)),
    let day = Int(date.suffix(2))
  else { return false }
  let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
  let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  guard (1...12).contains(month), (1...lengths[month - 1]).contains(day) else { return false }
  return date >= Bounds.minDate && date <= toISODate(now, timeZone: timeZone)
}

private func isValid(_ edit: WorkoutChange.Edit, at: String) -> Bool {
  switch edit {
  case .start(let start):
    return isSessionCode(start.sessionCode)
      && (start.sessionId.value.map(isId) ?? true)
      && (start.sessionName.value.map(isSessionName) ?? true)
      && isPlan(start.plan)
      && isTime(start.startedAt, of: at)
  case .plan(let plan): return isPlan(plan)
  case .startedAt(let time): return isTime(time, of: at)
  case .ended(let time): return time.map { isTime($0, of: at) } ?? true
  case .note(let note): return note.map { isNote($0) && !isBlank($0) } ?? true
  case .effort(let floor): return floor.map(SessionEffort.floors.contains) ?? true
  case .exerciseNotes(let notes): return isExerciseNotes(notes)
  case .removed: return true
  }
}

private func isValid(_ edit: SetChange.Edit, at: String) -> Bool {
  switch edit {
  case .create(let c):
    // Positions 0 to 2 are the warm-ups (no RIR, in reps), the work sets come after them.
    return (0..<Bounds.maxSlots).contains(c.slotIndex)
      && (0...Bounds.maxPosition).contains(c.position)
      && c.warmup == (c.position < Bounds.maxWarmups)
      && isExerciseId(c.exerciseId)
      && isLoad(c.values)
      && (!c.warmup || (c.values.rir == nil && c.values.seconds.value == nil))
      && isTime(c.doneAt, of: at)
  case .values(let values): return isLoad(values)
  case .removed: return true
  }
}

/// Lower case, as the phone writes ids (UUID v7), and inside what the server's uuid check takes.
func isId(_ text: String) -> Bool {
  let bytes = Array(text.utf8)
  guard bytes.count == 36 else { return false }
  for (i, byte) in bytes.enumerated() {
    switch i {
    case 8, 13, 18, 23: guard byte == UInt8(ascii: "-") else { return false }
    case 14: guard (UInt8(ascii: "1")...UInt8(ascii: "8")).contains(byte) else { return false }
    case 19: guard "89ab".utf8.contains(byte) else { return false }
    default: guard isHex(byte) else { return false }
    }
  }
  return true
}

private func isHex(_ byte: UInt8) -> Bool {
  (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
}

private func isDigit(_ byte: UInt8) -> Bool {
  (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
}

/// `ds:<dataset id>` or `belay:<slug>`, the slug in lower-case letters, digits and dashes.
func isExerciseId(_ id: String) -> Bool {
  let name: Substring
  if id.hasPrefix("ds:") {
    name = id.dropFirst(3)
  } else if id.hasPrefix("belay:") {
    name = id.dropFirst(6)
  } else {
    return false
  }
  return (1...Bounds.exerciseNameMax).contains(name.utf8.count)
    && name.utf8.allSatisfy {
      isDigit($0) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) || $0 == UInt8(ascii: "-")
    }
}

private func isSessionCode(_ code: String) -> Bool {
  code.utf8.count == 1
    && code.utf8.allSatisfy { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) }
}

/// A session's time is never before 1900, nor more than the clock slack after the time of its
/// change: the server clamps that time to its own clock and keeps session times a little ahead.
private func isTime(_ time: String, of at: String) -> Bool {
  guard Instant.isCanonical(time), time >= Bounds.minTime,
    let t = Instant.milliseconds(time), let a = Instant.milliseconds(at)
  else { return false }
  return t <= a + Int64(Bounds.clockSlackMs)
}

/// 0 to 500 kg on the grid; the tolerance absorbs binary noise.
func isSetKg(_ kg: Double) -> Bool {
  let steps = kg / Bounds.setKgStep
  return kg.isFinite && kg >= Bounds.setKgMin && kg <= Bounds.setKgMax
    && abs(steps - steps.rounded()) < 1e-6
}

/// Reps or seconds, never both, and a timed set has no RIR. No seconds at all is a set in reps,
/// as every set was before timed ones.
private func isLoad(_ v: SetValues) -> Bool {
  guard isSetKg(v.weightKg), v.rir.map({ (0...Bounds.rirMax).contains($0) }) ?? true else {
    return false
  }
  guard let seconds = v.seconds.value else {
    return v.reps.map { (0...Bounds.repsMax).contains($0) } ?? false
  }
  return v.reps == nil && (0...Bounds.secondsMax).contains(seconds) && v.rir == nil
}

/// Counted in UTF-16 units, as the web counts them, so never more than the database holds.
private func isNote(_ note: String) -> Bool { note.utf16.count <= Bounds.noteMax }

/// The longest start of `note` the bound allows, cut between characters: a cut inside an emoji's
/// pair of units would leave no valid string, and a longer note is refused when written.
public func fitNote(_ note: String) -> String {
  var units = 0
  var end = note.startIndex
  for index in note.indices {
    let next = note.index(after: index)
    units += note.utf16.distance(from: index, to: next)
    guard units <= Bounds.noteMax else { break }
    end = next
  }
  return String(note[..<end])
}

/// What JavaScript's `trim()` takes away: its white space and line terminators.
private func isJSSpace(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.value {
  case 0x09...0x0D, 0x20, 0xA0, 0x2028, 0x2029, 0xFEFF: return true
  default: return scalar.properties.generalCategory == .spaceSeparator
  }
}

private func isBlank(_ text: String) -> Bool { text.unicodeScalars.allSatisfy(isJSSpace) }

/// `text` as JavaScript's `trim()` leaves it.
func jsTrim(_ text: String) -> String {
  let scalars = text.unicodeScalars
  guard let first = scalars.firstIndex(where: { !isJSSpace($0) }),
    let last = scalars.lastIndex(where: { !isJSSpace($0) })
  else { return "" }
  return String(scalars[first...last])
}

/// 1 to 40 units, nothing `trim()` would take away, no control character.
func isSessionName(_ name: String) -> Bool { isName(name, max: Bounds.sessionNameMax) }

private func isName(_ name: String, max: Int) -> Bool {
  guard let first = name.unicodeScalars.first, let last = name.unicodeScalars.last else {
    return false
  }
  return name.utf16.count <= max && !isJSSpace(first) && !isJSSpace(last)
    && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
}

/// An exercise note per slot index, "0" to "29", each 1 to 500 units.
private func isExerciseNotes(_ notes: [String: String]) -> Bool {
  notes.allSatisfy { key, text in
    let digits = Array(key.utf8)
    let isIndex =
      (digits == [UInt8(ascii: "0")])
      || (1...2).contains(digits.count) && digits[0] != UInt8(ascii: "0")
        && digits.allSatisfy(isDigit)
    return isIndex && Int(key).map { $0 < Bounds.maxSlots } == true && !text.isEmpty
      && isNote(text)
  }
}

private func isRange(_ range: [Int], _ bounds: ClosedRange<Int>) -> Bool {
  range.count == 2 && bounds.contains(range[0]) && range[0] <= range[1]
    && range[1] <= bounds.upperBound
}

func isSlot(_ slot: Slot) -> Bool {
  isExerciseId(slot.exerciseId)
    && (1...Bounds.slotSets).contains(slot.sets)
    && isRange(slot.repRange, 1...(slot.measure == .seconds ? Bounds.slotSeconds : Bounds.slotReps))
    && isRange(slot.rirTarget, 0...Bounds.rirMax)
    && (0...Bounds.slotRestSec).contains(slot.restSec)
    && (0...Bounds.maxWarmups).contains(slot.warmupSets)
    && (slot.groupKey.map(isGroupKey) ?? true)
    && slot.added != false
    // Only the values this version knows: one read from a newer server is never sent back.
    && (slot.measure.map { $0 == .seconds } ?? true)
    && (slot.rule.map { $0 == .noClimbing } ?? true)
}

private func isGroupKey(_ key: String) -> Bool {
  (1...Bounds.groupKeyMax).contains(key.utf8.count)
    && key.utf8.allSatisfy {
      isDigit($0) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
        || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0)
    }
}

private func isPlan(_ plan: [Slot]) -> Bool {
  (1...Bounds.maxSlots).contains(plan.count) && plan.allSatisfy(isSlot)
    && planBytes(plan) <= Bounds.planMaxBytes
}

/// The size PostgreSQL gives the plan as text: jsonb writes ": " and ", " where JSON.stringify
/// writes ":" and ",", so each separator counts one more byte. Read on valid slots only, whose
/// text is ASCII and needs no escape, so the encoder's bytes are JSON.stringify's.
private func planBytes(_ plan: [Slot]) -> Int {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.withoutEscapingSlashes]
  guard let text = try? encoder.encode(plan) else { return .max }
  var separators = 0
  var inString = false
  for byte in text {
    if byte == UInt8(ascii: "\"") {
      inString.toggle()
    } else if !inString && (byte == UInt8(ascii: ":") || byte == UInt8(ascii: ",")) {
      separators += 1
    }
  }
  return text.count + separators
}
