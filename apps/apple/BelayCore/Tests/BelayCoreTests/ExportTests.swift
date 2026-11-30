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
  @Test(arguments: ["full", "opposite", "empty"])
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

  @Test func theStoreIsWrittenWithItsEffortsAndNoDeviceState() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let w = Fixture.id(1)
    try store.applyServer(
      sent: [], response: Fixture.response(workouts: [Fixture.workoutRow(w, ended: Fixture.time(30))]))
    try store.giveEffort(workoutId: w, floor: 4)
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
    #expect(file.rows.efforts == [ExportFile.Effort(workoutId: w, floor: 4)])
    #expect(built.name.hasPrefix("Belay — tes données — "))
    #expect(!built.behind)
    // Every unwritten field is there as null, as the shared schema asks.
    guard case .object(let top) = try json(built.data), case .object(let rows)? = top["rows"],
      case .array(let workouts)? = rows["workouts"], case .object(let row)? = workouts.first
    else { Issue.record("no workout in the file"); return }
    #expect(row["planAt"] == .null && rows["profile"] == .null && top["lastSync"] == .null)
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
