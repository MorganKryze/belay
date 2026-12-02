public import Foundation
import GRDB
import Synchronization

// The attach: this phone's local records sent into the account just signed in, once the person
// has seen what goes. The account's store is never written before the server has acknowledged:
// every run builds the changes again from the local rows and sends them in the server's batches.
// Sending twice is safe, the server's merge being idempotent (ids of their own, the later write
// wins). Once every batch is acknowledged, a pull fills the account's store; the finish that
// erases the local store comes after, and nothing here erases it.

/// The consent the server recorded for the attach's account, kept so a resume can go on.
public struct AttachConsent: Codable, Sendable, Equatable {
  public var version: Int
  public var at: String

  public init(version: Int, at: String) {
    self.version = version
    self.at = at
  }
}

/// A change of the attach the server refused, named as a person's record is, with its write time
/// so a later edit of the same record tells apart from it.
public struct AttachRefusal: Codable, Sendable, Equatable {
  public var kind: String
  /// The record's id, its day, or its supplement and day.
  public var key: String
  public var field: String?
  public var at: String
  public var reason: String

  /// The change it names, at its write time: a later edit is another change.
  var id: String { "\(kind)|\(key)|\(field ?? "")|\(at)" }
}

/// The local store named by the attach is no longer on the phone.
struct AttachLocalGone: Error {}

/// What an attach under way recorded, across launches.
public struct AttachMark: Codable, Sendable, Equatable {
  public enum State: String, Codable, Sendable {
    /// Pulled and shown, nothing sent.
    case preview
    /// « Envoyer » given; a kill leaves it here, and a launch goes on.
    case sending
    case offline, failed
    /// The server refused changes: the local store stays until the person decides.
    case refused
  }

  public var account: String
  public var origin: String
  /// Halved by each 413, so a resume never sends a batch a proxy refused for its size.
  public var batchSize: Int
  public var state: State
  /// The run that wrote it: a run no longer named here writes nothing.
  public var run: String
  public var consent: AttachConsent?
  /// The preview created the account's store, so a stop may delete it. The finish writes it
  /// false before it moves anything into that store, so no stop after can delete what it moved.
  public var pulled: Bool
  public var refused: [AttachRefusal]
  /// The local store the run sends, by its id: a resume into any other store sends nothing.
  public var local: String?
  /// « Abandonner ces saisies » given: a resume leaves out the refused changes again.
  public var abandoned: Bool?
}

