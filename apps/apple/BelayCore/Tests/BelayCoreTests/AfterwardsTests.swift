import Foundation
import GRDB
import Testing

@testable import BelayCore

// A session logged afterwards: its times, the changes it writes and the sheet's defaults, checked
// over the cases the web's editor computed (`pnpm vectors`); then the action, one write of the
// store that leaves an open session alone.

private struct AfterwardsFile: Decodable, Sendable {
  struct Times: Decodable, Sendable, Equatable {
    let startedAt: String
    let endedAt: String
  }
  struct TimesCase: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let timeZone: String
    let date: String
    let minutes: Int
    let now: String
    let result: Times
    var testDescription: String { name }
  }
  struct ChangesCase: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let timeZone: String
    let id: String
    let session: LetteredTemplate
    let plan: [Slot]
    let date: String
    let minutes: Int
    let now: String
    let sets: [AfterwardsSet]
    let result: [Change]?
    var testDescription: String { name }
  }
  struct DefaultsCase: Decodable, Sendable, CustomTestStringConvertible {
    struct Result: Decodable, Sendable, Equatable {
      let code: String
      let minutes: Int
    }
    let name: String
    let timeZone: String
    let stored: StoredPrograms
    let workouts: [WorkoutRow]
    let today: String
    let result: Result
    var testDescription: String { name }
  }
  let times: [TimesCase]
  let changes: [ChangesCase]
  let defaults: [DefaultsCase]
}

private let file: AfterwardsFile = try! load("afterwards")

@Suite struct AfterwardsTests {
  // MARK: The rule, against the web

  @Test(arguments: file.times)
  fileprivate func startsAtNoonAndEndsNowAtTheLatest(_ c: AfterwardsFile.TimesCase) throws {
    let times = loggedTimes(
      date: c.date, minutes: c.minutes, now: try #require(Instant.date(c.now)),
      timeZone: try #require(TimeZone(identifier: c.timeZone)))
    #expect(AfterwardsFile.Times(startedAt: times.startedAt, endedAt: times.endedAt) == c.result)
  }

  @Test("writes the same changes as the web for every vector", arguments: file.changes)
  fileprivate func writesTheSameChangesAsTheWeb(_ c: AfterwardsFile.ChangesCase) throws {
    let changes = afterwardsChanges(
      id: c.id, session: c.session, plan: c.plan, date: c.date, minutes: c.minutes, sets: c.sets,
      now: try #require(Instant.date(c.now)),
      timeZone: try #require(TimeZone(identifier: c.timeZone)))
    #expect(changes == c.result)
  }

  @Test("offers the web's next session and estimate", arguments: file.defaults)
  fileprivate func offersTheWebsDefaults(_ c: AfterwardsFile.DefaultsCase) throws {
    let tz = try #require(TimeZone(identifier: c.timeZone))
    let next = try #require(
      plannedNext(
        c.workouts, programs: c.stored, rotation: rotationOf(c.stored), today: c.today,
        timeZone: tz))
    let minutes = min(480, estimatedMinutes(planFor(next, activities: [], date: c.today)))
    #expect(AfterwardsFile.DefaultsCase.Result(code: next.code, minutes: minutes) == c.result)
  }

  // MARK: The action

  let store: AccountStore
  let actions: HistoryActions
  /// The clock of the action: an evening, well after noon on the days logged.
  static let now = Instant.date("2026-11-12T19:00:00.000Z")!
  static let day = "2026-11-10"

  init() throws {
    store = try AccountStore.inMemory(userId: "u1")
    actions = HistoryActions(store: store, now: { Self.now })
  }

  private var sessionA: LetteredTemplate { rotationOf(Seed.programs)[0] }

  private func sets(_ count: Int) -> [AfterwardsSet] {
    (0..<count).map { i in
      AfterwardsSet(
        id: UUIDv7.make(at: Self.now), slotIndex: 0, position: 3 + i,
        exerciseId: sessionA.slots[0].exerciseId, weightKg: 40, reps: 8, seconds: nil, rir: 2)
    }
  }

  private func queued() throws -> [Change] { try store.outbox(limit: nil).map(\.change) }

  @Test("writes the session, its sets and its end, in that order")
  func writesTheSessionItsSetsAndItsEnd() throws {
    let id = try actions.logAfterwards(code: "A", date: Self.day, minutes: 60, sets: sets(2))
    let kinds = try queued().map { change -> String in
      switch change {
      case .workout(let w):
        if case .start = w.edit { return "start" }
        if case .ended = w.edit { return "ended" }
        return "workout"
      case .set(let s): return s.workoutId == id ? "set" : "other"
      default: return "other"
      }
    }
    #expect(kinds == ["start", "set", "set", "ended"])
  }

  /// A session with no set is refused: Health leaves it out and the history would show an empty
  /// card.
  @Test("an empty session writes nothing")
  func anEmptySessionWritesNothing() throws {
    #expect(throws: AfterwardsError.noSet) {
      try actions.logAfterwards(code: "A", date: Self.day, minutes: 30, sets: [])
    }
    #expect(try queued().isEmpty)
  }

