import Foundation
import GRDB
import Testing

@testable import BelayCore

// A program's rhythm: the week proposed on switching to fixed days, checked over the cases the
// web computed (`pnpm vectors`); then the schedule write, one change or none, against what the
// sheet opened on so a schedule synced in meanwhile is never overwritten by an untouched sheet.

private struct RhythmFile: Decodable, Sendable {
  struct Proposal: Decodable, Sendable, Equatable {
    let days: [String?]
    let learned: Bool
  }
  struct ProposeCase: Decodable, Sendable, CustomTestStringConvertible {
    let name: String
    let timeZone: String
    let workouts: [WorkoutRow]
    let rotation: [LetteredTemplate]
    let today: String
    let activeAt: String?
    let result: Proposal
    var testDescription: String { name }
  }
  let proposeWeek: [ProposeCase]
}

private let file: RhythmFile = try! load("rhythm")

@Suite struct RhythmTests {
  // MARK: The proposed week, against the web

  @Test("proposes the web's week for every vector", arguments: file.proposeWeek)
  fileprivate func proposesTheWebsWeek(_ c: RhythmFile.ProposeCase) throws {
    let proposal = proposeWeek(
      c.workouts, rotation: c.rotation, today: c.today, activeAt: c.activeAt,
      timeZone: try #require(TimeZone(identifier: c.timeZone)))
    #expect(RhythmFile.Proposal(days: proposal.days, learned: proposal.learned) == c.result)
  }

  // MARK: The schedule write

  let store: AccountStore
  let actions: HistoryActions
  static let now = Instant.date("2026-11-12T19:00:00.000Z")!
  let program = Seed.programs.activeId!

  init() throws {
    store = try AccountStore.inMemory(userId: "u1")
    actions = HistoryActions(store: store, now: { Self.now })
  }

  private var rotation: [LetteredTemplate] { rotationOf(Seed.programs) }
  private var stored: Schedule { Seed.programs.programs.first { $0.id == program }!.schedule }

  private func queued() throws -> [Change] { try store.outbox(limit: nil).map(\.change) }

  private func live() throws -> Schedule {
    try store.programs().programs.first { $0.id == program }!.schedule
  }

  /// Monday the first session, Wednesday the second.
  private var mondayWednesday: Schedule {
    Schedule(
      mode: .fixed,
      days: [rotation[0].sessionId, nil, rotation[1].sessionId, nil, nil, nil, nil])
  }

  /// A newer schedule from another device, applied as a sync would.
  private func syncIn(_ schedule: Schedule) throws {
    let row = ProgramRow(
      id: program, name: nil, nameAt: nil, schedule: schedule,
      scheduleAt: "2026-11-12T18:00:00.000Z", removed: false, removedAt: nil)
    try store.applyServer(sent: [], response: Fixture.response(programs: [row]))
  }

  @Test("writes one schedule change")
  func writesOneScheduleChange() throws {
    let opened = stored
    #expect(try actions.setSchedule(programId: program, schedule: mondayWednesday, opened: opened))
    let changes = try queued()
    #expect(
      changes == [
        .program(
          ProgramChange(id: program, at: Instant.string(Self.now), edit: .schedule(mondayWednesday))
        )
      ])
    #expect(try live() == mondayWednesday)
  }

  @Test("the same schedule as opened writes nothing")
  func theSameScheduleWritesNothing() throws {
    try syncIn(mondayWednesday)
    #expect(
      try !actions.setSchedule(
        programId: program, schedule: mondayWednesday, opened: mondayWednesday))
    #expect(try queued().isEmpty)
  }

  @Test("an untouched save keeps a schedule synced meanwhile")
  func anUntouchedSaveKeepsASyncedSchedule() throws {
    let opened = stored
    try syncIn(mondayWednesday)
    #expect(try !actions.setSchedule(programId: program, schedule: opened, opened: opened))
    #expect(try queued().isEmpty)
    #expect(try live() == mondayWednesday)
  }

  @Test("back in rotation the stored days stay")
  func backInRotationTheStoredDaysStay() throws {
    try syncIn(mondayWednesday)
    let draft = Schedule(mode: .rotation, days: Array(repeating: nil, count: 7))
    #expect(try actions.setSchedule(programId: program, schedule: draft, opened: mondayWednesday))
    let expected = Schedule(mode: .rotation, days: mondayWednesday.days)
    #expect(
      try queued() == [
        .program(
          ProgramChange(id: program, at: Instant.string(Self.now), edit: .schedule(expected)))
      ])
    #expect(try live() == expected)
  }

  @Test("an empty fixed week writes nothing")
  func anEmptyFixedWeekWritesNothing() throws {
    let rest = Schedule(mode: .fixed, days: Array(repeating: nil, count: 7))
    #expect(try !actions.setSchedule(programId: program, schedule: rest, opened: stored))
    let gone = Schedule(
      mode: .fixed, days: ["019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1fff"] + rest.days.dropFirst())
    #expect(try !actions.setSchedule(programId: program, schedule: gone, opened: stored))
    #expect(try queued().isEmpty)
  }

  @Test("a day whose session left the rotation keeps it")
  func aDayWhoseSessionLeftKeepsIt() throws {
    let gone = "019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1fff"
    var days = mondayWednesday.days
    days[4] = gone
    let draft = Schedule(mode: .fixed, days: days)
    #expect(try actions.setSchedule(programId: program, schedule: draft, opened: stored))
    #expect(try live().days[4] == gone)
  }

  @Test("a program not live writes nothing")
  func aProgramNotLiveWritesNothing() throws {
    #expect(throws: HistoryError.notLive) {
      try actions.setSchedule(
        programId: "019a5a3c-7b2e-7d41-9c3f-2b8e4d6a1fff", schedule: mondayWednesday,
        opened: stored)
    }
    #expect(try queued().isEmpty)
  }
}