/// The mark in the phone's settings: neither a token nor health data.
public struct AttachMarks: @unchecked Sendable {
  // UserDefaults is documented thread-safe.
  private let defaults: UserDefaults
  static let key = "belay.attach"

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  public func read() -> AttachMark? {
    defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AttachMark.self, from: $0) }
  }

  /// The mark, or nil. One that no longer decodes is never ignored: it goes, and the store it
  /// pulled with it, as far as what still reads of it names that store.
  func read(in folder: URL) -> AttachMark? {
    guard let data = defaults.data(forKey: Self.key) else { return nil }
    if let mark = try? JSONDecoder().decode(AttachMark.self, from: data) { return mark }
    struct Remains: Decodable {
      var account: String?
      var origin: String?
      var pulled: Bool?
    }
    let remains = try? JSONDecoder().decode(Remains.self, from: data)
    if let account = remains?.account, let origin = remains?.origin, remains?.pulled == true {
      Self.dropPulled(account: account, origin: origin, in: folder)
    }
    defaults.removeObject(forKey: Self.key)
    return nil
  }

  /// The local erase's: no attach outlives the store it sends. The store the mark pulled goes
  /// too, unless it holds something of its own.
  func clear(in folder: URL) {
    if let mark = read(in: folder) { drop(mark, in: folder) }
    defaults.removeObject(forKey: Self.key)
  }

  /// The mark goes, and the store it pulled with it unless that store holds something of its own.
  func drop(_ mark: AttachMark, in folder: URL) {
    defer { clear(ifRun: mark.run) }
    if mark.pulled { Self.dropPulled(account: mark.account, origin: mark.origin, in: folder) }
  }

  /// Removes `account`'s store on `origin` only when nothing in it is the phone's own: no queued
  /// or refused change, no effort, no open séance, no Health row. A pulled store holds the
  /// server's rows alone; anything else was written here and stays.
  static func dropPulled(account: String, origin: String, in folder: URL) {
    guard let origin = URL(string: origin), AccountStore.isInstance(origin) else { return }
    let file = AccountStore.fileURL(userId: account, origin: origin, in: folder)
    guard FileManager.default.fileExists(atPath: file.path) else { return }
    let ownsNothing: Bool = {
      guard let store = try? AccountStore.open(userId: account, origin: origin, in: folder) else {
        return false
      }
      return (try? store.writer.read { db in
        try ownTables.allSatisfy { try !Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM \($0))")! }
      }) ?? false
    }()
    if ownsNothing { try? AccountStore.remove(userId: account, origin: origin, in: folder) }
  }

  /// What a store holds of the phone's own, never of the server's.
  static let ownTables = [
    "outbox", "rejected", "efforts", "activeSession", "healthSettings", "healthWritten", "stepsWritten",
  ]

  static let signingInKey = "belay.attach.signingIn"

  /// The origin a sign-in was under way on, until its preview's mark or its cancel.
  public func signingIn() -> String? { defaults.string(forKey: Self.signingInKey) }

  func setSigningIn(_ origin: String?) { defaults.set(origin, forKey: Self.signingInKey) }

  public func clearSigningIn() { setSigningIn(nil) }

  func write(_ mark: AttachMark) {
    guard let data = try? JSONEncoder().encode(mark) else { return }
    defaults.set(data, forKey: Self.key)
  }

  /// The mark's read-then-write, one at a time.
  private static let lock = Mutex(())

  /// Only while the mark is still `run`'s.
  func write(_ mark: AttachMark, ifRun run: String) {
    Self.lock.withLock { _ in if read()?.run == run { write(mark) } }
  }

  /// Writes `mark` only while the mark is still `run`'s, or absent when `run` is nil: a mark an
  /// erase cleared meanwhile is never written back. False when it gave up.
  func replace(_ run: String?, with mark: AttachMark) -> Bool {
    Self.lock.withLock { _ in
      guard read()?.run == run else { return false }
      write(mark)
      return true
    }
  }

  /// The local erase's, in turn with the attach's steps: a step under way ends first, so no
  /// mark is written after this and no store it holds is still open.
  func clear(in folder: URL, after erase: @Sendable () async -> Void) async {
    await AttachGate.shared.enter()
    await erase()
    clear(in: folder)
    await AttachGate.shared.leave()
  }

  func clear(ifRun run: String) {
    Self.lock.withLock { _ in if read()?.run == run { defaults.removeObject(forKey: Self.key) } }
  }
}

/// Why an attach stopped. Only `offline` and `failed` keep the mark for a resume; the others
/// drop it and the store the preview pulled, and everything stays local.
public enum AttachStop: Error, Sendable, Equatable {
  case offline, failed, consent
  /// The token was refused, or now names another account (401, 409).
  case expired
  /// The account was deleted on the instance (410).
  case deleted

  init(_ result: SendResult) {
    switch result {
    case .offline: self = .offline
    case .expired: self = .expired
    case .consentRequired: self = .consent
    case .accountDeleted: self = .deleted
    case .ok, .failed, .tooLarge: self = .failed
    }
  }

  var resumable: Bool { self == .offline || self == .failed }
}

public enum AttachResult: Sendable, Equatable {
  /// Every batch acknowledged, the account pulled, its own records moved, the local store erased.
  case done
  case stopped(AttachStop)
  /// The server refused these changes: the mark keeps them, the local store stays.
  case refused([AttachRefusal])
  /// A séance is open on this phone: nothing was sent, and the mark waits `offline`, so a launch
  /// after the séance goes on (« Termine ta séance avant de connecter un serveur. »).
  case busy
  /// A launch's resume found the instance on another contract version: nothing was sent, and the
  /// mark, the token and the store wait for the update. Never `.same`.
  case held(VersionAnswer)
}

