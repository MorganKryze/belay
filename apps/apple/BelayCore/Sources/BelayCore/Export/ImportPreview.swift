import Foundation
import GRDB

/// What a file holds, as a person counts it, the web's `countsOf`: tombstones left out, a removed
/// session taking its sets with it, a day counted where it holds a value.
public struct ImportCounts: Sendable, Equatable {
  public var sessions = 0
  public var sets = 0
  public var activities = 0
  public var weighIns = 0
  public var measures = 0
  public var intake = 0
  public var steps = 0
  public var supplements = 0
  public var programs = 0

  public init() {}

  public init(_ rows: ExportFile.Rows) {
    let gone = Set(rows.workouts.filter(\.removed).map(\.id))
    sessions = rows.workouts.count { !$0.removed }
    sets = rows.sets.count { !$0.removed && !gone.contains($0.workoutId) }
    activities = rows.activities.count { !$0.removed }
    weighIns = rows.weights.count { $0.weightKg != nil }
    measures = rows.measures.count { $0.waistCm != nil || $0.neckCm != nil || $0.hipCm != nil }
    intake = rows.intake.count { $0.kcal != nil || $0.proteinG != nil }
    steps = rows.steps.count { $0.steps != nil }
    supplements = rows.supplements.count { !$0.removed }
    programs = rows.programs.count { !$0.removed }
  }
}

/// A value both sides hold with other contents: the import keeps the later of the two.
public struct ImportOverlap: Sendable, Equatable {
  /// The row kind, as the file names it (`weights`, `workouts`…).
  public var kind: String
  /// The row's id, its day, or its supplement and day.
  public var key: String
  public var field: String
  /// The file's value is the later one and replaces this phone's; otherwise this phone's stays.
  public var keepsFile: Bool

  /// The key when it is a day (`YYYY-MM-DD`) and nothing else: an id is never named as a date.
  public var day: String? {
    key.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) == nil ? nil : key
  }
}

/// Everything the import screen shows before anything is written.
public struct ImportPreview: Sendable, Equatable {
  public var counts: ImportCounts
  /// Of the file's rows, those this phone already holds, counted the same way.
  public var held: ImportCounts
  public var overlap: [ImportOverlap]
  /// Another account of this same instance wrote the file.
  public var otherAccount: Bool
  /// What the import would write, refuse and fill, from a run that keeps nothing.
  public var imported: Imported
}

extension ImportPreview {
  /// The import would write something: an entry, an effort, or a value such as an effort cleared.
  public var importable: Bool { imported.written > 0 }
  /// The file holds entries, this phone already has all of them, and none is refused.
  public var nothingNew: Bool {
    imported.written == 0 && imported.refused == 0 && counts != ImportCounts()
  }
}

extension AccountStore {
  /// The web's `previewImport`: the import run and rolled back, then the file compared with what
  /// this store holds. `here` is where this phone's own export would say it comes from.
  public func previewImport(_ file: ExportFile, here: ExportFile.Source?) throws -> ImportPreview {
    var after: ExportFile.Rows?
    let imported = try importFile(file, dry: true) { after = try Self.exportRows($0) }
    let current = try writer.read(Self.exportRows)
    var other = false
    if case .instance(let origin, let account) = file.source,
      case .instance(let hereOrigin, let hereAccount) = here
    {
      other = origin == hereOrigin && account != hereAccount
    }
    return ImportPreview(
      counts: ImportCounts(file.rows), held: ImportCounts(Self.present(in: current, file.rows)),
      overlap: try Self.overlap(current, file.rows, after: after ?? current), otherAccount: other, imported: imported)
  }

  /// The file's rows whose key this store already holds, whatever their contents.
  static func present(in here: ExportFile.Rows, _ file: ExportFile.Rows) -> ExportFile.Rows {
    var out = file
    func held<R>(_ mine: [R], _ theirs: [R], _ key: (R) -> String) -> [R] {
      let keys = Set(mine.map(key))
      return theirs.filter { keys.contains(key($0)) }
    }
    out.workouts = held(here.workouts, file.workouts, \.id)
    out.sets = held(here.sets, file.sets, \.id)
    out.activities = held(here.activities, file.activities, \.id)
    out.weights = held(here.weights, file.weights, \.date)
    out.measures = held(here.measures, file.measures, \.date)
    out.intake = held(here.intake, file.intake, \.date)
    out.steps = held(here.steps, file.steps, \.date)
    out.supplements = held(here.supplements, file.supplements, \.id)
    out.programs = held(here.programs, file.programs, \.id)
    return out
  }

