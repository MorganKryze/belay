import Foundation
import GRDB
import Testing

@testable import BelayCore

// The programs as the store writes them: a change refused before it is queued, then merged as the
// web merges it, field by field.

private let programId = "019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1f03"
private let sessionId = "019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1f08"
private let slotId = "019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1f09"
private let rotation = Schedule(mode: .rotation, days: Array(repeating: nil, count: 7))

private func program(_ edit: ProgramChange.Edit, at minutes: Double) -> Change {
  .program(ProgramChange(id: programId, at: Fixture.time(minutes), edit: edit))
}

private func session(_ edit: ProgramSessionChange.Edit, at minutes: Double) -> Change {
  .programSession(ProgramSessionChange(id: sessionId, at: Fixture.time(minutes), edit: edit))
}

private func slot(_ edit: ProgramSlotChange.Edit, at minutes: Double) -> Change {
  .programSlot(ProgramSlotChange(id: slotId, at: Fixture.time(minutes), edit: edit))
}

private let createSlot = ProgramSlotChange.Edit.create(
  .init(
    sessionId: sessionId, position: 0, rule: nil, exerciseId: "belay:back-squat", measure: nil,
    sets: 3, repRange: [8, 12], rirTarget: [1, 2], restSec: 120, warmupSets: 2, isMain: true,
    groupKey: nil))

/// Each change merged as an import merges it, in one batch.
private func merge(_ store: AccountStore, _ changes: [Change]) throws -> [ProgramMerge] {
  try store.writer.write { db in
    var batch = Set<String>()
    return try changes.map { try AccountStore.mergeProgram(db, $0, batch: &batch) }
  }
}

private func programs(_ store: AccountStore) throws -> [ProgramRow] {
  try store.writer.read { try Rows.all(ProgramRow.self, $0, "programs") }
}

private func sessions(_ store: AccountStore) throws -> [ProgramSessionRow] {
  try store.writer.read { try Rows.all(ProgramSessionRow.self, $0, "programSessions") }
}

private func slots(_ store: AccountStore) throws -> [ProgramSlotRow] {
  try store.writer.read { try Rows.all(ProgramSlotRow.self, $0, "programSlots") }
}

/// A server answer carrying these rows and nothing else.
private func answer(
  programs: [ProgramRow] = [], sessions: [ProgramSessionRow] = [], slots: [ProgramSlotRow] = []
) throws -> SyncResponse {
  func list<T: Encodable>(_ rows: [T]) throws -> String {
    String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
  }
  let text =
    #"{"cursor":"1","workouts":[],"sets":[],"activities":[],"rejected":[],"hasMore":false,"#
    + #""programs":\#(try list(programs)),"programSessions":\#(try list(sessions)),"#
    + #""programSlots":\#(try list(slots))}"#
  return try JSONDecoder().decode(SyncResponse.self, from: Data(text.utf8))
}

/// The creation sent, an edit recorded at t2, then the server's row written at t1: the queue is
/// put back over it.
private func replay(
  _ create: Change, _ edit: Change, server: (AccountStore) throws -> SyncResponse
) throws -> AccountStore {
  let store = try AccountStore.inMemory(userId: "u1")
  try store.recordChanges([create], active: .keep)
  let sent = try store.outbox(limit: nil)
  try store.recordChanges([edit], active: .keep)
  try store.applyServer(sent: sent, response: try server(store))
  return store
}