/// What the preview shows: the local records as a person counts them, what the account already
/// holds, the changes that would reach it, and each value both sides hold, `keepsFile` saying the
/// merge keeps this phone's.
public struct AttachPlan: Sendable, Equatable {
  public var counts: ImportCounts
  public var held: ImportCounts
  public var changes: Int
  public var overlap: [ImportOverlap]
}

/// What the app does around the finish.
public struct AttachFinish: Sendable {
  /// Closes the connection the screens hold on the local store now, so nothing is written there
  /// until the erase; returns whether it closed, and the unseal that gives them a store again.
  let seal: @Sendable () async -> (closed: Bool, unseal: @Sendable () async -> Void)
  /// Writes `userId` as the last user, with the instance, the token and the consent kept.
  let adopt: @Sendable (_ userId: String) -> Void
  /// Drops the local id: the erase's middle step.
  let forgetLocal: @Sendable () -> Void

  public init(
    seal: @escaping @Sendable () async -> (closed: Bool, unseal: @Sendable () async -> Void),
    adopt: @escaping @Sendable (String) -> Void, forgetLocal: @escaping @Sendable () -> Void
  ) {
    self.seal = seal
    self.adopt = adopt
    self.forgetLocal = forgetLocal
  }
}

/// The session the attach's sign-in opened, read live from where the app keeps its token.
public struct AttachSession: Sendable {
  public let instance: Instance
  let client: HTTPClient
  /// The keychain's token for an origin; the attach only ever asks for its own instance's.
  let token: @Sendable (URL) -> String?
  let forget: @Sendable () -> Void

  public init(
    instance: Instance, client: HTTPClient, token: @escaping @Sendable (URL) -> String?,
    forget: @escaping @Sendable () -> Void
  ) {
    self.instance = instance
    self.client = client
    self.token = token
    self.forget = forget
  }
}

/// The attach's steps. It reaches exactly `/api/me`, `/api/consent`, `/api/sync` and
/// `/auth/logout`, plus `/api/instance` on a resume, and no change leaves before `run`.
public struct Attach: Sendable {
  let marks: AttachMarks
  let folder: URL
  let session: AttachSession

  /// A server answering `hasMore` forever stops the pull; a launch's resume takes fewer rounds,
  /// so it never holds the launch for long. A proxy refusing ever smaller batches: this many
  /// halvings at most.
  static let maxRounds = 1000
  static let launchRounds = 20
  static let maxHalvings = 9

  public init(marks: AttachMarks, folder: URL, session: AttachSession) {
    self.marks = marks
    self.folder = folder
    self.session = session
  }

  private var origin: String { session.instance.origin.absoluteString }

  /// Runs one step while no other runs: preview, run, resume and cancel never interleave, in
  /// this attach or another, since they share the one mark.
  private func serial<T: Sendable>(_ step: () async -> T) async -> T {
    await AttachGate.shared.enter()
    let value = await step()
    await AttachGate.shared.leave()
    return value
  }

  /// The bearer of this attach's instance, never another's.
  private func token() -> String? { session.token(session.instance.origin) }

  /// The account the sign-in just opened.
  public func identity() async -> Result<Me, SignInFailure> {
    guard let token = token() else { return .failure(.expired) }
    return await me(token: token, at: session.instance, using: session.client)
  }

  /// The tap kept before the sign-in, recorded by the server for `userId`; nil when none was kept
  /// or the server did not take it.
  public func recordConsent(userId: String, keeper: ConsentKeeper) async -> AttachConsent? {
    guard let kept = keeper.kept(for: session.instance), let token = token() else { return nil }
    let posted = await keeper.post(userId: userId, token: token, at: session.instance, using: session.client)
    guard posted == .recorded else { return nil }
    return AttachConsent(version: kept.version, at: Instant.string(kept.at))
  }

