import Foundation
import Testing

@testable import BelayCore

// The file of « tes données Belay »: the same one the web writes, read and written back equal
// (`pnpm vectors` writes the web's files), built from this phone's store, offline.

struct ExportVectors: Decodable {
  struct Name: Decodable, CustomTestStringConvertible {
    let at: String
    let lang: String
    let name: String
    var testDescription: String { "\(lang) \(at)" }
  }
  let files: [String: JSONValue]
  let names: [Name]
}

private let vectors: ExportVectors = {
  let url = Bundle.module.url(forResource: "export", withExtension: "json", subdirectory: "Vectors")!
  return try! JSONDecoder().decode(ExportVectors.self, from: Data(contentsOf: url))
}()

private func json(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }

@Suite struct ExportTests {
  @Test(arguments: ["full", "opposite", "empty", "legacy"])
  func aFileWrittenByTheWebIsReadAndWrittenBackEqual(name: String) throws {
    let written = try #require(vectors.files[name])
    let file = try JSONDecoder().decode(ExportFile.self, from: JSONEncoder().encode(written))
    #expect(try json(file.encoded()) == written)
  }

  @Test(arguments: vectors.names)
  func theFileIsNamedInPlainWords(_ c: ExportVectors.Name) throws {
    let at = try #require(ISO8601DateFormatter.withMilliseconds.date(from: c.at))
    let paris = try #require(TimeZone(identifier: "Europe/Paris"))
    #expect(ExportFile.name(at: at, language: c.lang, timeZone: paris) == c.name)
  }

  @Test func theStoreIsWrittenWithItsEffortInItsRowAndNoDeviceState() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let w = Fixture.id(1)
    try store.applyServer(
      sent: [], response: Fixture.response(workouts: [Fixture.workoutRow(w, ended: Fixture.time(30))]))
    try store.giveEffort(workoutId: w, floor: 4)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let now = try #require(ISO8601DateFormatter.withMilliseconds.date(from: "2026-11-20T08:00:00.000Z"))
    let built = try store.buildExport(
      source: .local(id: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d99"), appVersion: "1.4.0", language: "fr", now: now)
    let file = try JSONDecoder().decode(ExportFile.self, from: built.data)
    #expect(file.format == "belay-export" && file.version == 1)
    #expect(file.exportedAt == "2026-11-20T08:00:00.000Z")
    #expect(file.app == ExportFile.App(platform: "ios", version: "1.4.0"))
    #expect(file.source == .local(id: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d99"))
    #expect(file.lastSync == nil)
    #expect(file.rows.workouts.map(\.id) == [w])
    #expect(file.rows.workouts.first?.effort == 4)
    #expect(file.rows.efforts == nil, "writes no efforts list")
    #expect(built.name.hasPrefix("Belay \u{2014} tes données \u{2014} "))
    #expect(!built.behind)
    // Every unwritten field is there as null, as the shared schema asks.
    guard case .object(let top) = try json(built.data), case .object(let rows)? = top["rows"],
      case .array(let workouts)? = rows["workouts"], case .object(let row)? = workouts.first
    else { Issue.record("no workout in the file"); return }
    #expect(row["planAt"] == .null && rows["profile"] == .null && top["lastSync"] == .null)
    #expect(rows["efforts"] == nil)
  }

  @Test func aSignedInDeviceIsBehindWhileChangesWaitOrNoSyncLanded() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let instance = ExportFile.Source.instance(origin: "https://belay.example", account: Fixture.id(8))
    #expect(try store.buildExport(source: instance, appVersion: "1", language: "fr").behind)
    try store.applyServer(sent: [], response: Fixture.response())
    let synced = try store.buildExport(source: instance, appVersion: "1", language: "fr")
    #expect(!synced.behind)
    #expect(try JSONDecoder().decode(ExportFile.self, from: synced.data).lastSync != nil)
    let w = Fixture.id(1)
    try store.applyServer(sent: [], response: Fixture.response(workouts: [Fixture.workoutRow(w)]))
    try store.recordChanges([Fixture.note(w, "a", at: 1)], active: .keep)
    #expect(try store.buildExport(source: instance, appVersion: "1", language: "fr").behind)
    #expect(try !store.buildExport(source: .local(id: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d99"), appVersion: "1", language: "fr").behind)
  }

  @Test func theLastSyncIsKeptOnlyWhenNothingIsLeftToPullOrToSend() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    var more = Fixture.response()
    more.hasMore = true
    try store.applyServer(sent: [], response: more)
    #expect(try store.exportFreshness(local: false).lastSync == nil)
    let w = Fixture.id(1)
    try store.applyServer(sent: [], response: Fixture.response(workouts: [Fixture.workoutRow(w)]))
    let first = try store.exportFreshness(local: false).lastSync
    #expect(first != nil)
    try store.recordChanges([Fixture.note(w, "a", at: 1)], active: .keep)
    try store.applyServer(sent: [], response: Fixture.response())
    let waiting = try store.exportFreshness(local: false)
    #expect(waiting.lastSync == first && waiting.queued == 1 && waiting.behind)
  }
}

@Suite struct ExportEncodingTests {
  static let empty = ExportFile.Rows(
    weights: [], measures: [], intake: [], supplements: [], supplementLogs: [], annotations: [],
    steps: [], activities: [], workouts: [], sets: [], programs: [], programSessions: [],
    programSlots: [], activeProgram: nil, target: nil, profile: nil, efforts: nil)

