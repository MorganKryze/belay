import Foundation
import GRDB

// What the screens and the sync read. Each read has a form on a `Database`, so `observe` can
// follow several of them as one consistent value.

extension AccountStore {
  /// The queue in the order written, the first `limit` entries when given. An entry this build
  /// cannot read, written by a later one after a move back, is left out and left queued as
  /// written: that build sends it once installed again. Sent from here it could make the server
  /// refuse the whole request, and dropped it would be lost.
  public static func outbox(_ db: Database, limit: Int?) throws -> [OutboxEntry] {
    var entries: [OutboxEntry] = []
    let rows = try Row.fetchCursor(db, sql: "SELECT id, bytes FROM outbox ORDER BY id")
    while entries.count < limit ?? .max, let row = try rows.next() {
      let bytes: Data = row["bytes"]
      guard let change = try? ChangeJSON.decode(bytes) else { continue }
      entries.append(OutboxEntry(id: row["id"], bytes: bytes, change: change))
    }
    return entries
  }

  /// Where the pull stands: "0" before the first answer.
  public static func cursor(_ db: Database) throws -> String {
    try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'cursor'") ?? "0"
  }

  /// Every session and set, removed ones included: the shared rules leave those out.
  public static func history(_ db: Database) throws -> History {
    History(
      workouts: try Rows.all(WorkoutRow.self, db, "workouts"),
      sets: try Rows.all(SetRow.self, db, "sets"))
  }

  /// One past session, read from its own rows: opening it does not decode every session kept.
  public static func pastSession(_ db: Database, workoutId: String) throws -> PastSession? {
    guard let workout = try Rows.get(WorkoutRow.self, db, "workouts", id: workoutId) else { return nil }
    let sets = try Data.fetchAll(
      db, sql: "SELECT row FROM sets WHERE json_extract(CAST(row AS TEXT), '$.workoutId') = ? ORDER BY id",
      arguments: [workoutId]
    ).map { try Rows.decode(SetRow.self, $0) }
    let effort = try Self.effort(db, workoutId: workoutId)
    return BelayCore.pastSession(
      History(workouts: [workout], sets: sets), workoutId: workoutId, efforts: effort.map { [$0] } ?? [])
  }

  /// The programs as the screens read them: what this device holds, over the starting rows.
  public static func programs(_ db: Database) throws -> StoredPrograms {
    let pointer = try Rows.single(ActiveProgramRow.self, db, "activeProgram")
    return withSeed(
      activeId: pointer.map { .value($0.programId) } ?? .absent, activeAt: pointer?.at,
      programs: try Rows.all(ProgramRow.self, db, "programs"),
      sessions: try Rows.all(ProgramSessionRow.self, db, "programSessions"),
      slots: try Rows.all(ProgramSlotRow.self, db, "programSlots"))
  }

  /// The activities still in place, by day.
  public static func activities(_ db: Database) throws -> [ActivityRow] {
    try Rows.all(ActivityRow.self, db, "activities").filter { !$0.removed }
      .sorted { ($0.date, $0.id) < ($1.date, $1.id) }
  }

  public static func activeSession(_ db: Database) throws -> ActiveSession? {
    try Rows.single(ActiveSession.self, db, "activeSession")
  }

  /// The refusals the person has not read about yet, in the order they came. One a later build
  /// stored and this one cannot read stays as a trace but is not listed: no screen could say what
  /// it was.
  public static func rejected(_ db: Database) throws -> [RejectedEntry] {
    try Row.fetchAll(db, sql: "SELECT id, bytes, reason FROM rejected ORDER BY id").compactMap {
      row in
      guard let change = try? ChangeJSON.decode(row["bytes"]) else { return nil }
      return RejectedEntry(id: row["id"], change: change, reason: row["reason"])
    }
  }

  /// The body entries as the screens read them: the days weighed, measured or with an intake
  /// value, each by day; every supplement, removed ones too, as their boxes still count; the boxes
  /// ticked; the annotations and the activities still in place, by day; the days with steps.
  public static func body(_ db: Database) throws -> BodyRead {
    BodyRead(
      weights: try BodyRows.all(WeightRow.self, db, "weights").filter { $0.weightKg != nil },
      measures: try BodyRows.all(MeasureRow.self, db, "measures").filter {
        $0.waistCm != nil || $0.neckCm != nil || $0.hipCm != nil
      },
      intake: try BodyRows.all(IntakeRow.self, db, "intake").filter {
        $0.kcal != nil || $0.proteinG != nil
      },
      supplements: try Rows.all(SupplementRow.self, db, "supplements"),
      logs: try Data.fetchAll(
        db, sql: "SELECT row FROM supplementLogs ORDER BY date, supplementId"
      ).map { try Rows.decode(SupplementLogRow.self, $0) }.filter(\.taken),
      annotations: try Rows.all(AnnotationRow.self, db, "annotations").filter { !$0.removed }
        .sorted { ($0.date, $0.id) < ($1.date, $1.id) },
      target: try Rows.single(TargetRow.self, db, "target"),
      profile: try Rows.single(ProfileRow.self, db, "profile"),
      activities: try activities(db),
      steps: try BodyRows.all(StepsRow.self, db, "steps").filter { $0.steps != nil })
  }