  /// Marks the preview, then pulls the account's rows into its store, with no change in any
  /// request. `pulled` is set only when that store was not on the phone. Another account's or
  /// instance's mark goes first, with the store it pulled. Nil once the pull reached the end.
  public func openPreview(userId: String) async -> AttachStop? {
    await serial { () async -> AttachStop? in
      var kept = marks.read(in: folder)
      if let other = kept, other.account != userId || other.origin != origin {
        drop(other)
        kept = nil
      }
      let exists = FileManager.default.fileExists(
        atPath: AccountStore.fileURL(userId: userId, origin: session.instance.origin, in: folder).path)
      guard marks.replace(kept?.run, with:
        AttachMark(
          account: userId, origin: origin, batchSize: kept?.batchSize ?? Bounds.maxChanges,
          // A stop waiting for a resume stays one; a run a kill cut is a preview again.
          state: kept.map { [.offline, .failed, .refused].contains($0.state) ? $0.state : .preview } ?? .preview,
          run: kept?.run ?? UUIDv7.make(at: Date()), consent: kept?.consent,
          pulled: kept?.pulled ?? !exists, refused: kept?.refused ?? [], local: kept?.local, abandoned: kept?.abandoned))
      else { return .failed }
      // The mark now ends this session at a launch: the sign-in's key has done its part.
      if marks.signingIn() == origin { marks.setSigningIn(nil) }
      guard let account = try? store(userId) else { return .failed }
      return await pull(account, userId: userId, rounds: Self.maxRounds)
    }
  }

  /// Reads only: nothing is written into either store, nothing is sent. The account's store was
  /// pulled whole by the preview, so its overlaps are the server's.
  public func plan(local: AccountStore, userId: String) throws -> AttachPlan {
    let account = try store(userId)
    let mine = try local.writer.read(AccountStore.exportRows)
    let theirs = try account.writer.read(AccountStore.exportRows)
    var after: ExportFile.Rows?
    let imported = try account.importChanges(
      changesFromRows(mine, exportedAt: Instant.string(Date())), dry: true
    ) { after = try AccountStore.exportRows($0) }
    return AttachPlan(
      counts: ImportCounts(mine), held: ImportCounts(theirs), changes: imported.written,
      overlap: try AccountStore.overlap(theirs, mine, after: after ?? theirs))
  }

  /// « Envoyer »: the changes rebuilt from the local rows, sent in batches, the account pulled,
  /// then the sealed finish erases the local store. `consent` is the one the server recorded
  /// before the preview; a resume reads it from the mark. With none, nothing is sent.
  /// `localId` names the local store, which the attach opens itself, so no reference of its own
  /// outlives the erase; a resume never sends another store.
  /// `progress` hears how many changes the server holds, out of how many, before the first batch
  /// and after each.
  public func run(
    localId: String, userId: String, consent: AttachConsent?, finish: AttachFinish,
    progress: @escaping @Sendable (_ sent: Int, _ total: Int) -> Void = { _, _ in }
  ) async -> AttachResult {
    await serial { () async -> AttachResult in
      await run(
        localId: localId, userId: userId, consent: consent, rounds: Self.maxRounds, continuing: nil,
        abandoning: false, finish: finish, progress: progress)
        ?? .stopped(.failed)
    }
  }

  /// The person confirmed « Abandonner ces saisies »: the changes the server refused are left
  /// out, and the finish goes on. A change refused for the first time, or written since, still
  /// holds it.
  public func abandonRefused(
    localId: String, userId: String, finish: AttachFinish,
    progress: @escaping @Sendable (_ sent: Int, _ total: Int) -> Void = { _, _ in }
  ) async -> AttachResult {
    await serial { () async -> AttachResult in
      await run(
        localId: localId, userId: userId, consent: nil, rounds: Self.maxRounds, continuing: nil,
        abandoning: true, finish: finish, progress: progress)
        ?? .stopped(.failed)
    }
  }

