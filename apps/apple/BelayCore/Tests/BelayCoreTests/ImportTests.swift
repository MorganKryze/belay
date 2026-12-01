import Foundation
import GRDB
import Testing

@testable import BelayCore

// A file of « tes données Belay » taken back in: read as strictly as the web reads it, turned into
// the same changes, and written through the same merge in one write, once.

struct ImportVectors: Decodable {
  struct Read: Decodable, CustomTestStringConvertible {
    struct Verdict: Decodable, Equatable {
      let ok: Bool
      let reason: String?
      let kind: String?
      let date: String?
    }
    let name: String
    let text: String
    let read: Verdict
    var testDescription: String { name }
  }
  let files: [String: JSONValue]
  let changes: [String: [JSONValue]]
  let reads: [Read]
  let now: String
}

private let vectors: ImportVectors = {
  let url = Bundle.module.url(
    forResource: "export", withExtension: "json", subdirectory: "Vectors")!
  return try! JSONDecoder().decode(ImportVectors.self, from: Data(contentsOf: url))
}()

private let paris = TimeZone(identifier: "Europe/Paris")!
private let now = Instant.date(vectors.now)!

private func verdict(_ read: ExportRead) -> ImportVectors.Read.Verdict {
  switch read {
  case .file: .init(ok: true, reason: nil, kind: nil, date: nil)
  case .notBelay: .init(ok: false, reason: "not_belay", kind: nil, date: nil)
  case .laterVersion: .init(ok: false, reason: "later_version", kind: nil, date: nil)
  case .refused(let kind, let date): .init(ok: false, reason: "refused", kind: kind, date: date)
  }
}

