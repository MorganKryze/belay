public import Foundation
import GRDB

// A file of « tes données Belay » taken back in, as the web takes it: the whole file checked
// before anything is written, then the changes its rows give, written through the same merge as a
// local write, in one write, only where they are later than what the store holds.

/// What reading a file found. A refusal names the first refused row's kind and, where it has one,
/// its day in the person's time zone.
public enum ExportRead: Sendable, Equatable {
  case file(ExportFile)
  /// No Belay export, damaged around its rows, or written later than now.
  case notBelay
  /// A Belay export of a version this app does not read yet.
  case laterVersion
  /// A row out of its shape, or giving a change the contract refuses.
  case refused(kind: String, date: String?)
}

private typealias Object = [String: JSONValue]

/// The kinds of a file's rows, in the shared schema's order: the first refusal is the web's.
private let rowKinds: [(name: String, single: Bool, fits: @Sendable (JSONValue) -> Bool)] = [
  ("weights", false, fits(WeightRow.self)),
  ("measures", false, fits(MeasureRow.self)),
  ("intake", false, fits(IntakeRow.self)),
  ("supplements", false, fits(SupplementRow.self)),
  ("supplementLogs", false, fits(SupplementLogRow.self)),
  ("annotations", false, fits(AnnotationRow.self)),
  ("steps", false, fits(StepsRow.self)),
  ("activities", false, fits(ActivityRow.self)),
  ("workouts", false, fits(WorkoutRow.self, keys: workoutKeys)),
  ("sets", false, fits(SetRow.self)),
  ("programs", false, fits(ProgramRow.self)),
  ("programSessions", false, fits(ProgramSessionRow.self)),
  ("programSlots", false, fits(ProgramSlotRow.self)),
  ("activeProgram", true, fits(ActiveProgramRow.self)),
  ("target", true, fits(TargetRow.self)),
  ("profile", true, fits(ProfileRow.self)),
]

/// Whether a row's fields hold the forms the schema checks beyond their JSON type, as Zod checks
/// them, so a field that gives no change is refused here as there: every time written, as UTC
/// with a `Z`; every day a real one; every id a uuid; every word of a list, one of its words (a word this version reads as `unknown`
/// is no word of a file's).
private func isFormatted(_ kind: String, _ value: JSONValue) -> Bool {
  guard case .object(let row) = value else { return false }
  let times = row.allSatisfy { key, field in
    guard key == "at" || key.hasSuffix("At") else { return true }
    switch field {
    case .null: return true
    case .string(let time): return isSchemaTime(time)
    default: return false
    }
  }
  let words = (rowWords[kind] ?? [:]).allSatisfy { key, list in
    switch row[key] {
    case .string(let word)?: return list.contains(word)
    case .null?: return list.contains(nil)
    default: return true
    }
  }
  let forms = row.allSatisfy { key, field in
    guard case .string(let text) = field else { return true }
    if key == "date" { return matches(text, schemaDay) }
    if rowIds.contains(key) { return isSchemaId(text) }
    return true
  }
  var schedule = true
  if kind == "programs", case .object(let s)? = row["schedule"],
    case .string(let mode)? = s["mode"]
  {
    schedule = ["rotation", "fixed"].contains(mode)
  }
  return times && words && forms && schedule
}

/// A row's keys that hold an id.
private let rowIds: Set<String> = ["id", "supplementId", "workoutId", "sessionId", "programId"]

/// An id as Zod's `uuid` takes it: in either case, or the nil and max uuids.
func isSchemaId(_ text: String) -> Bool {
  matches(
    text,
    "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}"
      + "|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff")
}

/// The lists the schema closes, by row kind and key; nil: the key may be null.
private let rowWords: [String: [String: [String?]]] = [
  "profile": ["formula": [nil, "female", "male"]],
  "supplements": ["kind": ["creatine", "other"]],
  "annotations": ["type": ["deload", "diet_break", "note"]],
  "activities": [
    "type": Bounds.activityKinds, "cardioType": [nil] + Bounds.cardioTypes,
    "climbStyle": [nil] + Bounds.climbStyles, "climbColor": [nil] + Bounds.climbColors,
  ],
  "programSlots": ["measure": [nil, "seconds"], "rule": [nil, "no_climbing"]],
]