  /// At launch, once the local store has opened: an attach a stop cut short goes on, only when it
  /// stopped offline, failing or mid-send, on the same instance, with its token and the consent
  /// the server recorded. Otherwise nothing is sent on its own: the mark and the store the preview
  /// pulled go, the session ends, and everything stays local. A refusal keeps its mark for the
  /// person's decision. An instance on another contract version gets nothing, the mark kept: held.
  /// Bounded in rounds; the app runs it beside the launch, never before it.
  public func resume(localId: String, finish: AttachFinish) async -> AttachResult? {
    await serial { () async -> AttachResult? in
      guard let mark = marks.read(in: folder) else { return nil }
      // The session is this attach's only on its own instance.
      let ours = mark.origin == origin
      switch mark.state {
      case .refused:
        if ours { await endSession() }
        return nil
      case .preview:
        drop(mark)
        if ours { await endSession() }
        return nil
      case .sending, .offline, .failed:
        guard ours, token() != nil, mark.consent != nil, mark.local == localId else {
          drop(mark)
          if ours { await endSession() }
          return nil
        }
      }
      // An instance on another contract version refuses the whole batch: nothing is sent, and
      // the mark waits for a launch after the update. Unreached, the run finds out on its own.
      if let answer = await Instance.version(at: session.instance, using: session.client), answer != .same {
        return .held(answer)
      }
      let result = await run(
        localId: localId, userId: mark.account, consent: nil, rounds: Self.launchRounds,
        continuing: mark.run, abandoning: mark.abandoned == true, finish: finish, progress: { _, _ in })
      if case .refused = result { await endSession() }
      return result
    }
  }

  /// Written before the sign-in keeps its token, whatever mark is there: a kill before the
  /// preview leaves the instance named, so the next launch ends that session.
  public func markSignIn() {
    marks.setSigningIn(origin)
  }

  /// At launch: a sign-in a kill cut before its preview ends, its token logged out and forgotten.
  public func endSignInCutShort() async {
    guard marks.signingIn() == origin else { return }
    marks.setSigningIn(nil)
    await endSession()
  }

  /// « Pas maintenant », a preview left, or a step before « Envoyer » failing: no mark, the store
  /// the preview pulled goes when nothing waits in its queue, and the session ends. `userId` nil:
  /// the account was never named, only the sign-in's key goes. The tap `keeper` holds for this
  /// instance goes too: one the server never recorded is not sent for another sign-in.
  public func cancel(userId: String?, keeper: ConsentKeeper? = nil) async {
    keeper?.forget(at: session.instance)
    await serial { () async -> Void in
      if marks.signingIn() == origin { marks.setSigningIn(nil) }
      if let userId, let mark = marks.read(in: folder), mark.origin == origin, mark.account == userId { drop(mark) }
      await endSession()
    }
  }

  /// The token goes first, so a logout that never answers leaves none behind; the logout is
  /// best-effort and bounded by its request's timeout.
  public func endSession() async {
    let token = token()
    session.forget()
    guard let token else { return }
    await logout(token: token, at: session.instance, using: session.client)
  }

  private func store(_ userId: String) throws -> AccountStore {
    try AccountStore.open(userId: userId, origin: session.instance.origin, in: folder)
  }

  /// The local store, never created: a store erased meanwhile is not made again empty.
  private func localStore(_ id: String) throws -> AccountStore {
    guard FileManager.default.fileExists(atPath: AccountStore.localFileURL(id: id, in: folder).path) else {
      throw AttachLocalGone()
    }
    return try AccountStore.openLocal(id: id, in: folder)
  }

  private func drop(_ mark: AttachMark) {
    marks.drop(mark, in: folder)
  }

  /// A passage of the finish: the server holds every change, the account is pulled.
  static let maxPasses = 5

