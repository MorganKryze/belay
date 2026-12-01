import Foundation
import Testing

@testable import BelayCore

// What the import screen shows before anything is written: the file's counts, what this phone
// already holds, the values both sides hold with other contents, and whose file it is.

private func vectorFile(_ name: String) throws -> ExportFile {
  let url = try #require(
    Bundle.module.url(forResource: "export", withExtension: "json", subdirectory: "Vectors"))
  let all = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
  let files = try #require(all?["files"] as? [String: Any])
  let data = try JSONSerialization.data(withJSONObject: try #require(files[name]))
  return try JSONDecoder().decode(ExportFile.self, from: data)
}

@Suite struct ImportPreviewTests {
  let store: AccountStore
  init() throws { store = try AccountStore.inMemory(userId: "u1") }

  private let here = ExportFile.Source.instance(origin: "https://belay.example", account: "u1")

  @Test func aFirstImportCountsTheFileAndHoldsNothing() throws {
    let file = try vectorFile("full")
    let preview = try store.previewImport(file, here: here)
    #expect(preview.counts == ImportCounts(file.rows))
    #expect(preview.counts.sessions > 0)
    #expect(preview.held == ImportCounts())
    #expect(preview.overlap.isEmpty)
    #expect(preview.imported.entries > 0)
    #expect(try store.outbox(limit: nil).isEmpty, "a preview writes nothing")
  }

  @Test func theSameFileTwiceIsAllHeldAndBringsNothing() throws {
    let file = try vectorFile("full")
    _ = try store.importFile(file)
    let preview = try store.previewImport(file, here: here)
    #expect(preview.held == preview.counts)
    #expect(preview.overlap.isEmpty)
    #expect(preview.imported.entries == 0)
  }

  @Test func aValueHeldOnBothSidesWithOtherContentsIsListed() throws {
    var file = try vectorFile("full")
    _ = try store.importFile(file)
    file.rows.weights[0].weightKg = (file.rows.weights[0].weightKg ?? 0) + 1
    let preview = try store.previewImport(file, here: here)
    #expect(preview.overlap.contains { $0.kind == "weights" && $0.field == "weightKg" })
    #expect(preview.overlap.allSatisfy { !$0.field.hasSuffix("At") || $0.field == "startedAt" })
  }

  @Test func eachValueOnBothSidesSaysWhichOneIsKept() throws {
    var file = try vectorFile("full")
    _ = try store.importFile(file)
    file.rows.weights[0].weightKg = (file.rows.weights[0].weightKg ?? 0) + 1
    file.rows.weights[0].at = "2099-01-01T00:00:00.000Z"
    let later = try store.previewImport(file, here: here).overlap.first { $0.field == "weightKg" }
    #expect(later?.keepsFile == true)
    file.rows.weights[0].at = "2000-01-01T00:00:00.000Z"
    let earlier = try store.previewImport(file, here: here).overlap.first { $0.field == "weightKg" }
    #expect(earlier?.keepsFile == false)
  }

  @Test func aValueTheMergeRefusesKeepsThisPhones() throws {
    var file = try vectorFile("full")
    _ = try store.importFile(file)
    let timed = try #require(file.rows.programSlots.firstIndex { $0.measure == .seconds })
    // A later rep range written for counted reps on a slot this phone holds as timed: the merge
    // refuses it, so this phone's range stays.
    file.rows.programSlots[timed].measure = nil
    file.rows.programSlots[timed].repRange = [5, 6]
    file.rows.programSlots[timed].repsAt = "2099-01-01T00:00:00.000Z"
    let preview = try store.previewImport(file, here: here)
    let reps = try #require(
      preview.overlap.first { $0.kind == "programSlots" && $0.field == "repRange" })
    #expect(preview.imported.refused == 1)
    #expect(!reps.keepsFile)
  }

  @Test func onlyADayKeyNamesADay() {
    func day(_ key: String) -> String? {
      ImportOverlap(kind: "weights", key: key, field: "weightKg", keepsFile: false).day
    }
    #expect(day("2026-11-18") == "2026-11-18")
    #expect(day("0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d09") == nil, "an id is never a date")
    #expect(day("2026-11-18-extra") == nil)
    #expect(day("0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d09/2026-11-18") == nil)
  }

  @Test func anotherAccountOfThisInstanceIsSaid() throws {
    var file = try vectorFile("full")
    file.source = .instance(origin: "https://belay.example", account: "u2")
    #expect(try store.previewImport(file, here: here).otherAccount)
    file.source = .instance(origin: "https://other.example", account: "u2")
    #expect(try !store.previewImport(file, here: here).otherAccount)
    file.source = .instance(origin: "https://belay.example", account: "u1")
    #expect(try !store.previewImport(file, here: here).otherAccount)
    file.source = .local(id: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d10")
    #expect(try !store.previewImport(file, here: .local(id: "x")).otherAccount)
  }

  // MARK: What the screen offers

  @Test("a first import can be imported")
  func aFirstImportCanBeImported() throws {
    let preview = try store.previewImport(try vectorFile("full"), here: here)
    #expect(preview.importable)
    #expect(!preview.nothingNew)
  }

  @Test("the same file twice has nothing new and cannot be imported")
  func theSameFileTwiceHasNothingNew() throws {
    let file = try vectorFile("full")
    _ = try store.importFile(file)
    let preview = try store.previewImport(file, here: here)
    #expect(!preview.importable)
    #expect(preview.nothingNew)
  }

  @Test("a file whose only new value is an effort clear can be imported")
  func anEffortClearAloneCanBeImported() throws {
    var file = try vectorFile("full")
    _ = try store.importFile(file)
    let index = try #require(file.rows.workouts.firstIndex { $0.endedAt != nil && !$0.removed })
    let id = file.rows.workouts[index].id
    // Both times just before the file's export: a later value, never a future one.
    let exported = try #require(Instant.date(file.exportedAt))
    let floor = WorkoutChange(
      id: id, at: Instant.string(exported.addingTimeInterval(-120)), edit: .effort(2))
    _ = try store.importChanges([.workout(floor)])
    file.rows.workouts[index].effort = nil
    file.rows.workouts[index].effortAt = Instant.string(exported.addingTimeInterval(-60))
    let preview = try store.previewImport(file, here: here)
    #expect(preview.imported.written == 1)
    #expect(preview.imported.entries == 0 && preview.imported.efforts == 0)
    #expect(preview.importable)
    #expect(!preview.nothingNew)
  }

  @Test("an empty file is neither importable nor nothing new")
  func anEmptyFileIsNeither() throws {
    var file = try vectorFile("full")
    file.rows.weights = []
    file.rows.measures = []
    file.rows.intake = []
    file.rows.supplements = []
    file.rows.supplementLogs = []
    file.rows.annotations = []
    file.rows.steps = []
    file.rows.activities = []
    file.rows.workouts = []
    file.rows.sets = []
    file.rows.programs = []
    file.rows.programSessions = []
    file.rows.programSlots = []
    file.rows.activeProgram = nil
    file.rows.target = nil
    file.rows.profile = nil
    file.rows.efforts = nil
    #expect(ImportCounts(file.rows) == ImportCounts())
    let preview = try store.previewImport(file, here: here)
    #expect(!preview.importable)
    #expect(!preview.nothingNew)
  }
}
