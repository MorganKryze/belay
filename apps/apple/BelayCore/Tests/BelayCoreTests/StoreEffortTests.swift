import Foundation
import GRDB
import Testing

@testable import BelayCore

// The effort a person gives a session on its summary: a draft on this phone, one row per session,
// queued once as the session's effort when the summary is left.

@Suite struct StoreEffortTests {
  let workoutId = Fixture.id()

  @Test func aFloorOutsideOneToFiveIsRefusedAndNothingWritten() throws {
    let store = try AccountStore.inMemory(userId: "u")
    for floor in [0, 6, -1] {
      #expect(throws: StoreError.invalidEffort) {
        try store.giveEffort(workoutId: workoutId, floor: floor)
      }
    }
    #expect(try store.efforts().isEmpty)
  }

  @Test func givingChangingAndClearingWriteOneRow() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try store.giveEffort(workoutId: workoutId, floor: 2)
    #expect(try store.effort(workoutId: workoutId)?.floor == 2)
    try store.giveEffort(workoutId: workoutId, floor: 4)
    #expect(try store.effort(workoutId: workoutId)?.floor == 4)
    try store.giveEffort(workoutId: workoutId, floor: nil)
    let efforts = try store.efforts()
    #expect(efforts.count == 1)
    #expect(efforts.first == SessionEffort(workoutId: workoutId, floor: nil, settled: false, relatedAt: nil))
  }

  @Test func settlingKeepsTheFloor() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try store.giveEffort(workoutId: workoutId, floor: 3)
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    #expect(try store.effort(workoutId: workoutId) == SessionEffort(workoutId: workoutId, floor: 3, settled: true, relatedAt: nil))
  }

  @Test func settlingWithNoFloorStillSettles() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    #expect(try store.effort(workoutId: workoutId) == SessionEffort(workoutId: workoutId, floor: nil, settled: true, relatedAt: nil))
  }

  @Test func relatedKeepsTheRest() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try store.giveEffort(workoutId: workoutId, floor: 5)
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    try store.markEffortRelated(workoutId: workoutId, floor: 5, at: Fixture.time(5))
    #expect(try store.effort(workoutId: workoutId) == SessionEffort(workoutId: workoutId, floor: 5, settled: true, relatedAt: Fixture.time(5), relatedFloor: 5))
  }

  /// The effort changes the queue holds, in order.
  private func queuedEfforts(_ store: AccountStore) throws -> [WorkoutChange] {
    try store.outbox(limit: nil).compactMap {
      if case .workout(let c) = $0.change, case .effort = c.edit { c } else { nil }
    }
  }

  /// A session started and ended on this phone, as a summary finds it.
  private func endedSession(_ store: AccountStore, _ id: String) throws {
    _ = try store.startWorkout(Fixture.start(id), now: Fixture.t0)
    try store.recordChanges(
      [.workout(WorkoutChange(id: id, at: Fixture.time(30), edit: .ended(Fixture.time(30))))],
      active: .clear)
  }

  @Test func threeTapsThenASettleQueueOneChange() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    for floor in [2, 5, 4] { try store.giveEffort(workoutId: workoutId, floor: floor) }
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    #expect(try queuedEfforts(store) == [WorkoutChange(id: workoutId, at: Fixture.time(40), edit: .effort(4))])
    let row = try #require(try store.history().workouts.first { $0.id == workoutId })
    #expect(row.effort == 4)
    #expect(row.effortAt == Fixture.time(40))
  }

  @Test func aSettleWithNoFloorOnASessionWithoutOneQueuesNone() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    try store.giveEffort(workoutId: workoutId, floor: 3)
    try store.giveEffort(workoutId: workoutId, floor: nil)
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    #expect(try queuedEfforts(store).isEmpty)
  }

  @Test func theSameFloorSettledAgainQueuesNone() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    try store.giveEffort(workoutId: workoutId, floor: 3)
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(45))
    #expect(try queuedEfforts(store).count == 1)
  }

  @Test func anOpenSummaryQueuesNothing() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    let before = try store.outbox(limit: nil)
    try store.giveEffort(workoutId: workoutId, floor: 4)
    try store.giveEffort(workoutId: workoutId, floor: 2)
    #expect(try store.outbox(limit: nil) == before)
    #expect(try store.history().workouts.first { $0.id == workoutId }?.effort == nil)
  }

  @Test func relatingAnEffortQueuesNothing() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    try store.giveEffort(workoutId: workoutId, floor: 4)
    try store.settleEffort(workoutId: workoutId, at: Fixture.time(40))
    let before = try store.outbox(limit: nil)
    try store.markEffortRelated(workoutId: workoutId, floor: 4, at: Fixture.time(45))
    #expect(try store.outbox(limit: nil) == before)
  }

  @Test func theEffortsOfEndedSessionsAreSettledButTheOneOnScreen() throws {
    let store = try AccountStore.inMemory(userId: "u")
    let ended = Fixture.id(0), open = Fixture.id(10), onScreen = Fixture.id(20)
    for id in [ended, onScreen] {
      _ = try store.startWorkout(Fixture.start(id), now: Fixture.t0)
      try store.recordChanges(
        [.workout(WorkoutChange(id: id, at: Fixture.time(30), edit: .ended(Fixture.time(30))))],
        active: .clear)
    }
    _ = try store.startWorkout(Fixture.start(open, at: 40), now: Fixture.t0.addingTimeInterval(2400))
    for id in [ended, open, onScreen] { try store.giveEffort(workoutId: id, floor: 3) }

    try store.settleEndedEfforts(except: onScreen, at: Fixture.time(50))

    #expect(try store.effort(workoutId: ended)?.settled == true)
    #expect(try store.effort(workoutId: ended)?.floor == 3)
    #expect(try store.effort(workoutId: open)?.settled == false)
    #expect(try store.effort(workoutId: onScreen)?.settled == false)
    #expect(try queuedEfforts(store) == [WorkoutChange(id: ended, at: Fixture.time(50), edit: .effort(3))])
  }

  @Test func v2OpensOnAFileTheV1SchemaMade() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let origin = URL(string: "https://belay.example")!
    let url = AccountStore.fileURL(userId: "u", origin: origin, in: folder)
    do {
      let old = try DatabasePool(path: url.path)
      try Schema.migrator.migrate(old, upTo: "v1")
      try old.write { db in
        try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('cursor', '7')")
      }
      // This step keeps the cursor; only v4 restarts the pull.
      try Schema.migrator.migrate(old, upTo: "v2")
      #expect(try old.read(AccountStore.cursor) == "7")
      try old.close()
    }
    let store = try AccountStore.open(userId: "u", origin: origin, in: folder)
    #expect(try store.cursor() == "0")
    try store.giveEffort(workoutId: workoutId, floor: 1)
    #expect(try store.effort(workoutId: workoutId)?.floor == 1)
  }

  /// The app asks for a sync only when a settle queued something.
  @Test func theEndedSettleSaysWhetherItQueued() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    try store.giveEffort(workoutId: workoutId, floor: 2)
    #expect(try store.settleEndedEfforts(except: nil, at: Fixture.time(50)))
    // A draft left without a floor settles, and queues nothing.
    let untouched = Fixture.id(9)
    try endedSession(store, untouched)
    try store.giveEffort(workoutId: untouched, floor: nil)
    #expect(try store.settleEndedEfforts(except: nil, at: Fixture.time(51)) == false)
    #expect(try store.effort(workoutId: untouched)?.settled == true)
  }

  /// A settle's time in another ISO form is queued as the contract writes it; one no reader
  /// takes settles nothing and queues nothing.
  @Test func aSettleTimeIsQueuedAsTheContractWritesIt() throws {
    let store = try AccountStore.inMemory(userId: "u")
    try endedSession(store, workoutId)
    try store.giveEffort(workoutId: workoutId, floor: 2)
    try store.settleEffort(workoutId: workoutId, at: "not a time")
    #expect(try queuedEfforts(store).isEmpty)
    #expect(try store.effort(workoutId: workoutId)?.settled == false)

    let at = Fixture.time(50)
    try store.settleEffort(workoutId: workoutId, at: at.replacingOccurrences(of: ".000Z", with: "+00:00"))
    #expect(try queuedEfforts(store) == [WorkoutChange(id: workoutId, at: at, edit: .effort(2))])
  }
}