  /// `continuing`: a resume's run, which goes on only while the mark is still that one.
  private func run(
    localId: String, userId: String, consent: AttachConsent?, rounds: Int, continuing: String?,
    abandoning: Bool, finish: AttachFinish, progress: @escaping @Sendable (Int, Int) -> Void
  ) async -> AttachResult? {
    let kept = marks.read(in: folder)
    if let continuing, kept?.run != continuing { return nil }
    let same = kept.flatMap { $0.account == userId && $0.origin == origin ? $0 : nil }
    // Another account's or instance's attach goes first, with the store it pulled.
    if let kept, same == nil { drop(kept) }
    let left = abandoning ? same?.refused ?? [] : []
    var mark = AttachMark(
      account: userId, origin: origin, batchSize: same?.batchSize ?? Bounds.maxChanges,
      state: .sending, run: UUIDv7.make(at: Date()), consent: consent ?? same?.consent,
      pulled: same?.pulled ?? false, refused: left, local: localId, abandoned: left.isEmpty ? nil : true)
    // The local store went (an erase): no mark is left for it.
    // Either ends the attach: the session it opened ends too.
    guard FileManager.default.fileExists(atPath: AccountStore.localFileURL(id: localId, in: folder).path) else {
      if let same { drop(same) }
      await endSession()
      return .stopped(.failed)
    }
    guard mark.consent != nil else {
      if let same { drop(same) }
      await endSession()
      return .stopped(.consent)
    }
    // Written only over the mark read above: an erase that cleared it meanwhile wins.
    guard marks.replace(same?.run, with: mark) else { return nil }
    let abandoned = Set(left.map(\.id))
    let stop = { (stop: AttachStop) async -> AttachResult in
      if stop.resumable {
        mark.state = stop == .offline ? .offline : .failed
        marks.write(mark, ifRun: mark.run)
      } else {
        // The account store this run opened is released by now: it can be deleted.
        if marks.read()?.run == mark.run { drop(mark) }
        await endSession()
      }
      return .stopped(stop)
    }
    for _ in 0..<Self.maxPasses {
      if Task.isCancelled { return await stop(.failed) }
      let sent = await send(localId: localId, userId: userId, rounds: rounds, mark: &mark, progress: progress)
      let rows: ExportFile.Rows
      switch sent {
      case .failure(let s): return await stop(s)
      case .success(.busy):
        mark.state = .offline
        marks.write(mark, ifRun: mark.run)
        return .busy
      case .success(.sent(let sentRows, let refused)):
        let held = refused.filter { !abandoned.contains($0.id) }
        guard held.isEmpty else {
          mark.state = .refused
          mark.refused = held
          mark.abandoned = nil
          marks.write(mark, ifRun: mark.run)
          return .refused(held)
        }
        rows = sentRows
      }
      // The account's store is written only now, every change acknowledged.
      do {
        if let s = await pull(try store(userId), userId: userId, rounds: rounds) { return await stop(s) }
      } catch {
        return await stop(.failed)
      }
      // Sealed: the screens hold no connection to the local store, so the rows read here, with
      // the séance in the same read, are the last ones until the erase.
      let (closed, unseal) = await finish.seal()
      // A connection still open could write after the sealed read: nothing moves, nothing goes.
      guard closed else {
        await unseal()
        return await stop(.failed)
      }
      let outcome: Sealed
      do { outcome = try sealed(localId: localId, userId: userId, sent: rows, mark: &mark, finish: finish) } catch {
        outcome = .failed
      }
      // Whatever ends the sealed window but the erase, a throw included, gives the screens back.
      if outcome != .erased { await unseal() }
      switch outcome {
      case .erased:
        marks.clear(ifRun: mark.run)
        return .done
      case .busy:
        mark.state = .offline
        marks.write(mark, ifRun: mark.run)
        return .busy
      case .changed: continue
      case .failed: return await stop(.failed)
      }
    }
    return await stop(.failed)
  }

  private enum Sealed { case erased, busy, changed, failed }

  /// Inside the seal: the rows and the séance read together; then, when nothing moved, the
  /// account's own records from this phone (efforts, the Health state) copied without replacing
  /// any it holds, the last user written, and the local store erased the house way.
  private func sealed(
    localId: String, userId: String, sent: ExportFile.Rows, mark: inout AttachMark, finish: AttachFinish
  ) throws -> Sealed {
    let last = try {
      let local = try localStore(localId)
      return try local.writer.read { db in
        (
          rows: try AccountStore.exportRows(db), open: try AccountStore.activeSession(db) != nil,
          own: try Self.moved.map { try Self.table(db, $0) }
        )
      }
    }()
    if last.open { return .busy }
    if last.rows != sent { return .changed }
    if Task.isCancelled { return .failed }
    // No stop after this may delete the account's store: it holds what moves now.
    mark.pulled = false
    guard marks.replace(mark.run, with: mark) else { return .failed }
    try store(userId).writer.write { db in
      for (name, table) in zip(Self.moved, last.own) {
        let keyAt = name == "healthWritten" ? table.columns.firstIndex(of: "key") : nil
        for var row in table.rows {
          // A weigh-in Santé holds under the local account's tag keeps that tag: the account's
          // next run removes that sample before it writes the day under its own.
          if let keyAt, let key = String.fromDatabaseValue(row[keyAt]), let day = weighingDay(key) {
            row[keyAt] = weighingSyncId(owner: ownerOf(localId), date: day).databaseValue
          }
          let columns = table.columns.joined(separator: ", ")
          let marks = Array(repeating: "?", count: table.columns.count).joined(separator: ", ")
          try db.execute(
            sql: "INSERT OR IGNORE INTO \(name) (\(columns)) VALUES (\(marks))", arguments: StatementArguments(row))
        }
      }
    }
    // Offline after this, the app opens the account, not the first screen; a local id still
    // kept wins at a launch, so this comes first.
    finish.adopt(userId)
    try AccountStore.markLocalErased(id: localId, in: folder)
    finish.forgetLocal()
    AccountStore.removeMarkedForErase(in: folder)
    // An export file a share sheet left for the local store goes with it.
    ExportFolder(holder: localId).sweep()
    return .erased
  }