struct StoreProgramTests {
  @Test func aProgramChangeOutOfItsBoundsIsRefusedBeforeAnythingIsWritten() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let long = String(repeating: "x", count: Bounds.programNameMax + 1)
    #expect(throws: StoreError.invalidChange) {
      try store.recordChanges(
        [program(.create(name: "Force", schedule: rotation), at: 0), program(.name(long), at: 1)],
        active: .keep)
    }
    #expect(throws: StoreError.invalidChange) {
      try store.recordChanges(
        [session(.place(programId: programId, position: 1000), at: 0)], active: .keep)
    }
    #expect(throws: StoreError.invalidChange) {
      try store.recordChanges([slot(.warmups(4, measure: nil), at: 0)], active: .keep)
    }
    #expect(try programs(store).isEmpty)
    #expect(try store.outbox(limit: nil).isEmpty)
  }

  @Test func anOlderTimeNeverWins() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let outcomes = try merge(
      store,
      [
        program(.create(name: "Force", schedule: rotation), at: 0),
        program(.name("Récent"), at: 3), program(.name("Ancien"), at: 2),
        program(.name("Égal"), at: 3),
      ])
    #expect(outcomes == [.written, .written, .kept, .kept])
    let row = try #require(try programs(store).first)
    #expect(row.name == "Récent" && row.nameAt == Fixture.time(3))
  }

  @Test func aCreationWrittenTwiceStaysOneRow() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    try store.recordChanges(
      [session(.create(name: nil, programId: programId, position: 0), at: 0)], active: .keep)
    try store.recordChanges(
      [session(.create(name: "Autre", programId: nil, position: 4), at: 1)], active: .keep)
    let outcomes = try merge(
      store, [session(.create(name: "Encore", programId: nil, position: 5), at: 2)])
    #expect(outcomes == [.kept])
    let rows = try sessions(store)
    #expect(rows.count == 1)
    #expect(
      rows.first?.name == nil && rows.first?.programId == programId && rows.first?.position == 0)
    #expect(rows.first?.placeAt == nil)
  }

  @Test func aTombstoneSticks() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    _ = try merge(
      store,
      [
        session(.create(name: nil, programId: programId, position: 0), at: 0),
        session(.removed(true), at: 3), session(.removed(false), at: 2),
        session(.name("Jambes"), at: 4),
      ])
    let row = try #require(try sessions(store).first)
    #expect(row.removed && row.removedAt == Fixture.time(3))
    #expect(row.name == "Jambes")
  }

  @Test func aRecordedProgramChangeIsQueuedAsTheWebWritesIt() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    let changes = [
      program(.create(name: "Force", schedule: rotation), at: 0),
      session(.create(name: nil, programId: programId, position: 0), at: 0),
      slot(createSlot, at: 0), slot(.sets(4), at: 1),
    ]
    try store.recordChanges(changes, active: .keep)
    #expect(try store.outbox(limit: nil).map(\.change) == changes)
    #expect(try slots(store).first?.sets == 4)
    #expect(try slots(store).first?.setsAt == Fixture.time(1))
  }

  @Test func aSlotChangeForAnotherMeasureIsRefused() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    try store.recordChanges([slot(createSlot, at: 0)], active: .keep)
    let timed = slot(
      .exercise(
        exerciseId: "belay:dead-hang", measure: .seconds, repRange: [20, 40], warmupSets: 0), at: 1)
    #expect(
      try merge(store, [timed, slot(.reps([6, 10], measure: nil), at: 2)]) == [.written, .refused])
    #expect(try slots(store).first?.repRange == [20, 40])
    // Recorded, it is never queued: the server would refuse it.
    #expect(throws: StoreError.invalidChange) {
      try store.recordChanges([slot(.reps([6, 10], measure: nil), at: 3)], active: .keep)
    }
    #expect(try store.outbox(limit: nil).count == 1)
  }

  @Test func aRefusedCreationTakesItsRowAway() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    try store.recordChanges(
      [program(.create(name: "Force", schedule: rotation), at: 0)], active: .keep)
    let sent = try store.outbox(limit: nil)
    let answer =
      #"{"cursor":"1","workouts":[],"sets":[],"activities":[],"rejected":[{"index":0,"reason":"invalid"}],"hasMore":false}"#
    try store.applyServer(
      sent: sent, response: try JSONDecoder().decode(SyncResponse.self, from: Data(answer.utf8)))
    #expect(try programs(store).isEmpty)
  }

  @Test func aQueuedSlotChangeIsMergedOverTheServersRow() throws {
    let store = try AccountStore.inMemory(userId: "u1")
    try store.recordChanges([slot(createSlot, at: 0)], active: .keep)
    let sent = try store.outbox(limit: nil)
    try store.recordChanges([slot(.reps([6, 10], measure: nil), at: 2)], active: .keep)
    // The server holds the slot timed, from another device: the queued range stays out.
    let row = """
      {"id":"\(slotId)","sessionId":"\(sessionId)","position":0,"positionAt":null,\
      "exerciseId":"belay:dead-hang","measure":"seconds","exerciseAt":"\(Fixture.time(1))",\
      "repRange":[20,40],"repsAt":"\(Fixture.time(1))","sets":3,"setsAt":null,"rirTarget":[1,2],\
      "rirAt":null,"restSec":120,"restAt":null,"warmupSets":0,"warmupsAt":"\(Fixture.time(1))",\
      "isMain":true,"mainAt":null,"groupKey":null,"groupAt":null,"rule":null,"ruleAt":null,\
      "removed":false,"removedAt":null}
      """
    let answer =
      #"{"cursor":"1","workouts":[],"sets":[],"activities":[],"rejected":[],"hasMore":false,"programSlots":["#
      + row + "]}"
    try store.applyServer(
      sent: sent, response: try JSONDecoder().decode(SyncResponse.self, from: Data(answer.utf8)))
    #expect(try slots(store).first?.repRange == [20, 40])
    #expect(try slots(store).first?.measure == .seconds)
  }

  @Test func aQueuedSlotSetsStaysOverAnOlderServerRow() throws {
    let store = try replay(slot(createSlot, at: 0), slot(.sets(4), at: 2)) { store in
      var row = try #require(try slots(store).first)
      (row.sets, row.setsAt) = (5, Fixture.time(1))
      return try answer(slots: [row])
    }
    #expect(try slots(store).first?.sets == 4)
  }

  @Test func aQueuedProgramNameStaysOverAnOlderServerRow() throws {
    let store = try replay(
      program(.create(name: "Force", schedule: rotation), at: 0), program(.name("Neuf"), at: 2)
    ) { store in
      var row = try #require(try programs(store).first)
      (row.name, row.nameAt) = ("Serveur", Fixture.time(1))
      return try answer(programs: [row])
    }
    #expect(try programs(store).first?.name == "Neuf")
  }

  @Test func aQueuedSessionPlaceStaysOverAnOlderServerRow() throws {
    let store = try replay(
      session(.create(name: nil, programId: programId, position: 0), at: 0),
      session(.place(programId: programId, position: 3), at: 2)
    ) { store in
      var row = try #require(try sessions(store).first)
      (row.position, row.placeAt) = (1, Fixture.time(1))
      return try answer(sessions: [row])
    }
    #expect(try sessions(store).first?.position == 3)
  }
}
