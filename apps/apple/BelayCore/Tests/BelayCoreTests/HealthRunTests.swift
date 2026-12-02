import Foundation
import GRDB
import Testing

@testable import BelayCore

// The run that brings Apple Health in line with the store, against a fake Health that records
// every call: what it writes, removes and relates, and when it does nothing at all.

/// Health as a test sets it up: the access it answers, whether another app's workout covers a
/// span, and every call it was made.
private actor FakeHealth: HealthWriting {
  var answer = HealthAccess(available: true, workouts: .allowed, effort: .allowed)
  var covered = false
  /// What a save answers; `.written` unless a test says otherwise.
  var saving = HealthOutcome.written
  /// What a weigh-in save answers; `.written` unless a test says otherwise.
  var weighing = HealthOutcome.written
  private(set) var saved: [(object: HealthObject, syncId: String)] = []
  private(set) var deleted: [String] = []
  private(set) var related: [(score: Int, syncId: String, effortSyncId: String)] = []
  /// What a relate answers; `.written` unless a test says otherwise.
  var relating = HealthOutcome.written
  private(set) var relateTries: [String] = []
  private(set) var looked = 0
  private(set) var calls = 0
  /// Runs inside the first save, or the first relate: what the person does while Health works.
  private var duringSave: (@Sendable () throws -> Void)?
  private var duringRelate: (@Sendable () throws -> Void)?

  /// What a delete answers by sync id; `.removed` for any other.
  var deleting: [String: HealthOutcome] = [:]

  func set(
    access: HealthAccess? = nil, covered: Bool? = nil, saving: HealthOutcome? = nil,
    relating: HealthOutcome? = nil, deleting: [String: HealthOutcome]? = nil,
    weighing: HealthOutcome? = nil
  ) {
    if let weighing { self.weighing = weighing }
    if let deleting { self.deleting = deleting }
    if let relating { self.relating = relating }
    if let access { answer = access }
    if let covered { self.covered = covered }
    if let saving { self.saving = saving }
  }

  func during(
    save: (@Sendable () throws -> Void)? = nil, relate: (@Sendable () throws -> Void)? = nil
  ) {
    duringSave = save
    duringRelate = relate
  }

  func access() async -> HealthAccess {
    calls += 1
    return answer
  }

  func authorize() async throws { calls += 1 }

  func save(_ w: HealthObject, syncId: String) async -> HealthOutcome {
    calls += 1
    try? duringSave?()
    duringSave = nil
    if saving == .written { saved.append((w, syncId)) }
    return saving
  }

  func delete(syncId: String) async -> HealthOutcome {
    calls += 1
    deleted.append(syncId)
    return deleting[syncId] ?? .removed
  }

  func overlaps(startedAt: Int64, endedAt: Int64) async -> Bool {
    calls += 1
    looked += 1
    return covered
  }

  func relateEffort(score: Int, syncId: String, effortSyncId: String) async -> HealthOutcome {
    calls += 1
    try? duringRelate?()
    duringRelate = nil
    relateTries.append(effortSyncId)
    if relating == .written { related.append((score, syncId, effortSyncId)) }
    return relating
  }

  private(set) var weighed: [(kg: Double, at: Int64, syncId: String, version: Int64)] = []

  func saveWeighIn(kg: Double, at: Int64, syncId: String, version: Int64) async -> HealthOutcome {
    calls += 1
    if weighing == .written { weighed.append((kg, at, syncId, version)) }
    return weighing
  }

  func deleteWeighIn(syncId: String) async -> HealthOutcome {
    calls += 1
    deleted.append(syncId)
    return .removed
  }

  func readWeighIns(anchor: String?, since: Int64) async -> (
    samples: [HealthSample], anchor: String
  )? {
    calls += 1
    return nil
  }

  func readDaySteps(days: [String], timeZone: TimeZone) async -> [String: Double?]? {
    calls += 1
    return nil
  }
}

@Suite struct HealthRunTests {
  let userId = "user-1"
  var owner: String { ownerOf(userId) }
  let w = Fixture.id(0)
  /// The run's clock: two hours after the fixture's start, well within Health's day.
  let now = Fixture.t0.addingTimeInterval(2 * 3600)

  /// A session started at `start`, one set logged, ended at `end` (minutes from the fixture's
  /// start). Its set's id is returned, to remove it.
  @discardableResult
  private func finished(_ store: AccountStore, _ id: String, start: Double = 0, end: Double = 30)
    throws -> String
  {
    _ = try store.startWorkout(
      Fixture.start(id, at: start), now: Fixture.t0.addingTimeInterval(start * 60))
    let set = try store.recordSet(
      Fixture.set(id, at: start + 1), at: Fixture.time(start + 1), active: Fixture.active(id))
    try edit(store, id, at: end, .ended(Fixture.time(end)))
    return set.id
  }

  private func edit(_ store: AccountStore, _ id: String, at: Double, _ edit: WorkoutChange.Edit)
    throws
  {
    try store.recordChanges(
      [.workout(WorkoutChange(id: id, at: Fixture.time(at), edit: edit))], active: .clear)
  }