  /// What moves with the data, as the account lacks it: this phone's bookkeeping of the efforts
  /// (the draft, `settled`, what Health relates; the effort itself goes as its session's change)
  /// and the Health state, whose written days are the union of both sides', so none reaches Santé
  /// twice. A weigh-in's entry moves under its Santé id, which names the local account.
  static let moved = ["efforts", "healthSettings", "healthWritten", "stepsWritten"]

  private static func table(_ db: Database, _ name: String) throws -> (columns: [String], rows: [[DatabaseValue]]) {
    let columns = try db.columns(in: name).map(\.name)
    let rows = try Row.fetchAll(db, sql: "SELECT \(columns.joined(separator: ", ")) FROM \(name)")
      .map { row in columns.indices.map { row[$0] as DatabaseValue } }
    return (columns, rows)
  }

  private enum Sent {
    /// The rows sent, and the changes the server refused among them.
    case sent(ExportFile.Rows, refused: [AttachRefusal])
    case busy
  }

  /// One pass: the rows and the séance read together, the changes sent.
  private func send(
    localId: String, userId: String, rounds: Int, mark: inout AttachMark,
    progress: @escaping @Sendable (Int, Int) -> Void
  ) async
    -> Result<Sent, AttachStop>
  {
    let account: AccountStore
    let rows: ExportFile.Rows
    let cursor: String
    do {
      account = try store(userId)
      cursor = try await account.writer.read(AccountStore.cursor)
      let read = try {
        try localStore(localId).writer.read { db in
          (rows: try AccountStore.exportRows(db), open: try AccountStore.activeSession(db) != nil)
        }
      }()
      // « Termine ta séance avant de connecter un serveur. »: its rows are still moving.
      if read.open { return .success(.busy) }
      rows = read.rows
    } catch {
      return .failure(.failed)
    }
    let changes: [Change]
    do { changes = try changesFromRows(rows, exportedAt: Instant.string(Date())) } catch { return .failure(.failed) }
    let run = mark.run
    var kept = mark
    let sent = await sendAll(changes, userId: userId, cursor: cursor, batchSize: mark.batchSize, progress: progress) { most in
      kept.batchSize = most
      marks.write(kept, ifRun: run)
    }
    mark = kept
    switch sent {
    case .failure(let stop): return .failure(stop)
    case .success(let refused): return .success(.sent(rows, refused: refused))
    }
  }