  /// The web's `overlapCount`: per kind and key, each value field whose contents differ, a field
  /// written under no time (null) left out, write times never counted as values. Which side is
  /// kept is read from `after`, the store as the import's merge leaves it, so a value the merge
  /// refuses however recent (a slot's range for another measure) says this phone's stays.
  static func overlap(
    _ here: ExportFile.Rows, _ file: ExportFile.Rows, after: ExportFile.Rows
  ) throws -> [ImportOverlap] {
    let mine = try Self.object(here)
    let theirs = try Self.object(file)
    let merged = try Self.object(after)
    var values: [ImportOverlap] = []
    for kind in ExportFile.Rows.kindOrder {
      let ours = Dictionary(
        Self.list(mine[kind]).map { (Self.key(kind, $0), $0) }, uniquingKeysWith: { a, _ in a })
      let kept = Dictionary(
        Self.list(merged[kind]).map { (Self.key(kind, $0), $0) }, uniquingKeysWith: { a, _ in a })
      for row in Self.list(theirs[kind]) {
        let key = Self.key(kind, row)
        guard let held = ours[key] else { continue }
        for field in Set(held.keys).union(row.keys).sorted() where !Self.isTime(field) {
          // A time the file holds as null, or lacks while this side has one, means the file never
          // wrote the value: a row from before the field existed.
          let time = Self.timeKey(row, field) ?? Self.timeKey(held, field)
          if let time, row[time] == nil || row[time] is NSNull { continue }
          if try Self.canonical(held[field]) != Self.canonical(row[field]) {
            let keepsFile = try Self.canonical(kept[key]?[field]) == Self.canonical(row[field])
            values.append(ImportOverlap(kind: kind, key: key, field: field, keepsFile: keepsFile))
          }
        }
      }
    }
    return values
  }

  private static func object(_ rows: ExportFile.Rows) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows)) as? [String: Any] ?? [:]
  }

  private static func list(_ value: Any?) -> [[String: Any]] {
    if let list = value as? [[String: Any]] { return list }
    if let one = value as? [String: Any] { return [one] }
    return []
  }

  private static func key(_ kind: String, _ row: [String: Any]) -> String {
    if kind == "supplementLogs" {
      return "\(row["supplementId"] as? String ?? "")/\(row["date"] as? String ?? "")"
    }
    return row["id"] as? String ?? row["date"] as? String ?? ""
  }

  private static func isTime(_ field: String) -> Bool {
    field == "at" || (field.hasSuffix("At") && !["startedAt", "endedAt", "doneAt"].contains(field))
  }

  private static let timeOf: [String: String] = [
    "waistCm": "waistAt", "neckCm": "neckAt", "hipCm": "hipAt", "proteinG": "proteinAt",
    "heightCm": "heightAt", "kind": "nameAt", "programId": "placeAt", "exerciseId": "exerciseAt",
    "measure": "exerciseAt", "repRange": "repsAt", "sets": "setsAt", "rirTarget": "rirAt",
    "restSec": "restAt", "warmupSets": "warmupsAt", "isMain": "mainAt", "groupKey": "groupAt",
  ]

  private static func timeKey(_ row: [String: Any], _ field: String) -> String? {
    [
      "\(field)At", timeOf[field], field == "position" ? "placeAt" : nil, "fieldsAt", "at",
    ].compactMap { $0 }.first { row[$0] != nil }
  }

  /// One form per value: keys sorted, absent read as null.
  private static func canonical(_ value: Any?) throws -> Data {
    try JSONSerialization.data(
      withJSONObject: [value ?? NSNull()], options: [.sortedKeys, .fragmentsAllowed])
  }
}

extension ExportFile.Rows {
  /// The row kinds, in the schema's order.
  static let kindOrder = [
    "weights", "measures", "intake", "supplements", "supplementLogs", "annotations", "steps",
    "activities", "workouts", "sets", "programs", "programSessions", "programSlots",
    "activeProgram", "target", "profile",
  ]
}
