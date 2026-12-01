import Foundation

// A session logged afterwards, as the web's editor saves it: its start, its sets and its end, in
// one batch. The web's rules are the reference; the vectors hold this port to them.

/// A set typed in the editor of a session logged afterwards: a load, then reps, or seconds for a
/// timed exercise, and a RIR a timed set never has.
public struct AfterwardsSet: Codable, Sendable, Equatable {
  public var id: String
  public var slotIndex: Int
  public var position: Int
  public var exerciseId: String
  public var weightKg: Double
  public var reps: Int?
  public var seconds: Int?
  public var rir: Int?

  public init(
    id: String, slotIndex: Int, position: Int, exerciseId: String, weightKg: Double, reps: Int?,
    seconds: Int?, rir: Int?
  ) {
    self.id = id
    self.slotIndex = slotIndex
    self.position = position
    self.exerciseId = exerciseId
    self.weightKg = weightKg
    self.reps = reps
    self.seconds = seconds
    self.rir = rir
  }

  /// The values the set is sent with, or nil when one is off its bounds: a timed set counts
  /// seconds and holds no RIR, any other counts reps.
  var values: SetValues? {
    guard isSetKg(weightKg) else { return nil }
    if let seconds {
      guard reps == nil, rir == nil, (0...Bounds.secondsMax).contains(seconds) else { return nil }
      return SetValues(weightKg: weightKg, reps: nil, seconds: .value(seconds), rir: nil)
    }
    guard let reps, (0...Bounds.repsMax).contains(reps),
      rir.map({ (0...Bounds.rirMax).contains($0) }) ?? true
    else { return nil }
    return SetValues(weightKg: weightKg, reps: reps, seconds: .null, rir: rir)
  }
}

/// Why a session logged afterwards was not written.
public enum AfterwardsError: Error, Sendable, Equatable {
  /// No session of that letter in the active rotation.
  case noSuchSession
  /// The editor holds no set. The web saves such a session as its start and its end, so the
  /// action does too: this is for a screen that asks for one first.
  case noSet
  /// A set is off its bounds.
  case invalidSet
}

/// A session logged afterwards starts at noon local on its day and keeps its duration; one that
/// would end after now (today, in the morning) ends now instead.
public func loggedTimes(date: String, minutes: Int, now: Date, timeZone: TimeZone)
  -> (startedAt: String, endedAt: String)
{
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = timeZone
  let parts = date.split(separator: "-").compactMap { Int($0) }
  let noon = calendar.date(
    from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
  let ms = Int64(minutes) * 60_000
  let end = min(Instant.milliseconds(noon) + ms, Instant.milliseconds(now))
  return (Instant.string(ms: end - ms), Instant.string(ms: end))
}

/// What « Enregistrer » writes for a session logged afterwards: its start, each set's create
/// done at its end, then its end. Nil when a set is off its bounds.
public func afterwardsChanges(
  id: String, session: LetteredTemplate, plan: [Slot], date: String, minutes: Int,
  sets: [AfterwardsSet], now: Date, timeZone: TimeZone
) -> [Change]? {
  let at = Instant.string(now)
  let times = loggedTimes(date: date, minutes: minutes, now: now, timeZone: timeZone)
  var changes: [Change] = [
    .workout(
      WorkoutChange(
        id: id, at: at,
        edit: .start(
          .init(
            sessionCode: session.code, sessionId: .value(session.sessionId),
            sessionName: .absent, plan: plan, startedAt: times.startedAt))))
  ]
  for set in sets {
    guard let values = set.values else { return nil }
    changes.append(
      .set(
        SetChange(
          id: set.id, workoutId: id, at: at,
          edit: .create(
            .init(
              slotIndex: set.slotIndex, position: set.position, exerciseId: set.exerciseId,
              warmup: false, values: values, doneAt: times.endedAt)))))
  }
  changes.append(.workout(WorkoutChange(id: id, at: at, edit: .ended(times.endedAt))))
  return changes
}