  /// The changes in batches the server takes (`Batch.fit`): as many requests as batches. A 413 halves
  /// the batch and `halved` keeps it. The rows each answer carries are left for the pull, so the
  /// account's store is untouched until every batch is acknowledged.
  private func sendAll(
    _ changes: [Change], userId: String, cursor start: String, batchSize: Int,
    progress: (Int, Int) -> Void, halved: (Int) -> Void
  ) async -> Result<[AttachRefusal], AttachStop> {
    let entries: [OutboxEntry]
    do {
      entries = try changes.enumerated().map {
        OutboxEntry(id: Int64($0.offset), bytes: try ChangeJSON.encode($0.element), change: $0.element)
      }
    } catch {
      return .failure(.failed)
    }
    var most = batchSize
    var cursor = start
    var at = 0
    var halvings = 0
    var refused: [AttachRefusal] = []
    progress(0, entries.count)
    while at < entries.count {
      guard let token = token() else { return .failure(.expired) }
      let batch = Batch.fit(
        Array(entries[at..<min(at + most, entries.count)]), account: userId, cursor: cursor, most: most)
      let result = await HTTPTransport(instance: session.instance, token: token, client: session.client)
        .send(SyncRequest(account: userId, cursor: cursor, changes: batch.map { RawChange(bytes: $0.bytes) }))
      if case .tooLarge = result {
        halvings += 1
        if batch.count == 1 || halvings > Self.maxHalvings { return .failure(.failed) }
        most = batch.count / 2
        halved(most)
        continue
      }
      guard case .ok(let response) = result else { return .failure(AttachStop(result)) }
      for rejection in response.rejected where batch.indices.contains(rejection.index) {
        refused.append(Self.refusal(batch[rejection.index].bytes, rejection.reason))
      }
      cursor = response.cursor
      at += batch.count
      progress(at, entries.count)
    }
    return .success(refused)
  }

  /// A refused change as its bytes say it, the web's `refusedKey`.
  static func refusal(_ bytes: Data, _ reason: String) -> AttachRefusal {
    let object = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] ?? [:]
    let key = ["id", "supplementId", "date"].compactMap { object[$0] as? String }.joined(separator: "/")
    return AttachRefusal(
      kind: object["kind"] as? String ?? "", key: key, field: object["field"] as? String,
      at: object["at"] as? String ?? "", reason: reason)
  }

  /// The account's rows, pulled to the end with no change in the request.
  private func pull(_ account: AccountStore, userId: String, rounds: Int) async -> AttachStop? {
    for _ in 0..<rounds {
      guard let token = token() else { return .expired }
      guard let cursor = try? await account.writer.read(AccountStore.cursor) else { return .failed }
      let result = await HTTPTransport(instance: session.instance, token: token, client: session.client)
        .send(SyncRequest(account: userId, cursor: cursor, changes: []))
      guard case .ok(let response) = result else { return AttachStop(result) }
      do { try account.applyServer(sent: [], response: response) } catch { return .failed }
      if !response.hasMore { return nil }
    }
    return .failed
  }
}

extension AccountStore {
  /// Removes `userId`'s store on `origin` from `folder` with SQLite's side files. Every reference
  /// to that store must be gone first, or an open connection writes them back.
  static func remove(userId: String, origin: URL, in folder: URL) throws {
    let path = fileURL(userId: userId, origin: origin, in: folder).path
    for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
      try FileManager.default.removeItem(atPath: path + suffix)
    }
  }
}

/// « Effacer les données de cet appareil » in local mode, in two parts.
public enum LocalErase {
  /// The part that runs before any await, once the store's connections are closed: every file of
  /// the local store `id` marked, then the id dropped from `defaults` under `key` while it is
  /// still `id`, so a kill right after never opens the store again and a local account started
  /// meanwhile keeps its id. False when nothing could be marked: the id stays, and the next launch
  /// opens what was not marked rather than lose it.
  public static func begin(id: String, in folder: URL, defaults: UserDefaults, key: String) -> Bool {
    do { try AccountStore.markLocalErased(id: id, in: folder) } catch { return false }
    if defaults.string(forKey: key) == id { defaults.removeObject(forKey: key) }
    return true
  }

  /// The rest, in turn with the attach's steps: an attach's mark and the store its preview
  /// pulled, then the marked files.
  public static func end(in folder: URL, defaults: UserDefaults) async {
    await AttachMarks(defaults: defaults).clear(in: folder) {
      AccountStore.removeMarkedForErase(in: folder)
    }
  }
}

/// The attach's steps, one at a time, in the order they asked.
actor AttachGate {
  static let shared = AttachGate()
  private var held = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func enter() async {
    guard held else {
      held = true
      return
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  func leave() {
    if waiting.isEmpty { held = false } else { waiting.removeFirst().resume() }
  }
}