  private func storeOn(at minutes: Double = -10) throws -> AccountStore {
    let store = try AccountStore.inMemory(userId: userId)
    try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(minutes * 60))
    return store
  }

  private func run(_ store: AccountStore, _ health: FakeHealth, at: Date? = nil) async {
    await runHealth(
      store: store, writer: health, owner: owner, now: at ?? now, timeZone: Days.paris)
  }

  @Test func theSwitchStartsOffAndRemembersWhenItWentOn() throws {
    let store = try AccountStore.inMemory(userId: userId)
    #expect(try store.healthSettings() == HealthSettings(on: false, turnedOnAt: nil))
    try store.setHealthOn(true, now: Fixture.t0)
    #expect(
      try store.healthSettings()
        == HealthSettings(on: true, turnedOnAt: Instant.milliseconds(Fixture.t0)))
  }

  @Test func anEligibleSessionIsWrittenOnceAndAReplayWritesNothing() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()

    await run(store, health)
    await run(store, health)

    let saved = await health.saved
    #expect(saved.count == 1)
    guard case .workout(let id, let startedAt, let endedAt, _) = saved.first?.object else {
      Issue.record("a workout is saved")
      return
    }
    #expect(id == w)
    #expect(startedAt == Instant.milliseconds(Fixture.t0))
    #expect(endedAt == Instant.milliseconds(Fixture.t0.addingTimeInterval(30 * 60)))
    guard case .workout = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record holds the workout")
      return
    }
  }

  /// The web's rule and the Capacitor writer save a session's workout under its key alone
  /// (`sessionKey`, pinned to the web's by the vectors): a session's id is already unique, and the
  /// same session written from the web app stays one workout.
  @Test func theSyncIdIsTheWebOne() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()

    await run(store, health)

    #expect(await health.saved.first?.syncId == "belay-session-\(w)")
    #expect(await health.saved.first?.syncId == sessionKey(w))
  }

  /// Cancelled while Health saved (the attach's seal): what Health saved is recorded before the
  /// run stops, so it moves with the store and is never written twice.
  @Test func aRunCancelledDuringASaveRecordsWhatHealthSaved() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()
    await health.during(save: { withUnsafeCurrentTask { $0?.cancel() } })

    await run(store, health)

    #expect(await health.saved.count == 1)
    #expect(try store.healthWritten()[sessionKey(w)] != nil)
  }

  @Test func aStoreClosedDuringASaveEndsTheRunQuietly() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()
    await health.during(save: { store.close() })

    #expect(await runHealth(store: store, writer: health, owner: owner, now: now, timeZone: Days.paris) == 0)
    #expect(await health.saved.count == 1)
  }

  @Test func aSessionEndedBeforeTheSwitchWentOnIsNotWritten() async throws {
    let store = try AccountStore.inMemory(userId: userId)
    try finished(store, w, end: 30)
    try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(60 * 60))
    let health = FakeHealth()

    await run(store, health)

    #expect(await health.saved.isEmpty)
    #expect(try store.healthWritten().isEmpty)
  }

  @Test func aChangedEndSavesAgainWithAGreaterVersion() async throws {
    let store = try storeOn()
    try finished(store, w, end: 30)
    let health = FakeHealth()
    await run(store, health)
    let first = try #require(try store.healthWritten()[sessionKey(w)]).version

    try edit(store, w, at: 46, .ended(Fixture.time(45)))
    await run(store, health)

    let saved = await health.saved
    #expect(saved.count == 2)
    guard case .workout(_, _, let endedAt, let version) = saved.last?.object else {
      Issue.record("the workout is saved again")
      return
    }
    #expect(endedAt == Instant.milliseconds(Fixture.t0.addingTimeInterval(45 * 60)))
    #expect(version > first)
    #expect(try store.healthWritten()[sessionKey(w)]?.version == version)
  }

  @Test func theVersionRisesEvenWhenTheRowTimesDoNot() async throws {
    let store = try storeOn()
    try finished(store, w, end: 30)
    // A record ahead of every time on the row, as after a clock set back.
    let ahead = Instant.milliseconds(Fixture.t0.addingTimeInterval(3 * 3600))
    try store.recordHealthWritten(
      sessionKey(w), .workout(version: ahead, startedAt: 0, endedAt: 1))
    let health = FakeHealth()

    await run(store, health)

    guard case .workout(_, _, _, let version) = await health.saved.first?.object else {
      Issue.record("the workout is saved")
      return
    }
    #expect(version > ahead)
  }

  @Test(arguments: ["removed", "emptied", "reopened"])
  func aSessionNoLongerFinishedIsDeleted(_ how: String) async throws {
    let store = try storeOn()
    let setId = try finished(store, w)
    let health = FakeHealth()
    await run(store, health)

    switch how {
    case "removed": try edit(store, w, at: 40, .removed(true))
    case "emptied":
      try store.recordChanges(
        [.set(SetChange(id: setId, workoutId: w, at: Fixture.time(40), edit: .removed(true)))],
        active: .keep)
    default: try edit(store, w, at: 40, .ended(nil))
    }
    await run(store, health)
    await run(store, health)

    #expect(await health.deleted == [sessionKey(w)])
    guard case .removed = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record says removed")
      return
    }
  }

  /// A deleted session takes its effort score with it: left alone, the score would stay in Health
  /// with no workout. A session whose effort never went deletes its workout only.
  @Test func deletedSessionTakesItsEffort() async throws {
    let store = try storeOn()
    let without = Fixture.id(40)
    try finished(store, w)
    try finished(store, without, start: 40, end: 70)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await run(store, health)
    #expect(await health.related.count == 1)
    #expect(await health.saved.count == 2)

    try edit(store, w, at: 80, .removed(true))
    try edit(store, without, at: 80, .removed(true))
    await run(store, health)
    await run(store, health)

    let deleted = await health.deleted
    #expect(Set(deleted) == [sessionKey(w), healthEffortSyncId(w), sessionKey(without)])
    #expect(deleted.count == 3)
    guard case .removed = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record says removed")
      return
    }
  }

  /// A score Health would not delete keeps the session's removal for the next run, which tries
  /// both again: deleting a workout already gone is answered as done.
  @Test func anEffortHealthKeepsIsTriedAgain() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await run(store, health)

    try edit(store, w, at: 40, .removed(true))
    await health.set(deleting: [healthEffortSyncId(w): .failed])
    await run(store, health)
    guard case .workout = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record still holds the workout")
      return
    }

    await health.set(deleting: [:])
    await run(store, health)
    #expect(
      await health.deleted
        == [sessionKey(w), healthEffortSyncId(w), sessionKey(w), healthEffortSyncId(w)])
    guard case .removed = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record says removed")
      return
    }
  }

  /// Effort access withdrawn: the score cannot be deleted, so the workout's removal is recorded
  /// anyway, and the next run tries neither again.
  @Test func effortDeniedStillRecordsTheRemoval() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await run(store, health)
    #expect(await health.related.count == 1)

    try edit(store, w, at: 40, .removed(true))
    await health.set(
      access: HealthAccess(available: true, workouts: .allowed, effort: .denied),
      deleting: [healthEffortSyncId(w): .denied])
    await run(store, health)
    await run(store, health)
    #expect(await health.deleted == [sessionKey(w)])
    guard case .removed = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record says removed")
      return
    }
  }

  /// An effort the store never marked related may still sit in Health (related, then the mark
  /// failed): its score is deleted all the same.
  @Test func anUnmarkedEffortIsDeletedToo() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await health.set(relating: .failed)
    await run(store, health)
    #expect(try store.effort(workoutId: w)?.relatedAt == nil)

    try edit(store, w, at: 40, .removed(true))
    await run(store, health)
    #expect(await health.deleted == [sessionKey(w), healthEffortSyncId(w)])
  }

  @Test func anOverlapIsSkippedAndLookedAtAgainOnlyAfterAChange() async throws {
    let store = try storeOn()
    try finished(store, w, end: 30)
    let health = FakeHealth()
    await health.set(covered: true)

    await run(store, health)
    await run(store, health)

    #expect(await health.saved.isEmpty)
    #expect(await health.looked == 1)
    guard case .skipped = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record says skipped")
      return
    }

    await health.set(covered: false)
    try edit(store, w, at: 51, .ended(Fixture.time(50)))
    await run(store, health)

    #expect(await health.looked == 2)
    #expect(await health.saved.count == 1)
  }

  /// The overlap check is for a session Health does not hold yet: one this phone already wrote
  /// follows its edits, so another app's workout found later never leaves the old one behind.
  @Test func aWrittenSessionFollowsItsEditsWhateverCoversItSince() async throws {
    let store = try storeOn()
    try finished(store, w, end: 30)
    let health = FakeHealth()
    await run(store, health)

    await health.set(covered: true)
    try edit(store, w, at: 46, .ended(Fixture.time(45)))
    await run(store, health)

    #expect(await health.saved.count == 2)
    guard case .workout = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record holds the workout")
      return
    }

    try edit(store, w, at: 50, .removed(true))
    await run(store, health)

    #expect(await health.deleted == [sessionKey(w)])
  }

  @Test func refusedAccessWritesNothingAndKeepsThePlan() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()
    await health.set(access: HealthAccess(available: true, workouts: .denied, effort: .denied))

    await run(store, health)

    #expect(await health.saved.isEmpty)
    #expect(try store.healthWritten().isEmpty)

    await health.set(access: HealthAccess(available: true, workouts: .allowed, effort: .allowed))
    await run(store, health)
    #expect(await health.saved.count == 1)
  }

  @Test func aSaveRefusedMidRunIsLeftForTheNextRun() async throws {
    let store = try storeOn()
    try finished(store, w)
    try finished(store, Fixture.id(40), start: 40, end: 70)
    let health = FakeHealth()
    await health.set(saving: .denied)

    await run(store, health)

    // The first refusal stops the workouts of this run: the second is not even tried.
    #expect(await health.calls == 3)
    #expect(try store.healthWritten().isEmpty)
  }

  @Test func theEffortIsRelatedOnceAsFloorTimesTwoOnlyOnceSettledAndWritten() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    let health = FakeHealth()

    // Not settled: the workout goes, the effort waits.
    await run(store, health)
    #expect(await health.saved.count == 1)
    #expect(await health.related.isEmpty)

    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    await run(store, health)
    await run(store, health)

    let related = await health.related
    #expect(related.count == 1)
    #expect(related.first?.score == 6)
    #expect(related.first?.syncId == sessionKey(w))
    #expect(try store.effort(workoutId: w)?.relatedAt == Instant.string(now))
  }

  /// A workout saved again is a new object in Health, without the effort related to the one it
  /// replaces: the effort goes again, to the new one.
  @Test func aWorkoutSavedAgainGetsItsEffortAgain() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 4)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await run(store, health)

    try edit(store, w, at: 46, .ended(Fixture.time(45)))
    await run(store, health)
    await run(store, health)

    #expect(await health.saved.count == 2)
    let related = await health.related
    #expect(related.count == 2)
    #expect(related.last?.score == 8)
    #expect(try store.effort(workoutId: w)?.relatedAt != nil)
  }

  /// Every try at an effort goes under the same identifier, its session's with the account's
  /// tag, so Health keeps one score whatever failed between a save and its relation.
  @Test func aRetriedEffortGoesUnderTheSameIdentifier() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 1)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await health.set(relating: .failed)

    await run(store, health)
    #expect(try store.effort(workoutId: w)?.relatedAt == nil)
    await health.set(relating: .written)
    await run(store, health)

    let id = "belay-effort-\(w)"
    #expect(healthEffortSyncId(w) == id)
    #expect(await health.relateTries == [id, id])
    #expect(await health.related.count == 1)
  }

  @Test func anEffortWithoutAWrittenWorkoutStaysOnThePhone() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 5)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await health.set(covered: true)

    await run(store, health)

    #expect(await health.related.isEmpty)
    #expect(try store.effort(workoutId: w)?.relatedAt == nil)
  }

  @Test func anEffortRefusedByHealthIsNotRelated() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 2)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await health.set(access: HealthAccess(available: true, workouts: .allowed, effort: .denied))

    await run(store, health)

    #expect(await health.saved.count == 1)
    #expect(await health.related.isEmpty)
  }

  @Test func healthOffStopsEverythingAndDeletesNothing() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()
    await run(store, health)
    let before = await health.calls

    try store.setHealthOn(false, now: now)
    try edit(store, w, at: 40, .removed(true))
    try finished(store, Fixture.id(50), start: 50, end: 80)
    await run(store, health)

    #expect(await health.calls == before)
    #expect(await health.deleted.isEmpty)
    // What was written is kept, so a later turn-on deletes it then.
    guard case .workout = try store.healthWritten()[sessionKey(w)] else {
      Issue.record("the record is kept")
      return
    }
  }

  /// Turned off while Health is writing, or off and on again: the plan of that run was made with
  /// the person's consent of before, so nothing more of it goes, not a write, a deletion or an
  /// effort.
  @Test(arguments: [false, true])
  func turnedOffMidRunNothingMoreGoes(onAgain: Bool) async throws {
    let store = try storeOn()
    let other = Fixture.id(40)
    try finished(store, w)
    try finished(store, other, start: 40, end: 70)
    let health = FakeHealth()
    await run(store, health)
    for id in [w, other] {
      try store.giveEffort(workoutId: id, floor: 3)
      try store.settleEffort(workoutId: id, at: Fixture.time(40))
    }
    try edit(store, w, at: 46, .ended(Fixture.time(45)))
    try edit(store, other, at: 80, .removed(true))
    let turnOff: @Sendable () throws -> Void = { [store] in
      try store.setHealthOn(false, now: Fixture.t0.addingTimeInterval(100 * 60))
      if onAgain { try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(101 * 60)) }
    }
    await health.during(save: turnOff)

    await run(store, health)

    #expect(await health.saved.count == 3)
    #expect(await health.deleted.isEmpty)
    #expect(await health.related.isEmpty)
  }

  @Test(arguments: [false, true])
  func turnedOffWhileAnEffortGoesNoOtherEffortGoes(onAgain: Bool) async throws {
    let store = try storeOn()
    let other = Fixture.id(40)
    try finished(store, w)
    try finished(store, other, start: 40, end: 70)
    let health = FakeHealth()
    await run(store, health)
    for id in [w, other] {
      try store.giveEffort(workoutId: id, floor: 3)
      try store.settleEffort(workoutId: id, at: Fixture.time(40))
    }
    await health.during(relate: { [store] in
      try store.setHealthOn(false, now: Fixture.t0.addingTimeInterval(100 * 60))
      if onAgain { try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(101 * 60)) }
    })

    await run(store, health)

    #expect(await health.related.count == 1)
  }

  @Test func turningOnAgainStartsFromThatMoment() throws {
    let store = try storeOn(at: 0)
    try store.setHealthOn(false, now: Fixture.t0.addingTimeInterval(60))
    try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(120))
    #expect(
      try store.healthSettings().turnedOnAt
        == Instant.milliseconds(Fixture.t0.addingTimeInterval(120)))
  }

  @Test func healthUnavailableDoesNothing() async throws {
    let store = try storeOn()
    try finished(store, w)
    let health = FakeHealth()
    await health.set(
      access: HealthAccess(available: false, workouts: .undetermined, effort: .undetermined))

    await run(store, health)

    #expect(await health.calls == 1)
    #expect(try store.healthWritten().isEmpty)
  }

  // The effort in Health mirrors the session's synced effort: written, replaced, deleted,
  // never read back.

  /// The server sends the session back with `floor` written at `minutes`, as a pull from another
  /// device would.
  private func pulled(_ store: AccountStore, _ id: String, effort floor: Int?, at minutes: Double)
    throws
  {
    var row = try #require(try store.history().workouts.first { $0.id == id })
    row.effort = floor
    row.effortAt = Fixture.time(minutes)
    try store.applyServer(sent: [], response: Fixture.response(workouts: [row]))
  }

  /// A session ended and written to Health, its effort settled at `floor` and related.
  private func related(_ store: AccountStore, _ health: FakeHealth, floor: Int) async throws {
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: floor)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    await run(store, health)
  }

  @Test func writesTheSyncedEffortAsTwiceItsFloor() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 2)

    let related = await health.related
    #expect(related.map(\.score) == [4])
    #expect(related.first?.effortSyncId == healthEffortSyncId(w))
    #expect(try store.effort(workoutId: w)?.relatedFloor == 2)
  }

  @Test func aPulledEffortReplacesTheScoreHealthHolds() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 2)

    try pulled(store, w, effort: 5, at: 50)
    await run(store, health)

    let related = await health.related
    #expect(related.map(\.score) == [4, 10])
    #expect(related.last?.effortSyncId == healthEffortSyncId(w))
    #expect(try store.effort(workoutId: w)?.relatedFloor == 5)
  }

  @Test func aClearedEffortDeletesTheScore() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 3)

    try pulled(store, w, effort: nil, at: 50)
    await run(store, health)
    await run(store, health)

    #expect(await health.deleted == [healthEffortSyncId(w)])
    #expect(await health.related.count == 1)
    let effort = try store.effort(workoutId: w)
    #expect(effort?.relatedFloor == nil && effort?.relatedAt == nil)
  }

  @Test func aSessionThisPhoneNeverWroteGetsNoScore() async throws {
    // Health went on after the session: its workout is not this phone's to write.
    let store = try storeOn(at: 60)
    try finished(store, w)
    try pulled(store, w, effort: 4, at: 50)
    let health = FakeHealth()

    await run(store, health)

    #expect(await health.saved.isEmpty)
    #expect(await health.related.isEmpty)
    #expect(await health.deleted.isEmpty)
  }

  @Test func deniedEffortAccessChangesNothingInTheStoreOrTheQueue() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 2)
    try pulled(store, w, effort: 4, at: 50)
    let before = (
      try store.history().workouts, try store.efforts(), try Fixture.changes(store)
    )
    await health.set(access: HealthAccess(available: true, workouts: .allowed, effort: .denied))

    await run(store, health)

    #expect(await health.related.count == 1)
    #expect(try store.history().workouts == before.0)
    #expect(try store.efforts() == before.1)
    #expect(try Fixture.changes(store) == before.2)
  }

  @Test func oneMoreRunWritesNothing() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 2)
    try pulled(store, w, effort: 3, at: 50)
    await run(store, health)
    let calls = (await health.related.count, await health.deleted.count, await health.saved.count)

    await run(store, health)

    #expect(await health.related.count == calls.0)
    #expect(await health.deleted.count == calls.1)
    #expect(await health.saved.count == calls.2)
  }


  private func effortChanges(_ store: AccountStore) throws -> [(floor: Int?, at: String)] {
    try Fixture.changes(store).compactMap {
      if case .workout(let c) = $0, case .effort(let floor) = c.edit { (floor, c.at) } else { nil }
    }
  }

  @Test func aPulledEffortOnASessionThisPhoneNeverSummarisedSurvivesTheNextLaunch() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try finished(store, w)
    try pulled(store, w, effort: 4, at: 50)
    await run(store, health)
    #expect(await health.related.map(\.score) == [8])

    try store.settleEndedEfforts(except: nil, at: Fixture.time(70))
    await run(store, health)

    #expect(try store.history().workouts.first { $0.id == w }?.effort == 4)
    #expect(try effortChanges(store).isEmpty)
    #expect(await health.deleted.isEmpty)
    #expect(await health.related.count == 1)
  }

  @Test func aSettledFloorWhoseSessionEndsAgainLaterIsQueuedOnceDatedAtThatEnd() throws {
    let store = try AccountStore.inMemory(userId: userId)
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    // The queue went out; the account sends the session back from before its effort, ended
    // again later.
    try store.writer.write { try $0.execute(sql: "DELETE FROM outbox") }
    var row = try #require(try store.history().workouts.first { $0.id == w })
    row.effort = nil
    row.effortAt = nil
    row.endedAt = Fixture.time(60)
    row.endedAtAt = Fixture.time(60)
    try store.applyServer(sent: [], response: Fixture.response(workouts: [row]))
    #expect(try store.history().workouts.first { $0.id == w }?.effort == nil)

    try store.settleEndedEfforts(except: nil, at: Fixture.time(70))
    try store.settleEndedEfforts(except: nil, at: Fixture.time(80))

    let queued = try effortChanges(store)
    #expect(queued.count == 1)
    #expect(queued.first?.floor == 3 && queued.first?.at == Fixture.time(60))
    #expect(try store.history().workouts.first { $0.id == w }?.effort == 3)
  }

  @Test func aFloorQueuedAgainAndRefusedIsNotQueuedAtTheNextLaunches() throws {
    let store = try AccountStore.inMemory(userId: userId)
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    try store.writer.write { try $0.execute(sql: "DELETE FROM outbox") }
    var row = try #require(try store.history().workouts.first { $0.id == w })
    row.effort = nil
    row.effortAt = nil
    try store.applyServer(sent: [], response: Fixture.response(workouts: [row]))
    try store.settleEndedEfforts(except: nil, at: Fixture.time(70))
    #expect(try effortChanges(store).count == 1)
    // The account refuses it: the change is gone and the session reverts to no effort.
    try store.writer.write { try $0.execute(sql: "DELETE FROM outbox") }
    try store.applyServer(sent: [], response: Fixture.response(workouts: [row]))
    #expect(try store.history().workouts.first { $0.id == w }?.effort == nil)

    for minutes in [80.0, 90, 100] {
      try store.settleEndedEfforts(except: nil, at: Fixture.time(minutes))
    }
    #expect(try effortChanges(store).isEmpty, "a refused change stays reverted")
  }

  @Test func aScoreRelatedBeforeItsFloorWasKeptIsNeitherWrittenAgainNorLeftBehind() async throws {
    let store = try storeOn()
    let health = FakeHealth()
    try await related(store, health, floor: 2)
    // A store from before the related floor was kept: the entry holds no such key.
    try await store.writer.write { db in
      guard var effort = try AccountStore.effort(db, workoutId: w) else { return }
      effort.relatedFloor = nil
      try db.execute(
        sql: "UPDATE efforts SET row = ? WHERE workoutId = ?", arguments: [Rows.encode(effort), w])
    }
    await run(store, health)
    #expect(await health.related.count == 1)

    try pulled(store, w, effort: 5, at: 50)
    await run(store, health)
    #expect(await health.related.map(\.score) == [4, 10])
  }
  @Test func v3OpensOnAFileTheV2SchemaMade() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let origin = URL(string: "https://belay.example")!
    let url = AccountStore.fileURL(userId: userId, origin: origin, in: folder)
    do {
      let old = try DatabasePool(path: url.path)
      try Schema.migrator.migrate(old, upTo: "v2")
      try old.write { db in
        try db.execute(sql: "INSERT INTO meta (key, value) VALUES ('cursor', '7')")
        try db.execute(
          sql: "INSERT INTO efforts (workoutId, row) VALUES (?, ?)",
          arguments: [
            w,
            try Rows.encode(SessionEffort(workoutId: w, floor: 4, settled: true, relatedAt: nil)),
          ])
      }
      // This step keeps the cursor; only v4 restarts the pull.
      try Schema.migrator.migrate(old, upTo: "v3")
      #expect(try old.read(AccountStore.cursor) == "7")
      try old.close()
    }
    let store = try AccountStore.open(userId: userId, origin: origin, in: folder)
    #expect(try store.cursor() == "0")
    #expect(try store.effort(workoutId: w)?.floor == 4)
    #expect(try store.healthSettings() == HealthSettings(on: false, turnedOnAt: nil))
    try store.recordHealthWritten(sessionKey(w), .removed(version: 3))
    #expect(try store.healthWritten() == [sessionKey(w): .removed(version: 3)])
  }

  // Weigh-ins: the day's weigh-in at 08:00 in Paris, under the account-tagged identifier.

  private func weighing(_ store: AccountStore, at minutes: Double = 0) -> BodyActions {
    BodyActions(
      store: store, now: { Fixture.t0.addingTimeInterval(minutes * 60) }, timeZone: Days.paris)
  }

  private var weighInsAllowed: HealthAccess {
    HealthAccess(available: true, workouts: .allowed, effort: .allowed, weighIns: .allowed)
  }

  @Test func weighInWrittenOnce() async throws {
    let store = try storeOn()
    try weighing(store).weigh(date: "2026-11-06", kg: 80.4)
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)

    await run(store, health)
    await run(store, health)

    let weighed = await health.weighed
    #expect(weighed.count == 1)
    #expect(weighed.first?.kg == 80.4)
    #expect(weighed.first?.at == Instant.milliseconds("2026-11-06T07:00:00.000Z"))
    #expect(weighed.first?.syncId == "belay-weighing-\(owner)-2026-11-06")
    #expect(try store.healthWritten()[weighingKey("2026-11-06")] != nil)
  }

  @Test func weighInSampleReplaced() async throws {
    let store = try storeOn()
    try weighing(store).weigh(date: "2026-11-06", kg: 80.4)
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    await run(store, health)

    try weighing(store, at: 5).weigh(date: "2026-11-06", kg: 80.1)
    await run(store, health)

    let weighed = await health.weighed
    #expect(weighed.count == 2)
    #expect(weighed.last?.kg == 80.1)
    #expect(weighed.last?.syncId == weighed.first?.syncId)
    #expect((weighed.last?.version ?? 0) > (weighed.first?.version ?? 0))
  }

  @Test func deletedDayDeleted() async throws {
    let store = try storeOn()
    try weighing(store).weigh(date: "2026-11-06", kg: 80.4)
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    await run(store, health)

    try weighing(store, at: 5).deleteWeight(date: "2026-11-06")
    await run(store, health)
    await run(store, health)

    #expect(await health.deleted == ["belay-weighing-\(owner)-2026-11-06"])
    guard case .removed = try store.healthWritten()[weighingKey("2026-11-06")] else {
      Issue.record("the record holds the removal")
      return
    }
  }

  @Test func weighInsWaitWhileWritingThemIsNotAllowed() async throws {
    let store = try storeOn()
    try weighing(store).weigh(date: "2026-11-06", kg: 80.4)
    let health = FakeHealth()

    await run(store, health)

    #expect(await health.weighed.isEmpty)
  }

  /// A request naming a type only to read takes back the right to write it: every request names
  /// every written type, and reads what the overlap check and the import need.
  @Test func requestNamesFullSet() {
    #expect(HealthAccessRequest.share == [.workouts, .effort, .bodyMass])
    #expect(HealthAccessRequest.read == [.workouts, .bodyMass, .stepCount])
  }

  /// Activities stay on the phone and the server: a run with Health fully allowed writes none.
  @Test func activityNeverWrittenToHealth() async throws {
    let store = try storeOn()
    try weighing(store).logActivity(
      ActivityInput(
        id: Fixture.id(40), date: "2026-11-06",
        fields: ActivityFields(type: "climbing", durationMin: 90, climbStyle: "boulder")))
    try weighing(store).logActivity(
      ActivityInput(
        id: Fixture.id(41), date: "2026-11-06",
        fields: ActivityFields(type: "cardio", durationMin: 30, cardioType: "run")))
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)

    await run(store, health)

    #expect(await health.saved.isEmpty)
    #expect(await health.weighed.isEmpty)
    #expect(await health.related.isEmpty)
    #expect(try store.healthWritten().isEmpty)
  }

  // The history: what was there before the switch went on goes to Health only once asked.

  /// A session ending 30 minutes in and a weigh-in the day before, then the switch on an hour in.
  private func historyBeforeTheSwitch() throws -> AccountStore {
    let store = try AccountStore.inMemory(userId: userId)
    try finished(store, w, end: 30)
    try weighing(store).weigh(date: "2026-11-05", kg: 80.4)
    try store.setHealthOn(true, now: Fixture.t0.addingTimeInterval(60 * 60))
    return store
  }

  @Test func anAskedHistoryWritesTheSessionsAndWeighInsFromBeforeTheSwitch() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)

    await run(store, health)
    #expect(await health.saved.isEmpty)
    #expect(await health.weighed.isEmpty)
    #expect(try store.healthSettings().history == .no)

    try store.askHealthHistory()
    #expect(try store.healthSettings().history == .asked)
    await run(store, health)

    #expect(await health.saved.map(\.syncId) == [sessionKey(w)])
    #expect(await health.weighed.map(\.syncId) == [weighingSyncId(owner: owner, date: "2026-11-05")])
  }

  @Test func theHistoryReadsSentOnceNothingIsLeft() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    try store.askHealthHistory()

    await run(store, health)
    #expect(try store.healthSettings().history == .sent)
    await run(store, health)

    #expect(try store.healthSettings().history == .sent)
    #expect(await health.saved.count == 1)
    #expect(await health.weighed.count == 1)
  }

  @Test func onlyDaysHeldElsewhereLeftWithWeighInsNotAllowedKeepTheHistoryAsked() async throws {
    let store = try historyBeforeTheSwitch()
    try store.recordHealthWritten(
      weighingSyncId(owner: ownerOf("local"), date: "2026-11-05"), .weighing(version: 1, kg: 80.4))
    let health = FakeHealth()
    try store.askHealthHistory()

    await run(store, health)

    #expect(await health.saved.count == 1)
    #expect(try store.healthSettings().history == .asked)
  }

  @Test func aFailedWriteKeepsTheHistoryAsked() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed, saving: .failed)
    try store.askHealthHistory()

    await run(store, health)
    #expect(try store.healthSettings().history == .asked)

    await health.set(saving: .written)
    await run(store, health)
    #expect(try store.healthSettings().history == .sent)
  }

  @Test func aRefusedTypeKeepsTheHistoryAsked() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed, saving: .denied)
    try store.askHealthHistory()

    await run(store, health)

    #expect(try store.healthSettings().history == .asked)
  }

  @Test func aRefusedWeighInTypeKeepsTheHistoryAsked() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed, weighing: .denied)
    try store.askHealthHistory()

    await run(store, health)

    #expect(await health.saved.count == 1)
    #expect(try store.healthSettings().history == .asked)
  }

  @Test func anUnavailableHealthKeepsTheHistoryAsked() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed, saving: .unavailable)
    try store.askHealthHistory()

    await run(store, health)

    #expect(try store.healthSettings().history == .asked)
  }

  @Test func aRemovalWhoseEffortStaysInHealthKeepsTheHistoryAsked() async throws {
    let store = try storeOn()
    try finished(store, w)
    try store.giveEffort(workoutId: w, floor: 3)
    try store.settleEffort(workoutId: w, at: Fixture.time(40))
    let health = FakeHealth()
    await run(store, health)
    try edit(store, w, at: 40, .removed(true))
    await health.set(deleting: [healthEffortSyncId(w): .failed])
    try store.askHealthHistory()

    await run(store, health)
    #expect(try store.healthSettings().history == .asked)

    await health.set(deleting: [:])
    await run(store, health)
    #expect(try store.healthSettings().history == .sent)
  }

  @Test func aHistoryRunCutShortSavesEachObjectOnceAndReadsSent() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    try store.askHealthHistory()
    await health.during(save: { withUnsafeCurrentTask { $0?.cancel() } })

    await Task { await run(store, health) }.value
    #expect(try store.healthSettings().history == .asked)

    await run(store, health)

    let ids = await health.saved.map(\.syncId) + health.weighed.map(\.syncId)
    #expect(
      Set(ids) == [sessionKey(w), weighingSyncId(owner: owner, date: "2026-11-05")])
    #expect(ids.count == 2)
    #expect(try store.healthSettings().history == .sent)
  }

  @Test func aSwitchTurnedOffAndOnResetsTheHistory() async throws {
    let store = try historyBeforeTheSwitch()
    try store.askHealthHistory()
    try store.setHealthOn(false, now: now)
    try store.setHealthOn(true, now: now)
    #expect(try store.healthSettings().history == .no)

    // Cycled while the run writes: the run stops, and the new turn-on's history is not sent.
    try store.askHealthHistory()
    let health = FakeHealth()
    await health.during(save: {
      try store.setHealthOn(false, now: Fixture.t0)
      try store.setHealthOn(true, now: Fixture.t0)
      try store.askHealthHistory()
    })
    await run(store, health)
    #expect(try store.healthSettings().history == .asked)
  }

  @Test func theHistoryIsAskedOnlyWhileTheSwitchIsOn() throws {
    let store = try AccountStore.inMemory(userId: userId)
    try store.askHealthHistory()
    #expect(try store.healthSettings().history == .no)
  }

  @Test func aRecordFromBeforeReadsAsNotSent() throws {
    let json = Data(#"{"on":true,"turnedOnAt":1}"#.utf8)
    #expect(try Rows.decode(HealthSettings.self, json).history == .no)
  }

  @MainActor @Test func theRunPublishesItsProgressThenNone() async throws {
    let store = try historyBeforeTheSwitch()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    try store.askHealthHistory()
    let seen = Seen()

    await runHealth(
      store: store, writer: health, owner: owner, now: now, timeZone: Days.paris,
      progress: { seen.values.append($0) })

    #expect(
      seen.values == [
        HealthProgress(done: 0, total: 2), HealthProgress(done: 1, total: 2),
        HealthProgress(done: 2, total: 2), nil,
      ])
  }

  @MainActor @Test func theRunsShowNoProgressOnceIdle() async throws {
    let store = try historyBeforeTheSwitch()
    try store.askHealthHistory()
    let health = FakeHealth()
    await health.set(access: weighInsAllowed)
    let runs = HealthRuns(writer: health, now: { [now] in now })
    runs.trigger(store: store, owner: owner)
    await runs.idle()
    #expect(runs.sending == nil)
    #expect(try store.healthSettings().history == .sent)
  }

  @MainActor @Test func undeterminedWeighInsWithRowsBeforeTheSwitchKeepTheHistoryAsked()
    async throws
  {
    let store = try historyBeforeTheSwitch()
    try store.askHealthHistory()
    let health = FakeHealth()
    let runs = HealthRuns(writer: health, now: { [now] in now })
    runs.trigger(store: store, owner: owner)
    await runs.idle()
    #expect(runs.sending == nil)
    #expect(try store.healthSettings().history == .asked)
  }

  @MainActor @Test func withoutAnAskedHistoryNoProgressIsShown() async throws {
    let store = try storeOn()
    try finished(store, w)
    let seen = Seen()

    await runHealth(
      store: store, writer: FakeHealth(), owner: owner, now: now, timeZone: Days.paris,
      progress: { seen.values.append($0) })

    #expect(seen.values.allSatisfy { $0 == nil })
  }

  @Test func anUnknownWrittenStateIsRefused() {
    let json = Data(#"{"state":"lost","version":1}"#.utf8)
    #expect(throws: DecodingError.self) { try Rows.decode(HealthWritten.self, json) }
  }
}

@MainActor private final class Seen {
  var values: [HealthProgress?] = []
}
