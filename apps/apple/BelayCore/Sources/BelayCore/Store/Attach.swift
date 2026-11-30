public import Foundation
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
}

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
  public func clear(in folder: URL) {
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
  /// Every batch acknowledged and the account pulled; the local store is still here, for the finish.
  case sent
  case stopped(AttachStop)
  /// The server refused these changes: the mark keeps them, the local store stays.
  case refused([AttachRefusal])
  /// A séance is open on this phone: nothing was sent, and the mark waits `offline`, so a launch
  /// after the séance goes on (« Termine ta séance avant de connecter un serveur. »).
  case busy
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
/// `/auth/logout`, and no change leaves before `run`.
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
      marks.write(
        AttachMark(
          account: userId, origin: origin, batchSize: kept?.batchSize ?? Bounds.maxChanges,
          // A stop waiting for a resume stays one; a run a kill cut is a preview again.
          state: kept.map { [.offline, .failed, .refused].contains($0.state) ? $0.state : .preview } ?? .preview,
          run: kept?.run ?? UUIDv7.make(at: Date()), consent: kept?.consent,
          pulled: kept?.pulled ?? !exists, refused: kept?.refused ?? [], local: kept?.local))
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

  /// « Envoyer »: the changes rebuilt from the local rows, sent in batches, then the account
  /// pulled. `consent` is the one the server recorded before the preview; a resume reads it from
  /// the mark. With none, nothing is sent.
  /// `localId` names the local store, so a resume never sends another one.
  public func run(local: AccountStore, localId: String, userId: String, consent: AttachConsent?) async
    -> AttachResult
  {
    await serial { () async -> AttachResult in
      await run(
        local: local, localId: localId, userId: userId, consent: consent, rounds: Self.maxRounds,
        continuing: nil)
        ?? .stopped(.failed)
    }
  }

  /// At launch, once the local store has opened: an attach a stop cut short goes on, only when it
  /// stopped offline, failing or mid-send, on the same instance, with its token and the consent
  /// the server recorded. Otherwise nothing is sent on its own: the mark and the store the preview
  /// pulled go, the session ends, and everything stays local. A refusal keeps its mark for the
  /// person's decision. Bounded in rounds; the app runs it beside the launch, never before it.
  public func resume(local: AccountStore, localId: String) async -> AttachResult? {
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
      let result = await run(
        local: local, localId: localId, userId: mark.account, consent: nil, rounds: Self.launchRounds,
        continuing: mark.run)
      switch result {
      case .refused: await endSession()
      case .stopped(let stop) where !stop.resumable: await endSession()
      default: break
      }
      return result
    }
  }

  /// « Pas maintenant », or a preview left: no mark, the store the preview pulled goes when
  /// nothing waits in its queue, and the session ends.
  public func cancel(userId: String) async {
    await serial { () async -> Void in
      if let mark = marks.read(in: folder), mark.account == userId { drop(mark) }
      await endSession()
    }
  }

  /// The token goes first, so a logout that never answers leaves none behind; the logout is
  /// best-effort and bounded by its request's timeout.
  func endSession() async {
    let token = token()
    session.forget()
    guard let token else { return }
    await logout(token: token, at: session.instance, using: session.client)
  }

  private func store(_ userId: String) throws -> AccountStore {
    try AccountStore.open(userId: userId, origin: session.instance.origin, in: folder)
  }

  private func drop(_ mark: AttachMark) {
    marks.drop(mark, in: folder)
  }

  /// `continuing`: a resume's run, which goes on only while the mark is still that one.
  private func run(
    local: AccountStore, localId: String, userId: String, consent: AttachConsent?, rounds: Int,
    continuing: String?
  ) async -> AttachResult? {
    let kept = marks.read(in: folder)
    if let continuing, kept?.run != continuing { return nil }
    let same = kept.flatMap { $0.account == userId && $0.origin == origin ? $0 : nil }
    // Another account's or instance's attach goes first, with the store it pulled.
    if let kept, same == nil { drop(kept) }
    var mark = AttachMark(
      account: userId, origin: origin, batchSize: same?.batchSize ?? Bounds.maxChanges,
      state: .sending, run: UUIDv7.make(at: Date()), consent: consent ?? same?.consent,
      pulled: same?.pulled ?? false, refused: [], local: localId)
    guard mark.consent != nil else {
      if let same { drop(same) }
      return .stopped(.consent)
    }
    // Before the first batch, as the web's: the séance's rows are still moving.
    guard (try? await local.writer.read(AccountStore.activeSession)) == nil else {
      mark.state = .offline
      marks.write(mark)
      return .busy
    }
    marks.write(mark)
    let sent = await send(local: local, userId: userId, rounds: rounds, mark: &mark)
    switch sent {
    case .stopped(let stop) where stop.resumable:
      mark.state = stop == .offline ? .offline : .failed
      marks.write(mark, ifRun: mark.run)
    case .stopped:
      // The account store this run opened is released by now: it can be deleted.
      if marks.read()?.run == mark.run { drop(mark) }
    case .refused(let refused):
      mark.state = .refused
      mark.refused = refused
      marks.write(mark, ifRun: mark.run)
    case .sent:
      // The finish, which re-reads the rows sealed and erases the local store, follows; until it
      // runs, the mark stays `sending`, so a launch sends again, which the merge makes a no-op.
      break
    case .busy:
      break
    }
    return sent
  }

  private func send(local: AccountStore, userId: String, rounds: Int, mark: inout AttachMark) async
    -> AttachResult
  {
    let account: AccountStore
    let changes: [Change]
    let cursor: String
    do {
      account = try store(userId)
      cursor = try await account.writer.read(AccountStore.cursor)
      changes = try changesFromRows(
        await local.writer.read(AccountStore.exportRows), exportedAt: Instant.string(Date()))
    } catch {
      return .stopped(.failed)
    }
    let run = mark.run
    var kept = mark
    let sent = await sendAll(changes, userId: userId, cursor: cursor, batchSize: mark.batchSize) { most in
      kept.batchSize = most
      marks.write(kept, ifRun: run)
    }
    mark = kept
    switch sent {
    case .failure(let stop): return .stopped(stop)
    case .success(let refused) where !refused.isEmpty: return .refused(refused)
    case .success: break
    }
    if let stop = await pull(account, userId: userId, rounds: rounds) { return .stopped(stop) }
    return .sent
  }

  /// The changes in batches the server takes (`Batch.fit`): as many requests as batches. A 413 halves
  /// the batch and `halved` keeps it. The rows each answer carries are left for the pull, so the
  /// account's store is untouched until every batch is acknowledged.
  private func sendAll(
    _ changes: [Change], userId: String, cursor start: String, batchSize: Int,
    halved: (Int) -> Void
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