  @Test("the rule gives no changes for a session with no set")
  func theRuleGivesNoChangesWithNoSet() throws {
    let session = try #require(file.changes.first).session
    #expect(
      afterwardsChanges(
        id: "x", session: session, plan: [], date: Self.day, minutes: 30, sets: [], now: Date(),
        timeZone: .current) == nil)
  }

  @Test("a set off bounds writes nothing")
  func aSetOffBoundsWritesNothing() throws {
    var bad = sets(2)
    bad[1].reps = 101
    #expect(throws: AfterwardsError.invalidSet) {
      try actions.logAfterwards(code: "A", date: Self.day, minutes: 30, sets: bad)
    }
    #expect(try queued().isEmpty)
  }

  @Test("a session not in the rotation writes nothing")
  func aSessionNotInTheRotationWritesNothing() throws {
    #expect(throws: AfterwardsError.noSuchSession) {
      try actions.logAfterwards(code: "Z", date: Self.day, minutes: 30, sets: sets(1))
    }
    #expect(try queued().isEmpty)
  }

  @Test("all of the session is queued in one write, or none of it")
  func allOrNothing() throws {
    try store.writer.write { db in
      try db.execute(
        sql: """
          CREATE TEMP TRIGGER fail_sets BEFORE INSERT ON sets
          BEGIN SELECT RAISE(ABORT, 'disk full'); END
          """)
    }
    #expect(throws: (any Error).self) {
      try actions.logAfterwards(code: "A", date: Self.day, minutes: 30, sets: sets(2))
    }
    #expect(try queued().isEmpty)
    #expect(try store.history().workouts.isEmpty)
  }

  @Test("a session open on this device stays open and active")
  func aSessionOpenStaysOpenAndActive() throws {
    let open = Fixture.id(0)
    _ = try store.startWorkout(Fixture.start(open), now: Fixture.t0)
    let active = try store.writer.read { try Rows.single(ActiveSession.self, $0, "activeSession") }
    #expect(active?.workoutId == open)

    let id = try actions.logAfterwards(code: "B", date: Self.day, minutes: 45, sets: sets(1))

    #expect(
      try store.writer.read { try Rows.single(ActiveSession.self, $0, "activeSession") } == active)
    let workouts = try store.history().workouts
    #expect(workouts.first { $0.id == open }?.endedAt == nil)
    #expect(workouts.first { $0.id == id }?.endedAt != nil)
  }

  @Test("the session shows in the history on its day")
  func theSessionShowsInTheHistoryOnItsDay() throws {
    let tz = TimeZone.current
    let id = try actions.logAfterwards(code: "A", date: Self.day, minutes: 60, sets: sets(2))
    let weeks = historyWeeks(try store.history(), now: Self.now, timeZone: tz)
    let row = try #require(weeks.flatMap(\.rows).first { $0.workoutId == id })
    #expect(row.day == Self.day)
    #expect(row.code == "A")
    #expect(row.durationMs == 60 * 60_000)
    #expect(row.volumeKg == 2 * 40 * 8)
  }
}