  static func file(_ rows: ExportFile.Rows) -> ExportFile {
    ExportFile(
      format: ExportFile.currentFormat, version: 1, exportedAt: "2026-11-20T08:00:00.000Z",
      app: .init(platform: "ios", version: "1"), source: .local(id: "x"), lastSync: nil, rows: rows)
  }

  @Test func aRowThatCannotBeEncodedFailsTheFileInsteadOfWritingNull() {
    var rows = Self.empty
    rows.weights = [WeightRow(date: "2026-11-20", weightKg: .nan, at: "2026-11-20T08:00:00.000Z")]
    #expect(throws: (any Error).self) { try Self.file(rows).encoded() }
  }

  @Test func everyUnwrittenFieldOfARowIsWrittenAsNull() throws {
    var rows = Self.empty
    rows.measures = [MeasureRow(date: "2026-11-20", waistCm: 80, waistAt: nil, neckCm: nil, neckAt: nil, hipCm: nil, hipAt: nil)]
    guard case .object(let top) = try json(Self.file(rows).encoded()), case .object(let r)? = top["rows"],
      case .array(let measures)? = r["measures"], case .object(let m)? = measures.first
    else { Issue.record("no measure"); return }
    #expect(Set(m.keys) == ["date", "waistCm", "waistAt", "neckCm", "neckAt", "hipCm", "hipAt"])
    #expect(m["neckCm"] == .null && m["hipAt"] == .null)
  }
}

/// Every kind of row, tombstones included, goes from the store into the file as it was written;
/// the file this phone builds is kept as `export-ios.json`, which `pnpm vectors:check` reads back
/// with the web's reader. `BELAY_WRITE_VECTORS=1 swift test` writes it again.
@Suite struct ExportStoreTests {
  static func sorted<Row: Encodable>(_ rows: [Row]) throws -> [String] {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.sorted()
  }

  @Test func everyKindOfRowIsWrittenToTheFileAsTheStoreHoldsIt() throws {
    guard case .object(let full)? = vectors.files["full"], case .object(var answer)? = full["rows"] else {
      Issue.record("no full file"); return
    }
    answer["efforts"] = nil
    answer["cursor"] = .string("1")
    answer["rejected"] = .array([])
    answer["hasMore"] = .bool(false)
    let response = try JSONDecoder().decode(SyncResponse.self, from: JSONEncoder().encode(JSONValue.object(answer)))
    var written = try JSONDecoder().decode(ExportFile.self, from: JSONEncoder().encode(JSONValue.object(full))).rows

    let store = try AccountStore.inMemory(userId: "u1")
    try store.applyServer(sent: [], response: response)
    let ended = try #require(written.workouts.first { $0.endedAt != nil && !$0.removed })
    try store.giveEffort(workoutId: ended.id, floor: 4)
    // Settled, the session's own effort: the file carries it with its time.
    let settledAt = "2026-11-20T07:45:00.000Z"
    try store.settleEffort(workoutId: ended.id, at: settledAt)
    let index = try #require(written.workouts.firstIndex { $0.id == ended.id })
    written.workouts[index].effort = 4
    written.workouts[index].effortAt = settledAt
    // The sync's own time, fixed so the file is the same on every run.
    try store.writer.write {
      try $0.execute(sql: "UPDATE meta SET value = '2026-11-20T07:49:00.000Z' WHERE key = 'lastSync'")
    }
    let now = try #require(ISO8601DateFormatter.withMilliseconds.date(from: "2026-11-20T07:50:00.000Z"))
    let built = try store.buildExport(
      source: .instance(origin: "https://belay.example", account: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d01"),
      appVersion: "1.4.0", language: "fr", now: now)
    let rows = try JSONDecoder().decode(ExportFile.self, from: built.data).rows

    #expect(try Self.sorted(rows.weights) == Self.sorted(written.weights), "weights")
    #expect(try Self.sorted(rows.measures) == Self.sorted(written.measures), "measures")
    #expect(try Self.sorted(rows.intake) == Self.sorted(written.intake), "intake")
    #expect(try Self.sorted(rows.supplements) == Self.sorted(written.supplements), "supplements")
    #expect(try Self.sorted(rows.supplementLogs) == Self.sorted(written.supplementLogs), "supplementLogs")
    #expect(try Self.sorted(rows.annotations) == Self.sorted(written.annotations), "annotations")
    #expect(try Self.sorted(rows.steps) == Self.sorted(written.steps), "steps")
    #expect(try Self.sorted(rows.activities) == Self.sorted(written.activities), "activities")
    #expect(try Self.sorted(rows.workouts) == Self.sorted(written.workouts), "workouts")
    #expect(try Self.sorted(rows.sets) == Self.sorted(written.sets), "sets")
    #expect(try Self.sorted(rows.programs) == Self.sorted(written.programs), "programs")
    #expect(try Self.sorted(rows.programSessions) == Self.sorted(written.programSessions), "programSessions")
    #expect(try Self.sorted(rows.programSlots) == Self.sorted(written.programSlots), "programSlots")
    #expect(rows.activeProgram == written.activeProgram, "activeProgram")
    #expect(rows.target == written.target, "target")
    #expect(rows.profile == written.profile, "profile")
    #expect(rows.efforts == nil, "a draft stays on the phone; no efforts list")

    let source = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Vectors/export-ios.json")
    if ProcessInfo.processInfo.environment["BELAY_WRITE_VECTORS"] == "1" { try built.data.write(to: source) }
    #expect(try json(Data(contentsOf: source)) == json(built.data), "export-ios.json is this build's file")
  }
}
