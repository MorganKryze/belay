/// A row the export writes whole: every key the shared schema gives its kind, so a field this
/// phone left unwritten is written as null rather than left out.
protocol ExportedRow: Encodable {
  static var exportKeys: [String] { get }
}

extension WeightRow: ExportedRow { static let exportKeys = ["date", "weightKg", "at"] }
extension MeasureRow: ExportedRow {
  static let exportKeys = ["date", "waistCm", "waistAt", "neckCm", "neckAt", "hipCm", "hipAt"]
}
extension IntakeRow: ExportedRow {
  static let exportKeys = ["date", "kcal", "kcalAt", "proteinG", "proteinAt"]
}
extension SupplementRow: ExportedRow {
  static let exportKeys = ["id", "name", "nameAt", "kind", "removed", "removedAt"]
}
extension SupplementLogRow: ExportedRow { static let exportKeys = ["supplementId", "date", "taken", "at"] }
extension AnnotationRow: ExportedRow {
  static let exportKeys = ["id", "date", "type", "label", "fieldsAt", "removed", "removedAt"]
}
extension StepsRow: ExportedRow { static let exportKeys = ["date", "steps", "stepsAt"] }
extension ActivityRow: ExportedRow {
  static let exportKeys = [
    "id", "date", "type", "durationMin", "cardioType", "climbStyle", "climbRuns", "climbGrade",
    "climbColor", "fieldsAt", "removed", "removedAt",
  ]
}
extension SetRow: ExportedRow {
  static let exportKeys = [
    "id", "workoutId", "slotIndex", "position", "exerciseId", "warmup", "weightKg", "reps",
    "seconds", "rir", "doneAt", "fieldsAt", "removed", "removedAt",
  ]
}
extension ProgramRow: ExportedRow {
  static let exportKeys = ["id", "name", "nameAt", "schedule", "scheduleAt", "removed", "removedAt"]
}
extension ProgramSessionRow: ExportedRow {
  static let exportKeys = [
    "id", "name", "nameAt", "programId", "position", "placeAt", "removed", "removedAt",
  ]
}
extension ProgramSlotRow: ExportedRow {
  static let exportKeys = [
    "id", "sessionId", "position", "positionAt", "exerciseId", "measure", "exerciseAt", "repRange",
    "repsAt", "sets", "setsAt", "rirTarget", "rirAt", "restSec", "restAt", "warmupSets",
    "warmupsAt", "isMain", "mainAt", "groupKey", "groupAt", "rule", "ruleAt", "removed", "removedAt",
  ]
}
extension ActiveProgramRow: ExportedRow { static let exportKeys = ["programId", "at"] }
extension TargetRow: ExportedRow { static let exportKeys = ["minPct", "maxPct", "at"] }
extension ProfileRow: ExportedRow {
  static let exportKeys = ["formula", "formulaAt", "birthYear", "birthYearAt", "heightCm", "heightAt"]
}

/// The row's keys are not the ones its kind declares: a field was added to one and not the other.
struct ExportKeysMismatch: Error {
  let keys: [String]
}
