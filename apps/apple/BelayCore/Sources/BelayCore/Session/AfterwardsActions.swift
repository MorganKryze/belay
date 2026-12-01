import Foundation

extension HistoryActions {
  /// Writes a session logged afterwards in one write: its start, its sets and its end are all
  /// queued, or none of them. It never becomes the open session, so one open stays open and
  /// active. A session with no set is refused. Returns the new session's id.
  @discardableResult
  public func logAfterwards(code: String, date: String, minutes: Int, sets: [AfterwardsSet])
    throws -> String
  {
    guard !sets.isEmpty else { throw AfterwardsError.noSet }
    let (programs, activities) = try store.writer.read { db in
      (try AccountStore.programs(db), try AccountStore.activities(db))
    }
    guard let session = rotationOf(programs).first(where: { $0.code == code }) else {
      throw AfterwardsError.noSuchSession
    }
    let at = now()
    let id = UUIDv7.make(at: at)
    guard
      let changes = afterwardsChanges(
        id: id, session: session, plan: planFor(session, activities: activities, date: date),
        date: date, minutes: minutes, sets: sets, now: at, timeZone: .current)
    else { throw AfterwardsError.invalidSet }
    try store.recordChanges(changes, active: .keep)
    return id
  }
}