/// A file of the vectors, read as an import reads it.
private func file(_ name: String) throws -> ExportFile {
  let data = try JSONEncoder().encode(try #require(vectors.files[name]))
  guard case .file(let file) = ExportFile.read(data, timeZone: paris, now: now) else {
    throw StoreError.invalidChange
  }
  return file
}

@Suite struct ImportTests {
  let store: AccountStore

  init() throws { store = try AccountStore.inMemory(userId: "u1") }

  private func rows() throws -> ExportFile.Rows { try store.writer.read(AccountStore.exportRows) }
  private func queued() throws -> Int { try store.outbox(limit: nil).count }

  @Test(arguments: ["full", "opposite", "empty", "ahead", "legacy"])
  func theSameFileGivesTheSameChangesAsTheWeb(name: String) throws {
    let file = try file(name)
    let changes = try changesFromRows(file.rows, exportedAt: file.exportedAt)
    let encoded = try changes.map {
      try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode($0))
    }
    #expect(encoded == vectors.changes[name])
  }

  @Test(arguments: vectors.reads)
  func aFileIsReadAsTheWebReadsIt(_ c: ImportVectors.Read) {
    #expect(verdict(ExportFile.read(Data(c.text.utf8), timeZone: paris, now: now)) == c.read)
  }

  @Test func theFileLandsAsTheWebWroteIt() throws {
    let file = try file("full")
    let imported = try store.importFile(file)
    #expect(imported.written > 0 && imported.refused == 0)
    let held = try rows()
    #expect(held.weights == file.rows.weights)
    #expect(held.sets == file.rows.sets)
    #expect(held.supplements == file.rows.supplements)
    #expect(try queued() == imported.written)
  }

  @Test func twiceChangesNothing() throws {
    let file = try file("full")
    _ = try store.importFile(file)
    let (held, waiting) = (try rows(), try queued())
    let again = try store.importFile(file)
    #expect(again.written == 0 && again.entries == 0)
    #expect(try rows() == held)
    #expect(try queued() == waiting)
  }

  @Test func anOlderFileNeverReplacesALaterValue() throws {
    let older = try file("full")
    var later = older
    later.rows.weights[0].weightKg = 81
    later.rows.weights[0].at = "2026-11-20T07:40:00.000Z"
    _ = try store.importFile(later)
    let again = try store.importFile(older)
    #expect(try rows().weights.first { $0.date == "2026-11-19" }?.weightKg == 81)
    #expect(again.written == 0)
  }

  @Test func aDryRunCountsAndKeepsNothing() throws {
    let file = try file("full")
    let dry = try store.importFile(file, dry: true)
    #expect(dry.written > 0 && dry.entries > 0)
    #expect(try rows().weights.isEmpty && rows().workouts.isEmpty)
    #expect(try queued() == 0)
    #expect(try store.efforts().isEmpty)
    #expect(try store.importFile(file) == dry)
  }

  @Test func aFaultInsideTheWriteLeavesTheStore() throws {
    try store.writer.write { db in
      try db.execute(
        sql: "CREATE TRIGGER fault BEFORE INSERT ON sets BEGIN SELECT RAISE(ABORT, 'fault'); END")
    }
    #expect(throws: (any Error).self) { try store.importFile(try file("full")) }
    let held = try rows()
    #expect(held.weights.isEmpty && held.workouts.isEmpty && held.supplements.isEmpty)
    #expect(try queued() == 0)
    #expect(try store.efforts().isEmpty)
  }

  private func effortOf(_ id: String) throws -> (floor: Int?, at: String?)? {
    try rows().workouts.first { $0.id == id }.map { ($0.effort, $0.effortAt) }
  }

  private func queuedEfforts() throws -> [String] {
    try store.outbox(limit: nil).compactMap {
      if case .workout(let w) = $0.change, case .effort = w.edit { w.id } else { nil }
    }
  }

  @Test func anOlderFilesEffortIsDatedAtItsSessionsEndAndQueued() throws {
    let file = try file("legacy")
    let (ended, open, own) = (file.rows.workouts[0], file.rows.workouts[1], file.rows.workouts[2])
    let imported = try store.importFile(file)
    #expect(try effortOf(ended.id)! == (4, ended.endedAt))
    #expect(try effortOf(open.id)! == (nil, nil), "an open session has no end to date by")
    #expect(try effortOf(own.id)! == (3, own.effortAt), "a row's own effort is never replaced")
    let twice = file.rows.workouts[4]
    #expect(try effortOf(twice.id)! == (2, twice.endedAt), "named in capitals, its last row read")
    #expect(try queuedEfforts().sorted() == [ended.id, own.id, twice.id].sorted())
    #expect(imported.efforts == 3)
    #expect(try store.efforts().isEmpty, "no draft: the effort is the session's own")
  }

  @Test func anOlderFileNeverReplacesALaterEffort() throws {
    let file = try file("legacy")
    let ended = file.rows.workouts[0]
    _ = try store.importFile(file)
    try store.giveEffort(workoutId: ended.id, floor: 2)
    try store.settleEffort(workoutId: ended.id, at: "2026-11-20T08:00:00.000Z")
    let waiting = try queued()
    let again = try store.importFile(file)
    #expect(try effortOf(ended.id)?.floor == 2)
    #expect(again.written == 0 && again.efforts == 0)
    #expect(try queued() == waiting)
  }

  @Test func aClearCountsNoEffortAndAnEffortAloneNoEntry() throws {
    let file = try file("legacy")
    let ended = file.rows.workouts[0]
    let first = try store.importFile(file)
    #expect(first.efforts == 3)
    let again = try store.importFile(file)
    #expect(again.efforts == 0 && again.entries == 0, "a second import counts none")
    let floor = WorkoutChange(id: ended.id, at: "2026-11-20T08:00:00.000Z", edit: .effort(2))
    let given = try store.importChanges([.workout(floor)])
    #expect(given.efforts == 1 && given.entries == 0, "an effort is not a saisie")
    let clear = WorkoutChange(id: ended.id, at: "2026-11-20T08:10:00.000Z", edit: .effort(nil))
    let cleared = try store.importChanges([.workout(clear)])
    #expect(cleared.written == 1 && cleared.efforts == 0)
  }

  @Test func aRenamedCreatineKeepsItsKind() throws {
    let file = try file("ahead")
    _ = try store.importFile(file)
    let kinds = Dictionary(uniqueKeysWithValues: try rows().supplements.map { ($0.name, $0.kind) })
    #expect(kinds["Ma poudre"] == .creatine)
    #expect(kinds["Créatine HCl"] == .other)
  }

  @Test func aTimeLaterThanTheFileIsTakenBackToIt() throws {
    let file = try file("ahead")
    _ = try store.importFile(file)
    #expect(try rows().weights.first?.at == file.exportedAt)
  }

  @Test func aTimeThatDoesNotReadIsNeverTakenForTheFilesTime() throws {
    let local = try JSONDecoder().decode(
      Change.self,
      from: Data(
        #"{"kind":"weight","date":"2026-11-19","weightKg":79,"at":"2026-11-19T05:00:00.000Z"}"#
          .utf8))
    _ = try store.importChanges([local])
    var file = try file("empty")
    file.rows.weights = [WeightRow(date: "2026-11-19", weightKg: 90, at: "zzz")]
    _ = try? store.importFile(file)
    #expect(try rows().weights.map(\.weightKg) == [79])
  }

  @Test func anEffortNamingItsSessionInCapitalsFillsIt() throws {
    var file = try file("full")
    let given = try #require(file.rows.efforts?.first { $0.floor != nil })
    file.rows.efforts = [.init(workoutId: given.workoutId.uppercased(), floor: given.floor)]
    let data = try JSONEncoder().encode(file)
    guard case .file(let read) = ExportFile.read(data, timeZone: paris, now: now) else {
      Issue.record("refused")
      return
    }
    file = read
    _ = try store.importFile(file)
    #expect(try effortOf(given.workoutId)?.floor == given.floor)
  }

  @Test func aFloorOffTheScaleIsNoEffort() throws {
    var file = try file("legacy")
    let ended = file.rows.workouts[0]
    file.rows.efforts = [.init(workoutId: ended.id, floor: 6), .init(workoutId: ended.id, floor: 0)]
    let imported = try store.importFile(file)
    #expect(try effortOf(ended.id)?.floor == nil)
    #expect(imported.refused == 0 && imported.efforts == 1, "only the row's own effort")
  }

  @Test func aPlanSlotKeepsAKeyOfALaterVersion() throws {
    let file = try file("ahead")
    _ = try store.importFile(file)
    let id = file.rows.workouts[0].id
    let held = try #require(try rows().workouts.first { $0.id == id })
    let plan = String(decoding: try JSONEncoder().encode(held.plan), as: UTF8.self)
    #expect(plan.contains(#""extra":1"#))
    let start = try #require(
      try store.outbox(limit: nil).first {
        if case .workout(let w) = $0.change, w.id == id, case .start = w.edit {
          true
        } else {
          false
        }
      })
    #expect(String(decoding: start.bytes, as: UTF8.self).contains(#""extra":1"#))
  }

  @Test func aPlanWrittenLaterKeepsItsOwnKeyOfALaterVersion() throws {
    let file = try file("ahead")
    _ = try store.importFile(file)
    let id = file.rows.workouts[0].id
    let held = try #require(try rows().workouts.first { $0.id == id })
    let text = String(decoding: try JSONEncoder().encode(held.plan), as: UTF8.self)
      .replacingOccurrences(of: #""extra":1"#, with: #""extra":2"#)
    let plan = try JSONDecoder().decode([Slot].self, from: Data(text.utf8))
    let change = Change.workout(
      WorkoutChange(id: id, at: "2099-01-01T00:00:00.000Z", edit: .plan(plan)))
    _ = try store.importChanges([change])
    let written = try #require(try rows().workouts.first { $0.id == id })
    let onDisk = String(decoding: try JSONEncoder().encode(written.plan), as: UTF8.self)
    #expect(onDisk.contains(#""extra":2"#))
  }

  /// A session another account of the instance still holds: the server skips its start and
  /// answers its edits as unknown. Those come back as refusals, and the session stays here.
  @Test func anotherAccountsSessionIsKeptAndItsEditsComeBackRefused() throws {
    let file = try file("full")
    _ = try store.importFile(file)
    let sent = try store.outbox(limit: nil)
    var edits: [Int] = []
    for (index, entry) in sent.enumerated() {
      if case .workout(let change) = entry.change, case .start = change.edit { continue }
      if case .workout = entry.change { edits.append(index) }
    }
    try #require(!edits.isEmpty)
    let started = Set(file.rows.workouts.map(\.id))

    try store.applyServer(
      sent: sent,
      response: Fixture.response(rejected: edits.map { Rejected(index: $0, reason: "unknown") }))

    let refused = try store.rejected()
    #expect(refused.map(\.change) == edits.map { sent[$0].change })
    #expect(refused.allSatisfy { $0.reason == "unknown" })
    #expect(Set(try rows().workouts.map(\.id)) == started)
  }
}