  /// When the last complete sync landed: nothing more to pull and nothing left to send.
  public static func lastSync(_ db: Database) throws -> String? {
    try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'lastSync'")
  }

  /// Every record of the store, read now, as an export writes it.
  public func exportRows() throws -> ExportFile.Rows {
    try writer.read(Self.exportRows)
  }

  /// Every record of the store, as an export writes it, removed ones included; no device state.
  public static func exportRows(_ db: Database) throws -> ExportFile.Rows {
    ExportFile.Rows(
      weights: try BodyRows.all(WeightRow.self, db, "weights"),
      measures: try BodyRows.all(MeasureRow.self, db, "measures"),
      intake: try BodyRows.all(IntakeRow.self, db, "intake"),
      supplements: try Rows.all(SupplementRow.self, db, "supplements"),
      supplementLogs: try Data.fetchAll(
        db, sql: "SELECT row FROM supplementLogs ORDER BY date, supplementId"
      ).map { try Rows.decode(SupplementLogRow.self, $0) },
      annotations: try Rows.all(AnnotationRow.self, db, "annotations"),
      steps: try BodyRows.all(StepsRow.self, db, "steps"),
      activities: try Rows.all(ActivityRow.self, db, "activities"),
      workouts: try Rows.all(WorkoutRow.self, db, "workouts"),
      sets: try Rows.all(SetRow.self, db, "sets"),
      programs: try Rows.all(ProgramRow.self, db, "programs"),
      programSessions: try Rows.all(ProgramSessionRow.self, db, "programSessions"),
      programSlots: try Rows.all(ProgramSlotRow.self, db, "programSlots"),
      activeProgram: try Rows.single(ActiveProgramRow.self, db, "activeProgram"),
      target: try Rows.single(TargetRow.self, db, "target"),
      profile: try Rows.single(ProfileRow.self, db, "profile"),
      efforts: try efforts(db).map { ExportFile.Effort(workoutId: $0.workoutId, floor: $0.floor) })
  }

  static func queued(_ db: Database) throws -> Int {
    try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox") ?? 0
  }

  /// What Réglages says before the export, without reading every row.
  public func exportFreshness(local: Bool) throws -> ExportFreshness {
    try writer.read { db in
      ExportFreshness(queued: try Self.queued(db), lastSync: try Self.lastSync(db), local: local)
    }
  }

  /// The file of this store, offline. The rows, the queue and the last sync are read together:
  /// a send in between cannot make a file look complete.
  public func buildExport(
    source: ExportFile.Source, appVersion: String, language: String, now: Date = Date()
  ) throws -> BuiltExport {
    let local = if case .local = source { true } else { false }
    let (rows, freshness) = try writer.read { db in
      (
        try Self.exportRows(db),
        ExportFreshness(queued: try Self.queued(db), lastSync: try Self.lastSync(db), local: local)
      )
    }
    let file = ExportFile(
      format: ExportFile.currentFormat, version: ExportFile.currentVersion,
      exportedAt: ISO8601DateFormatter.withMilliseconds.string(from: now),
      app: ExportFile.App(platform: "ios", version: appVersion), source: source,
      lastSync: local ? nil : freshness.lastSync, rows: rows)
    return BuiltExport(
      name: ExportFile.name(at: now, language: language), data: try file.encoded(),
      behind: freshness.behind, lastSync: file.lastSync)
  }

  public func outbox(limit: Int?) throws -> [OutboxEntry] {
    try writer.read { try Self.outbox($0, limit: limit) }
  }

  public func cursor() throws -> String { try writer.read(Self.cursor) }
  public func history() throws -> History { try writer.read(Self.history) }
  public func pastSession(workoutId: String) throws -> PastSession? {
    try writer.read { try Self.pastSession($0, workoutId: workoutId) }
  }
  public func programs() throws -> StoredPrograms { try writer.read(Self.programs) }
  public func activities() throws -> [ActivityRow] { try writer.read(Self.activities) }
  public func activeSession() throws -> ActiveSession? { try writer.read(Self.activeSession) }
  public func rejected() throws -> [RejectedEntry] { try writer.read(Self.rejected) }
  public func body() throws -> BodyRead { try writer.read(Self.body) }
}