/// A day as Zod's `iso.date` takes it: a real calendar day, years 0000 to 9999.
private let schemaDay =
  #"(?:(?:\d\d[2468][048]|\d\d[13579][26]|\d\d0[48]|[02468][048]00|[13579][26]00)-02-29|\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\d|30)|(?:02)-(?:0[1-9]|1\d|2[0-8])))"#

private func matches(_ text: String, _ pattern: String) -> Bool {
  text.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
}

/// A time as Zod's `iso.datetime` takes it: seconds, any fraction, UTC with a `Z`.
func isSchemaTime(_ text: String) -> Bool {
  matches(text, schemaDay + #"T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d(?:\.\d+)?Z"#)
    && Instant.milliseconds(text) != nil
}

/// A session's keys the schema requires; its program session and that session's name may be absent.
private let workoutKeys = [
  "id", "sessionCode", "plan", "planAt", "startedAt", "startedAtAt", "endedAt", "endedAtAt",
  "note", "noteAt", "exerciseNotes", "exerciseNotesAt", "removed", "removedAt",
]

/// Whether a value is a row of its kind: an object holding every key the schema requires (a
/// nullable one written as null, never left out, as the schema wants it), read as its row type.
private func fits<Row: Decodable & ExportedRow>(_ type: Row.Type) -> @Sendable (JSONValue) -> Bool {
  fits(type, keys: Row.exportKeys)
}

private func fits<Row: Decodable>(_ type: Row.Type, keys: [String]) -> @Sendable (JSONValue) -> Bool
{
  { value in
    guard case .object(let object) = value, keys.allSatisfy({ object[$0] != nil }) else {
      return false
    }
    return (try? JSONDecoder().decode(Row.self, from: JSONEncoder().encode(value))) != nil
  }
}

/// A row whose whole number's field holds a fraction, as this app's type reads it: each such
/// field the type takes only whole is cut to its whole part, every other number kept. Where the
/// row does not read with every fraction cut, it is left as it is.
private func whole(_ value: JSONValue, _ fits: (JSONValue) -> Bool) -> JSONValue {
  guard case .object(let row) = value, !fits(value) else { return value }
  let fractions = row.compactMap { key, field -> String? in
    if case .number(let n) = field, Int(exactly: n) == nil { key } else { nil }
  }
  guard !fractions.isEmpty else { return value }
  var cut = row
  for key in fractions {
    if case .number(let n)? = row[key] {
      cut[key] = .number(n.isFinite && abs(n) < 1e15 ? n.rounded(.towardZero) : 0)
    }
  }
  guard fits(.object(cut)) else { return value }
  var out = cut
  for key in fractions {
    var probe = cut
    probe[key] = row[key]
    if fits(.object(probe)) { out[key] = row[key] }
  }
  return .object(out)
}

extension ExportFile {
  /// Reads a chosen file as the web's `readExportFile` does, and refuses what it refuses: a Belay
  /// export, of a version this app reads, its envelope and every row in their shape, written no
  /// later than now, then every change it gives taken by the contract.
  public static func read(_ data: Data, timeZone: TimeZone = .current, now: Date = Date())
    -> ExportRead
  {
    // The decoder is lenient where the schema is not: each rule is checked here before it reads.
    guard let value = try? JSONDecoder().decode(JSONValue.self, from: data),
      case .object(let top) = value, top["format"] == .string(currentFormat),
      case .number(let version)? = top["version"], version == version.rounded(), version >= 1
    else { return .notBelay }
    if version > Double(currentVersion) { return .laterVersion }
    guard isEnvelope(top), case .object(let rows)? = top["rows"] else { return .notBelay }
    // The rows as this app's types read them: the schema takes any number where a type here wants
    // a whole one, and the contract refuses the fraction only in a change it gives.
    var readable = rows
    for kind in rowKinds {
      switch rows[kind.name] {
      case .array(let list)? where !kind.single:
        readable[kind.name] = .array(list.map { whole($0, kind.fits) })
      case let value? where kind.single: readable[kind.name] = whole(value, kind.fits)
      default: break
      }
    }
    for kind in rowKinds {
      let value = readable[kind.name] ?? .null
      let fitting: Bool
      switch value {
      case .array(let list) where !kind.single:
        if let row = list.first(where: { !kind.fits($0) || !isFormatted(kind.name, $0) }) {
          return .refused(kind: kind.name, date: dayOf(rows, row, timeZone))
        }
        fitting = true
      case .null: fitting = kind.single && rows[kind.name] != nil
      default: fitting = kind.single && kind.fits(value) && isFormatted(kind.name, value)
      }
      if !fitting { return .refused(kind: kind.name, date: dayOf(rows, value, timeZone)) }
    }
    if let efforts = rows["efforts"] {
      guard case .array(let list) = efforts else {
        return .refused(kind: "efforts", date: dayOf(rows, efforts, timeZone))
      }
      if let row = list.first(where: { !isEffort($0) }) {
        return .refused(kind: "efforts", date: dayOf(rows, row, timeZone))
      }
    }
    var readTop = top
    readTop["rows"] = .object(readable)
    guard let readData = try? JSONEncoder().encode(JSONValue.object(readTop)),
      let file = try? JSONDecoder().decode(ExportFile.self, from: readData),
      let exportedAt = Instant.date(file.exportedAt),
      // Written later than now: no export of this app's, and its times would outrun every edit.
      exportedAt.timeIntervalSince(now) * 1000 <= Double(Bounds.clockSlackMs)
    else { return .notBelay }
    for kind in rowKinds {
      let value = rows[kind.name] ?? .null
      let each: [JSONValue] =
        if case .array(let list) = value { list } else if value == .null { [] } else { [value] }
      for row in each {
        var one = Object()
        for other in rowKinds { one[other.name] = other.single ? .null : .array([]) }
        one[kind.name] = kind.single ? row : .array([row])
        let changes = try? decoded(changeObjects(one, exportedAt: file.exportedAt))
        guard let changes, changes.allSatisfy(isImportable) else {
          return .refused(kind: kind.name, date: dayOf(rows, row, timeZone))
        }
      }
    }
    return .file(file)
  }

  private static func isEnvelope(_ top: Object) -> Bool {
    guard case .string(let exportedAt)? = top["exportedAt"], Instant.isCanonical(exportedAt),
      case .object(let app)? = top["app"], case .string(let platform)? = app["platform"],
      ["ios", "android", "web"].contains(platform), case .string? = app["version"],
      case .object(let source)? = top["source"], let lastSync = top["lastSync"]
    else { return false }
    switch lastSync {
    case .null: break
    case .string(let time) where Instant.isCanonical(time): break
    default: return false
    }
    switch (source["kind"], source["origin"], source["account"], source["id"]) {
    case (.string("instance"), .string?, .string(let account)?, _): return isSchemaId(account)
    case (.string("local"), _, _, .string(let id)?): return isSchemaId(id)
    default: return false
    }
  }

  private static func isEffort(_ value: JSONValue) -> Bool {
    guard case .object(let o) = value, case .string(let id)? = o["workoutId"], isSchemaId(id)
    else {
      return false
    }
    switch o["floor"] {
    case .null?, .number?: return true
    default: return false
    }
  }

  /// The day a row belongs to, as the person reads it: its own, or its session's for a set.
  private static func dayOf(_ rows: Object, _ row: JSONValue, _ timeZone: TimeZone) -> String? {
    guard case .object(let r) = row else { return nil }
    if case .string(let date)? = r["date"] { return date }
    if case .string(let start)? = r["startedAt"] { return dayIn(start, timeZone) }
    guard case .array(let workouts)? = rows["workouts"], let workoutId = r["workoutId"] else {
      return nil
    }
    for case .object(let w) in workouts where w["id"] == workoutId {
      if case .string(let start)? = w["startedAt"] { return dayIn(start, timeZone) }
      return nil
    }
    return nil
  }

  /// A time read as `Date.parse` reads it: a year, a month or a day alone is that day's start in
  /// UTC.
  private static func dayIn(_ time: String, _ timeZone: TimeZone) -> String? {
    let start =
      matches(time, #"\d{4}"#)
      ? "-01-01" : matches(time, #"\d{4}-\d\d"#) ? "-01" : ""
    let day = start.isEmpty && !matches(time, #"\d{4}-\d\d-\d\d"#) ? time : time + start + "T00:00Z"
    return Instant.date(day).map { toISODate($0, timeZone: timeZone) }
  }
}

/// Whether the contract takes a change from a file. No day is checked against this device's
/// date: a file read in another time zone, or before midnight there, still lands whole.
func isImportable(_ change: Change) -> Bool {
  isValid(change, now: .distantFuture, timeZone: .gmt)
}

/// The changes that rebuild these rows through the one merge, as the web's `changesFromRows`
/// builds them: each written field with its own time, each creation once, parents before children.
/// A program's, a session's or a slot's creation takes `exportedAt`, never compared: the merge
/// writes a creation only where the row is absent. A time later than the file comes from a clock
/// ahead and is taken back to the file's: kept, it would win over every edit after the import.
public func changesFromRows(_ rows: ExportFile.Rows, exportedAt: String) throws -> [Change] {
  let objects = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(rows))
  guard case .object(let one) = objects else { return [] }
  return try decoded(changeObjects(one, exportedAt: exportedAt))
}

private func decoded(_ objects: [Object]) throws -> [Change] {
  try objects.map {
    try JSONDecoder().decode(Change.self, from: JSONEncoder().encode(JSONValue.object($0)))
  }
}

// Built as JSON, key for key as the web builds it, then read by the contract's own decoding.
private func changeObjects(_ rows: Object, exportedAt: String) -> [Object] {
  var out: [Object] = []
  func list(_ kind: String) -> [Object] {
    guard case .array(let list)? = rows[kind] else { return [] }
    return list.compactMap { if case .object(let o) = $0 { o } else { nil } }
  }
  func single(_ kind: String) -> Object? {
    if case .object(let o)? = rows[kind] { o } else { nil }
  }
  func field(_ at: JSONValue?, _ make: (JSONValue) -> Object) {
    if let at, at != .null { out.append(make(at)) }
  }
  func v(_ r: Object, _ key: String) -> JSONValue { r[key] ?? .null }
  let s = JSONValue.string

  for r in list("weights") {
    out.append([
      "kind": s("weight"), "date": v(r, "date"), "weightKg": v(r, "weightKg"), "at": v(r, "at"),
    ])
  }
  for r in list("measures") {
    for (name, value, time) in [
      ("waist", "waistCm", "waistAt"), ("neck", "neckCm", "neckAt"), ("hip", "hipCm", "hipAt"),
    ] {
      field(r[time]) {
        [
          "kind": s("measure"), "date": v(r, "date"), "field": s(name), "value": v(r, value),
          "at": $0,
        ]
      }
    }
  }
  for r in list("intake") {
    for (name, value, time) in [("kcal", "kcal", "kcalAt"), ("protein", "proteinG", "proteinAt")] {
      field(r[time]) {
        [
          "kind": s("intake"), "date": v(r, "date"), "field": s(name), "value": v(r, value),
          "at": $0,
        ]
      }
    }
  }
  if let t = single("target") {
    field(t["at"]) {
      ["kind": s("target"), "minPct": v(t, "minPct"), "maxPct": v(t, "maxPct"), "at": $0]
    }
  }
  if let p = single("profile") {
    for (name, value, time) in [
      ("formula", "formula", "formulaAt"), ("birthYear", "birthYear", "birthYearAt"),
      ("height", "heightCm", "heightAt"),
    ] {
      field(p[time]) { ["kind": s("profile"), "field": s(name), "value": v(p, value), "at": $0] }
    }
  }
  for r in list("supplements") {
    var named: Object = [
      "kind": s("supplement"), "id": v(r, "id"), "field": s("name"), "value": v(r, "name"),
      "at": v(r, "nameAt"),
    ]
    // The kind travels only where the name would decide otherwise.
    let creatine = r["kind"] == s("creatine")
    if case .string(let name)? = r["name"], creatine != isCreatineName(name) {
      named["creatine"] = .bool(creatine)
    }
    out.append(named)
    field(r["removedAt"]) {
      [
        "kind": s("supplement"), "id": v(r, "id"), "field": s("removed"), "value": v(r, "removed"),
        "at": $0,
      ]
    }
  }
  for r in list("supplementLogs") {
    out.append([
      "kind": s("supplementLog"), "supplementId": v(r, "supplementId"), "date": v(r, "date"),
      "taken": v(r, "taken"), "at": v(r, "at"),
    ])
  }
  for r in list("annotations") {
    out.append([
      "kind": s("annotation"), "id": v(r, "id"), "field": s("fields"), "date": v(r, "date"),
      "type": v(r, "type"), "label": v(r, "label"), "at": v(r, "fieldsAt"),
    ])
    field(r["removedAt"]) {
      [
        "kind": s("annotation"), "id": v(r, "id"), "field": s("removed"), "value": v(r, "removed"),
        "at": $0,
      ]
    }
  }
  for r in list("steps") {
    field(r["stepsAt"]) {
      ["kind": s("steps"), "date": v(r, "date"), "value": v(r, "steps"), "at": $0]
    }
  }
  for r in list("activities") {
    var fields: Object = [
      "kind": s("activity"), "id": v(r, "id"), "field": s("fields"), "at": v(r, "fieldsAt"),
    ]
    for key in [
      "date", "type", "durationMin", "cardioType", "climbStyle", "climbRuns", "climbGrade",
      "climbColor",
    ] { fields[key] = v(r, key) }
    out.append(fields)
    field(r["removedAt"]) {
      [
        "kind": s("activity"), "id": v(r, "id"), "field": s("removed"), "value": v(r, "removed"),
        "at": $0,
      ]
    }
  }

  // Programs before their sessions, sessions before their slots and the sessions done.
  let created = s(exportedAt)
  for r in list("programs") {
    let id = v(r, "id")
    out.append([
      "kind": s("program"), "id": id, "field": s("create"), "name": v(r, "name"),
      "schedule": v(r, "schedule"), "at": created,
    ])
    field(r["nameAt"]) {
      ["kind": s("program"), "id": id, "field": s("name"), "value": v(r, "name"), "at": $0]
    }
    field(r["scheduleAt"]) {
      ["kind": s("program"), "id": id, "field": s("schedule"), "value": v(r, "schedule"), "at": $0]
    }
    field(r["removedAt"]) {
      ["kind": s("program"), "id": id, "field": s("removed"), "value": v(r, "removed"), "at": $0]
    }
  }
  if let a = single("activeProgram") {
    field(a["at"]) { ["kind": s("activeProgram"), "programId": v(a, "programId"), "at": $0] }
  }
  for r in list("programSessions") {
    let id = v(r, "id")
    out.append([
      "kind": s("programSession"), "id": id, "field": s("create"), "name": v(r, "name"),
      "programId": v(r, "programId"), "position": v(r, "position"), "at": created,
    ])
    field(r["nameAt"]) {
      ["kind": s("programSession"), "id": id, "field": s("name"), "value": v(r, "name"), "at": $0]
    }
    field(r["placeAt"]) {
      [
        "kind": s("programSession"), "id": id, "field": s("place"), "programId": v(r, "programId"),
        "position": v(r, "position"), "at": $0,
      ]
    }
    field(r["removedAt"]) {
      [
        "kind": s("programSession"), "id": id, "field": s("removed"), "value": v(r, "removed"),
        "at": $0,
      ]
    }
  }
  for r in list("programSlots") {
    let id = v(r, "id")
    let measure = v(r, "measure")
    var create: Object = ["kind": s("programSlot"), "id": id, "field": s("create"), "at": created]
    for key in [
      "sessionId", "position", "rule", "exerciseId", "sets", "repRange", "rirTarget", "restSec",
      "warmupSets", "isMain", "groupKey",
    ] { create[key] = v(r, key) }
    // Any measure written travels, so the contract checks it.
    if measure != .null { create["measure"] = measure }
    out.append(create)
    func slot(_ name: String, _ time: String, _ rest: Object) {
      field(r[time]) {
        ["kind": s("programSlot"), "id": id, "field": s(name), "at": $0].merging(rest) { a, _ in a }
      }
    }
    slot("position", "positionAt", ["value": v(r, "position")])
    slot(
      "exercise", "exerciseAt",
      [
        "exerciseId": v(r, "exerciseId"), "measure": measure, "repRange": v(r, "repRange"),
        "warmupSets": v(r, "warmupSets"),
      ])
    slot("reps", "repsAt", ["value": v(r, "repRange"), "measure": measure])
    slot("sets", "setsAt", ["value": v(r, "sets")])
    slot("rir", "rirAt", ["value": v(r, "rirTarget")])
    slot("rest", "restAt", ["value": v(r, "restSec")])
    slot("warmups", "warmupsAt", ["value": v(r, "warmupSets"), "measure": measure])
    slot("main", "mainAt", ["value": v(r, "isMain")])
    slot("group", "groupAt", ["value": v(r, "groupKey")])
    slot("rule", "ruleAt", ["value": v(r, "rule")])
    slot("removed", "removedAt", ["value": v(r, "removed")])
  }

  for r in list("workouts") {
    let id = v(r, "id")
    var start: Object = [
      "kind": s("workout"), "id": id, "field": s("start"), "sessionCode": v(r, "sessionCode"),
      "plan": v(r, "plan"), "startedAt": v(r, "startedAt"), "at": v(r, "startedAt"),
    ]
    // Absent from an older file: left out, as the web leaves it out.
    if let sessionId = r["sessionId"] { start["sessionId"] = sessionId }
    if let sessionName = r["sessionName"] { start["sessionName"] = sessionName }
    out.append(start)
    for (name, value, time) in [
      ("plan", "plan", "planAt"), ("startedAt", "startedAt", "startedAtAt"),
      ("ended", "endedAt", "endedAtAt"), ("note", "note", "noteAt"),
      ("effort", "effort", "effortAt"),
      ("exerciseNotes", "exerciseNotes", "exerciseNotesAt"), ("removed", "removed", "removedAt"),
    ] {
      field(r[time]) {
        ["kind": s("workout"), "id": id, "field": s(name), "value": v(r, value), "at": $0]
      }
    }
  }
  // A file from before the effort was a session's field lists its efforts apart: each floor of an
  // ended session in the file whose row holds no effort time of its own is that session's effort,
  // dated at its end. A row's own effort is never replaced, an open session has no end to date by,
  // and no floor, or one off the scale, is no effort. A session is named in any case, and of two
  // rows holding it, the last is read.
  var sessions: [String: Object] = [:]
  for r in list("workouts") {
    guard case .string(let id)? = r["id"] else { continue }
    sessions[id.lowercased()] = r
  }
  for e in list("efforts") {
    guard case .string(let id)? = e["workoutId"], case .number(let floor)? = e["floor"],
      SessionEffort.floors.contains(Int(exactly: floor) ?? 0), let r = sessions[id.lowercased()],
      let end = r["endedAt"], end != .null, (r["effortAt"] ?? .null) == .null
    else { continue }
    out.append([
      "kind": s("workout"), "id": v(r, "id"), "field": s("effort"), "value": .number(floor),
      "at": end,
    ])
  }
  for r in list("sets") {
    let keys: Object = ["kind": s("set"), "id": v(r, "id"), "workoutId": v(r, "workoutId")]
    let values: Object = [
      "weightKg": v(r, "weightKg"), "reps": v(r, "reps"), "seconds": v(r, "seconds"),
      "rir": v(r, "rir"),
    ]
    var create = keys.merging(values) { a, _ in a }
    create["field"] = s("create")
    for key in ["slotIndex", "position", "exerciseId", "warmup", "doneAt"] {
      create[key] = v(r, key)
    }
    create["at"] = v(r, "fieldsAt")
    out.append(create)
    // A creation is written once: where the set exists, its values come by their own change.
    out.append(
      keys.merging(values) { a, _ in a }.merging(["field": s("values"), "at": v(r, "fieldsAt")]) {
        a, _ in a
      })
    field(r["removedAt"]) {
      keys.merging(["field": s("removed"), "value": v(r, "removed"), "at": $0]) { a, _ in a }
    }
  }
  return out.map { change in
    // Only a time that reads is taken back: any other is refused by the contract after this.
    guard case .string(let at)? = change["at"], isSchemaTime(at), at > exportedAt else {
      return change
    }
    return change.merging(["at": created]) { _, new in new }
  }
}

/// What an import wrote, or with a dry run would write: the changes written, those the merge
/// refuses (a rep range or warm-ups for another measure than the slot's), the entries as the
/// queue counts them (a session with its sets is one, an effort alone none), and the sessions it
/// gives a floor to.
public struct Imported: Sendable, Equatable {
  public var written = 0
  public var refused = 0
  public var entries = 0
  public var efforts = 0
}

private struct DryRun: Error {}

extension AccountStore {
  /// A read file, written whole or not at all.
  public func importFile(
    _ file: ExportFile, dry: Bool = false, merged: ((Database) throws -> Void)? = nil
  ) throws -> Imported {
    try importChanges(
      changesFromRows(file.rows, exportedAt: file.exportedAt), dry: dry, merged: merged)
  }

  /// An import or an attach: changes that carry their own times. In one write, all or none; each
  /// goes through the same merge as a local write, but only where it is later than what this store
  /// holds, so an older file never replaces a later value and a second import queues nothing. A
  /// start keeps the name it was saved with; an effort is a session's field like any other. With
  /// `dry`, nothing is kept: the preview's counts. `merged`
  /// reads the store as the merge left it, before a dry run rolls it back.
  public func importChanges(
    _ changes: [Change], dry: Bool = false,
    merged: ((Database) throws -> Void)? = nil
  ) throws -> Imported {
    try Self.checkImport(changes)
    var counts = Imported()
    do {
      try writer.write { db in
        var batch = Set<String>()
        var entries = Set<String>()
        for change in changes {
          guard isNewer(change.at, try Self.localAt(db, change)) else { continue }
          switch change {
          case .program, .programSession, .programSlot:
            let outcome = try Self.applyProgram(db, change, batch: &batch)
            if outcome == .refused { counts.refused += 1 }
            if outcome != .written { continue }
          default: try Self.applyLocal(db, change, batch: &batch)
          }
          try Rows.enqueue(db, change)
          counts.written += 1
          // A floor written counts as an effort, a clear as none; an effort alone is no entry.
          if case .workout(let w) = change, case .effort(let floor) = w.edit {
            if floor != nil { counts.efforts += 1 }
            continue
          }
          entries.insert(change.entry)
        }
        counts.entries = entries.count
        try merged?(db)
        if dry { throw DryRun() }
      }
    } catch is DryRun {}
    return counts
  }
}

extension Change {
  /// The thing an entry is about, as a person counts entries: one weigh-in per day however many
  /// corrections, one box per supplement and day, one profile, one session with its sets.
  var entry: String {
    switch self {
    case .weight(let c): "weight|\(c.date)"
    case .measure(let c): "measure|\(c.date)"
    case .intake(let c): "intake|\(c.date)"
    case .target: "target"
    case .profile: "profile"
    case .supplement(let c): "supplement|\(c.id)"
    case .annotation(let c): "annotation|\(c.id)"
    case .activity(let c): "activity|\(c.id)"
    case .steps(let c): "steps|\(c.date)"
    case .supplementLog(let c): "supplementLog|\(c.supplementId)|\(c.date)"
    case .workout(let c): "workout|\(c.id)"
    case .set(let c): "workout|\(c.workoutId)"
    case .activeProgram: "activeProgram"
    case .program(let c): "program|\(c.id)"
    case .programSession(let c): "programSession|\(c.id)"
    case .programSlot(let c): "programSlot|\(c.id)"
    }
  }
}
