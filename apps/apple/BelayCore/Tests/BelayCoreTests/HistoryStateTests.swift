import Foundation
import Testing

@testable import BelayCore

// Historique: the sessions kept and ended, newest first, grouped by week from Monday on the local
// day; and a past session's exercises with their sets.

@Suite struct HistoryStateTests {
  static let zones = [
    "Europe/Paris", "America/Los_Angeles", "Asia/Tokyo", "Pacific/Kiritimati", "UTC",
  ]

  // MARK: Weeks

  /// A Sunday night and the Monday after fall in two weeks in every zone, across Europe's clock
  /// change (25 October) and America's (1 November).
  @Test(arguments: zones)
  func weeksStartOnMondayAcrossClockChanges(zone: String) {
    let tz = TimeZone(identifier: zone)!
    let starts = [
      "2026-10-25T23:30", "2026-10-26T00:30", "2026-11-01T23:30", "2026-11-02T00:30",
    ]
    let workouts = starts.enumerated().map { i, text in
      Days.workout("w\(i)", "A", Days.a, start: Days.at(text, tz))
    }
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), now: Days.at("2026-11-04T12:00", tz),
      timeZone: tz)
    #expect(weeks.map(\.start) == ["2026-11-02", "2026-10-26", "2026-10-19"])
    #expect(weeks.map(\.end) == ["2026-11-08", "2026-11-01", "2026-10-25"])
    #expect(weeks.map(\.isCurrent) == [true, false, false])
    #expect(weeks.map { $0.rows.map(\.workoutId) } == [["w3"], ["w2", "w1"], ["w0"]])
    #expect(weeks.map(\.count) == [1, 2, 1])
    #expect(weeks.map(\.durationMs) == [50, 100, 50].map { $0 * 60_000 })
    #expect(weeks[1].rows.map(\.day) == ["2026-11-01", "2026-10-26"])
    #expect(weeks.map(\.id) == weeks.map(\.start))
  }

  /// A session logged afterwards starts at noon on its day and keeps its length, so it lands on
  /// that day in every zone, even one that ends now in the morning.
  @Test(arguments: zones)
  func aSessionLoggedAfterwardsSitsOnItsDay(zone: String) {
    let tz = TimeZone(identifier: zone)!
    let now = Days.at("2026-11-12T09:30", tz)
    let workouts = [("2026-11-10", 75, "past"), ("2026-11-12", 90, "today")].map {
      day, minutes, id in
      let times = loggedTimes(date: day, minutes: minutes, now: now, timeZone: tz)
      var w = Days.workout(id, "A", Days.a, start: Instant.date(times.startedAt)!)
      w.endedAt = times.endedAt
      return w
    }
    let rows = historyWeeks(History(workouts: workouts, sets: []), now: now, timeZone: tz)
      .flatMap(\.rows)
    #expect(rows.map(\.workoutId) == ["today", "past"])
    #expect(rows.map(\.day) == ["2026-11-12", "2026-11-10"])
    #expect(rows.map(\.durationMs) == [90, 75].map { $0 * 60_000 })
  }

  /// Removed sessions and the one still open are not history; a week left with none is not shown.
  @Test func removedAndOpenLeftOut() {
    let workouts = [
      Days.workout("kept", "A", Days.a, start: Days.at("2026-11-10T10:00")),
      Days.workout("gone", "B", Days.b, start: Days.at("2026-11-11T10:00"), removed: true),
      Days.workout("open", "C", Days.c, start: Days.at("2026-11-12T09:00"), minutes: nil),
      Days.workout("goneWeek", "A", Days.a, start: Days.at("2026-11-03T10:00"), removed: true),
    ]
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), now: Days.at("2026-11-12T10:00"),
      timeZone: Days.paris)
    #expect(weeks.map { $0.rows.map(\.workoutId) } == [["kept"]])
  }

  /// Two sessions started at the same instant keep one order on every device: the greater id
  /// first, whatever order the store gives them in.
  @Test func sameInstantByGreaterId() {
    let start = Days.at("2026-11-10T10:00")
    let a = Days.workout("w-a", "A", Days.a, start: start)
    let b = Days.workout("w-b", "B", Days.b, start: start)
    for workouts in [[a, b], [b, a]] {
      let weeks = historyWeeks(
        History(workouts: workouts, sets: []), now: Days.at("2026-11-12T10:00"),
        timeZone: Days.paris)
      #expect(weeks.map { $0.rows.map(\.workoutId) } == [["w-b", "w-a"]])
    }
  }

  /// « Cette semaine » only for the week holding today; an earlier week alone is not current.
  @Test func onlyThisWeekIsCurrent() {
    let old = Days.workout("w1", "A", Days.a, start: Days.at("2026-11-03T10:00"))
    let weeks = historyWeeks(
      History(workouts: [old], sets: []), now: Days.at("2026-11-12T10:00"),
      timeZone: Days.paris)
    #expect(weeks.map(\.isCurrent) == [false])
    #expect(historyWeeks(History(workouts: [], sets: []), now: .now, timeZone: .gmt).isEmpty)
  }

  /// Each row carries its session, its length, its volume (the summary's) and the effort only
  /// when this phone holds a floor for it.
  @Test func rowFigures() {
    var w = Days.workout("w1", "B", Days.b, start: Days.at("2026-11-10T10:00"))
    w.effort = 4
    let other = Days.workout("w2", "A", Days.a, start: Days.at("2026-11-09T10:00"))
    let sets = [
      Days.set("s1", "w1", kg: 100, reps: 5), Days.set("s2", "w1", slot: 1, kg: 40, reps: 10),
      Days.set("s0", "w1", position: 0, kg: 60, reps: 5), Days.set("sx", "w1", position: 4, removed: true),
      Days.set("t1", "w1", slot: 1, position: 4, kg: 0, reps: nil, seconds: 30),
    ]
    let weeks = historyWeeks(
      History(workouts: [w, other], sets: sets),
      now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    let rows = weeks[0].rows
    #expect(
      rows[0]
        == HistoryRow(
          workoutId: "w1", code: "B", name: "Name B", sessionId: Days.b, day: "2026-11-10",
          startedAt: w.startedAt, durationMs: 50 * 60_000, volumeKg: 900, effort: 4))
    #expect(rows[1].effort == nil && rows[1].volumeKg == 0)
  }

  // MARK: Activities

  /// On one day the sessions come first, newest first, then the day's activities in the order
  /// they were written; the days run newest first across both.
  @Test func activitiesFollowTheDaysSessions() {
    let workouts = [
      Days.workout("morning", "A", Days.a, start: Days.at("2026-11-10T08:00")),
      Days.workout("evening", "B", Days.b, start: Days.at("2026-11-10T18:00")),
      Days.workout("monday", "C", Days.c, start: Days.at("2026-11-09T18:00")),
    ]
    let activities = [
      activity("climb", on: "2026-11-10"), activity("run", on: "2026-11-10", kind: "cardio"),
      activity("later", on: "2026-11-11"), activity("monday-ride", on: "2026-11-09", kind: "cardio"),
    ]
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), activities: activities,
      now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    #expect(
      weeks.map { $0.items.map(\.id) } == [[
        "activity-later", "session-evening", "session-morning", "activity-climb", "activity-run",
        "session-monday", "activity-monday-ride",
      ]])
    #expect(weeks[0].rows.map(\.workoutId) == ["evening", "morning", "monday"])
  }

  /// A week holding only activities still shows, in its place among the weeks, at 0 sessions.
  @Test func weekOfActivitiesOnlyListed() {
    let workouts = [
      Days.workout("now", "A", Days.a, start: Days.at("2026-11-10T10:00")),
      Days.workout("old", "A", Days.a, start: Days.at("2026-10-20T10:00")),
    ]
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), activities: [activity("climb", on: "2026-11-04")],
      now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    #expect(weeks.map(\.start) == ["2026-11-09", "2026-11-02", "2026-10-19"])
    #expect(weeks[1].items == [.activity(activity("climb", on: "2026-11-04"))])
    #expect(weeks[1].count == 0 && weeks[1].durationMs == 0 && weeks[1].rows.isEmpty)
    #expect(weeks.map(\.isCurrent) == [true, false, false])
  }

  /// The week's line counts its sessions and their length only: an activity adds to neither.
  @Test func weekLineCountsSessionsOnly() {
    let workouts = [
      Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00")),
      Days.workout("w2", "B", Days.b, start: Days.at("2026-11-11T10:00")),
    ]
    let activities = [
      activity("a1", on: "2026-11-10", minutes: 90), activity("a2", on: "2026-11-12", kind: "cardio"),
    ]
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), activities: activities,
      now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    #expect(weeks.count == 1 && weeks[0].items.count == 4)
    #expect(weeks[0].count == 2)
    #expect(weeks[0].durationMs == 100 * 60_000)
  }

  /// A removed activity is not history, and a week it alone held is not shown.
  @Test func removedActivityLeft() {
    let workouts = [Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00"))]
    let activities = [
      activity("gone", on: "2026-11-10", removed: true), activity("goneWeek", on: "2026-11-03", removed: true),
      activity("kept", on: "2026-11-11"),
    ]
    let weeks = historyWeeks(
      History(workouts: workouts, sets: []), activities: activities,
      now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    #expect(weeks.map { $0.items.map(\.id) } == [["activity-kept", "session-w1"]])
  }

  private func activity(
    _ id: String, on date: String, kind: String = "climbing", minutes: Int = 60, removed: Bool = false
  ) -> ActivityRow {
    ActivityRow(
      id: id, date: date, kind: kind, durationMin: minutes, cardioType: kind == "cardio" ? "bike" : nil,
      climbStyle: kind == "climbing" ? "boulder" : nil, climbRuns: nil, climbGrade: nil, climbColor: nil,
      fieldsAt: "2026-11-01T00:00:00.000Z", removed: removed, removedAt: nil)
  }

  /// Years of sessions group in time that grows with their number: ten times the sessions take
  /// under twenty times as long (about ten when linear, a hundred when each session meets every
  /// other). Measured as a ratio of this thread's processor time, the best of five runs each, so a
  /// loaded machine slows both sides alike and the other suites running beside it count for nothing.
  @Test func thousandSessionsGroupInLinearTime() {
    let hundred = sessions(100)
    let thousand = sessions(1_000)
    var weeks: [HistoryWeek] = []
    func best(_ history: History) -> Duration {
      (0..<5).map { _ in
        threadTime {
          weeks = historyWeeks(history, now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
        }
      }.min()!
    }
    let small = best(hundred)
    #expect(weeks.reduce(0) { $0 + $1.count } == 100)
    let large = best(thousand)
    #expect(weeks.reduce(0) { $0 + $1.count } == 1_000)
    let ratio = large / small
    #expect(ratio < 20, "1 000 sessions took \(large), 100 took \(small)")
  }

  /// `count` sessions two days apart from January 2020, 3 sets each, in no order.
  private func sessions(_ count: Int) -> History {
    let start = Days.at("2020-01-06T10:00")
    var workouts: [WorkoutRow] = []
    var sets: [SetRow] = []
    for i in 0..<count {
      let id = "w\(i)"
      workouts.append(Days.workout(id, "A", Days.a, start: start.addingTimeInterval(Double(i) * 172_800)))
      for k in 0..<3 { sets.append(Days.set("\(id)-\(k)", id, position: Bounds.maxWarmups + k)) }
    }
    return History(workouts: workouts.shuffled(), sets: sets.shuffled())
  }

  private func threadTime(_ body: () -> Void) -> Duration {
    var from = timespec()
    var to = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &from)
    body()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &to)
    return .seconds(to.tv_sec - from.tv_sec) + .nanoseconds(to.tv_nsec - from.tv_nsec)
  }

  /// The history reads a session's effort from its row, so one given on another device shows
  /// on this phone, in the week's row and in the past session alike.
  @Test func anEffortGivenOnAnotherDeviceShows() throws {
    var w = Days.workout("w1", "B", Days.b, start: Days.at("2026-11-10T10:00"))
    w.effort = 3
    w.effortAt = Instant.string(Days.at("2026-11-10T11:00"))
    let history = History(workouts: [w], sets: [])
    let weeks = historyWeeks(history, now: Days.at("2026-11-12T10:00"), timeZone: Days.paris)
    #expect(weeks.first?.rows.first?.effort == 3)
    #expect(try #require(pastSession(history, workoutId: "w1")).effort == 3)
  }

  // MARK: A past session

  /// The exercises in plan order, each with its warm-ups first, then its work sets in order; a
  /// removed set is not shown.
  @Test func pastSessionInPlanOrderWarmupsFirst() throws {
    let sets = [
      Days.set("b1", "w1", slot: 1, position: 3, kg: 40, reps: 10),
      Days.set("a2", "w1", position: 4, kg: 100, reps: 5),
      Days.set("a1", "w1", position: 3, kg: 100, reps: 5),
      Days.set("m2", "w1", position: 1, kg: 60, reps: 5),
      Days.set("m1", "w1", position: 0, kg: 40, reps: 5),
      Days.set("ax", "w1", position: 5, removed: true),
      Days.set("other", "w2", position: 3),
    ]
    var w = Days.workout("w1", "B", Days.b, start: Days.at("2026-11-10T10:00"))
    w.effort = 2
    let past = try #require(pastSession(History(workouts: [w], sets: sets), workoutId: "w1"))
    #expect(past.workoutId == "w1" && past.code == "B" && past.name == "Name B")
    #expect(past.startedAt == w.startedAt)
    #expect(past.durationMs == 50 * 60_000 && past.workSets == 3 && past.volumeKg == 1_400)
    #expect(past.effort == 2)
    #expect(past.exercises.map(\.slotIndex) == [0, 1])
    #expect(past.exercises.map(\.exerciseId) == [Fixture.slot.exerciseId, Days.bench.exerciseId])
    #expect(past.exercises[0].sets.map(\.setId) == ["m1", "m2", "a1", "a2"])
    #expect(past.exercises[0].sets.map(\.warmup) == [true, true, false, false])
    #expect(past.exercises[0].sets.map(\.number) == [1, 2, 1, 2])
    #expect(past.exercises[1].sets.map(\.setId) == ["b1"])
  }

  /// A slot replaced during the session shows each exercise apart, in the order first done, each
  /// with its own sets counted from 1: the replacement's sets never read as the first exercise's.
  @Test func pastSessionReplacedSlotKeepsEachExercise() throws {
    let w = Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00"))
    var press = Days.set("y1", "w1", position: 5, kg: 200, reps: 10)
    press.exerciseId = "belay:leg-press"
    var pressWarmup = Days.set("y0", "w1", position: 2, kg: 100, reps: 5)
    pressWarmup.exerciseId = "belay:leg-press"
    let sets = [
      press, pressWarmup,
      Days.set("x2", "w1", position: 4, kg: 100, reps: 5),
      Days.set("x1", "w1", position: 3, kg: 100, reps: 5),
      Days.set("m1", "w1", position: 0, kg: 40, reps: 5),
      Days.set("b1", "w1", slot: 1, position: 3, kg: 40, reps: 10),
    ]
    let past = try #require(pastSession(History(workouts: [w], sets: sets), workoutId: "w1"))
    #expect(past.exercises.map(\.slotIndex) == [0, 0, 1])
    #expect(
      past.exercises.map(\.exerciseId)
        == [Fixture.slot.exerciseId, "belay:leg-press", Days.bench.exerciseId])
    #expect(Set(past.exercises.map(\.id)).count == 3)
    #expect(past.exercises[0].sets.map(\.setId) == ["m1", "x1", "x2"])
    #expect(past.exercises[0].sets.map(\.number) == [1, 1, 2])
    #expect(past.exercises[1].sets.map(\.setId) == ["y0", "y1"])
    #expect(past.exercises[1].sets.map(\.number) == [1, 1])
    #expect(past.exercises[1].sets.map(\.weightKg) == [100, 200])
  }

  /// A timed set reads in seconds; an exercise with no set left is not shown.
  @Test func pastSessionTimedAndEmptyExercises() throws {
    let w = Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00"))
    let sets = [Days.set("t1", "w1", slot: 1, kg: 0, reps: nil, seconds: 30)]
    let past = try #require(pastSession(History(workouts: [w], sets: sets), workoutId: "w1"))
    #expect(past.exercises.map(\.slotIndex) == [1])
    #expect(past.exercises[0].sets[0].seconds == 30 && past.exercises[0].sets[0].reps == nil)
    #expect(past.effort == nil)
  }

  /// A work set removed between two others leaves no gap: the ones shown count 1, 2.
  @Test func pastSessionNumbersTheSetsShown() throws {
    let w = Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00"))
    let sets = [
      Days.set("m1", "w1", position: 0, kg: 40, reps: 5),
      Days.set("m2", "w1", position: 1, kg: 40, reps: 5, removed: true),
      Days.set("m3", "w1", position: 2, kg: 40, reps: 5),
      Days.set("a1", "w1", position: 3, kg: 100, reps: 5, removed: true),
      Days.set("a2", "w1", position: 4, kg: 100, reps: 5),
      Days.set("a3", "w1", position: 5, kg: 100, reps: 5),
    ]
    let past = try #require(pastSession(History(workouts: [w], sets: sets), workoutId: "w1"))
    #expect(past.exercises[0].sets.map(\.setId) == ["m1", "m3", "a2", "a3"])
    #expect(past.exercises[0].sets.map(\.number) == [1, 2, 1, 2])
  }

  /// Only a session kept and ended opens: not one removed, still open or unknown.
  @Test func pastSessionOnlyWhenKeptAndEnded() {
    let removed = Days.workout("w1", "A", Days.a, start: Days.at("2026-11-10T10:00"), removed: true)
    let open = Days.workout("w2", "A", Days.a, start: Days.at("2026-11-12T09:00"), minutes: nil)
    let h = History(workouts: [removed, open], sets: [])
    #expect(pastSession(h, workoutId: "w1") == nil)
    #expect(pastSession(h, workoutId: "w2") == nil)
    #expect(pastSession(h, workoutId: "none") == nil)
  }
}
