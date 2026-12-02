import Foundation
import GRDB
import Synchronization
import Testing

@testable import BelayCore

// The attach of this phone's local records to an account: the preview's pull, the plan, the send
// in batches, its stops and its resume, against an instance the test scripts through the HTTP
// client, so every route the attach reaches is seen.

/// An instance reached through its HTTP client. Every request is kept with its path and the
/// number of changes it carried; the sync route merges into a store of its own, idempotently, as
/// the server does, unless `script` answers a status for that sync (0: not reached).
final class AttachInstance: HTTPClient, Sendable {
  struct Seen: Sendable, Equatable {
    let path: String
    let changes: Int
  }

  let server: AccountStore
  private let log = Mutex<(seen: [Seen], events: [String], bearers: [String])>(([], [], []))
  private let script: @Sendable (_ sync: Int, _ changes: Int) -> Int?
  private let refusedKind: String?
  private let onSync: @Sendable (Int) -> Void
  /// The contract version `/api/instance` answers; nil answers nothing a Belay instance would.
  private let api: Int?

  init(
    api: Int? = nil, refusing refusedKind: String? = nil, onSync: @escaping @Sendable (Int) -> Void = { _ in },
    script: @escaping @Sendable (Int, Int) -> Int? = { _, _ in nil }
  ) throws {
    server = try AccountStore.inMemory(userId: "server")
    self.refusedKind = refusedKind
    self.onSync = onSync
    self.script = script
    self.api = api
  }

  /// Every sync answers `hasMore` while set: a server that never reaches the end.
  let endless = Mutex(false)

  var seen: [Seen] { log.withLock { $0.seen } }
  var syncs: [Seen] { seen.filter { $0.path == "/api/sync" } }
  var events: [String] { log.withLock { $0.events } }
  /// Every Authorization header sent.
  var bearers: [String] { log.withLock { $0.bearers } }
  func note(_ event: String) { log.withLock { $0.events.append(event) } }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let path = request.url?.path ?? ""
    let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    let changes = body?["changes"] as? [Any] ?? []
    let index = log.withLock { state in
      state.seen.append(Seen(path: path, changes: changes.count))
      state.events.append(path)
      if let bearer = request.value(forHTTPHeaderField: "Authorization") { state.bearers.append(bearer) }
      return state.seen.count { $0.path == "/api/sync" } - 1
    }
    switch path {
    case "/api/me": return answer(200, #"{"id":"u1","displayName":"Ada"}"#, request)
    case "/api/consent", "/auth/logout": return answer(204, "", request)
    case "/api/sync": break
    case "/api/instance" where api != nil:
      return answer(200, #"{"app":"belay","api":\#(api!),"origin":"https://belay.example"}"#, request)
    default: return answer(404, "", request)
    }
    onSync(index)
    if let status = script(index, changes.count) {
      if status == 0 { throw URLError(.notConnectedToInternet) }
      let code = [403: "consent_required", 410: "account_deleted"][status] ?? "x"
      return answer(status, #"{"error":"\#(code)"}"#, request)
    }
    var taken: [Change] = []
    var rejected: [[String: Any]] = []
    for (i, change) in changes.enumerated() {
      let decoded = try ChangeJSON.decode(JSONSerialization.data(withJSONObject: change))
      let kind = (change as? [String: Any])?["kind"] as? String
      if kind == refusedKind { rejected.append(["index": i, "reason": "refused"]) } else { taken.append(decoded) }
    }
    _ = try server.importChanges(taken)
    let rows = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(await server.writer.read(AccountStore.exportRows))) as? [String: Any] ?? [:]
    var out: [String: Any] = [
      "cursor": "1", "rejected": rejected, "hasMore": endless.withLock { $0 },
    ]
    for key in ["workouts", "sets", "activities", "weights"] { out[key] = rows[key] ?? [] }
    return answer(200, String(decoding: try JSONSerialization.data(withJSONObject: out), as: UTF8.self), request)
  }

  private func answer(_ status: Int, _ body: String, _ request: URLRequest) -> (Data, HTTPURLResponse) {
    (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

/// The session token as the keychain holds it; forgetting it is noted on the instance's log, so a
/// test sees whether it went before the logout.
final class AttachToken: Sendable {
  let value = Mutex<String?>("token")
}

/// The app's side of the finish: every seal, unseal, adopt and forget noted in order, and what
/// a test does at each seal (the pass's number from 1).
final class Finishing: Sendable {
  let events = Mutex<[String]>([])
  let atSeal = Mutex<@Sendable (Int) throws -> Void>({ _ in })
  let atAdopt = Mutex<@Sendable () -> Void>({})

  func note(_ event: String) { events.withLock { $0.append(event) } }
  var seen: [String] { events.withLock { $0 } }

  var finish: AttachFinish {
    AttachFinish(
      seal: {
        let pass = self.events.withLock { $0.append("seal"); return $0.count { $0 == "seal" } }
        try? self.atSeal.withLock { $0 }(pass)
        return (closed: true, unseal: { self.note("unseal") })
      },
      adopt: {
        self.note("adopt \($0)")
        self.atAdopt.withLock { $0 }()
      }, forgetLocal: { self.note("forgetLocal") })
  }
}

/// Santé's weigh-ins by sync id, as the run writes and deletes them.
actor Sante: HealthWriting {
  private(set) var weighIns: [String: Double] = [:]
  /// Holds each weigh-in save until `release`.
  private var held: CheckedContinuation<Void, Never>?
  private var holding = false
  private(set) var saving = false

  /// Every weigh-in delete answers `.failed` while true.
  private var refusingDeletes = false
  func refuseDeletes(_ on: Bool) { refusingDeletes = on }
  /// Every weigh-in delete answers `.denied` while true.
  private var denyingDeletes = false
  func denyDeletes(_ on: Bool) { denyingDeletes = on }
  func put(_ syncId: String, _ kg: Double) { weighIns[syncId] = kg }

  func hold() { holding = true }
  func release() {
    holding = false
    held?.resume()
    held = nil
  }

  func access() async -> HealthAccess {
    HealthAccess(available: true, workouts: .allowed, effort: .allowed, weighIns: .allowed)
  }
  func authorize() async throws {}
  func save(_ w: HealthObject, syncId: String) async -> HealthOutcome { .written }
  func delete(syncId: String) async -> HealthOutcome { .removed }
  func overlaps(startedAt: Int64, endedAt: Int64) async -> Bool { false }
  func relateEffort(score: Int, syncId: String, effortSyncId: String) async -> HealthOutcome { .written }
  func saveWeighIn(kg: Double, at: Int64, syncId: String, version: Int64) async -> HealthOutcome {
    saving = true
    if holding { await withCheckedContinuation { held = $0 } }
    weighIns[syncId] = kg
    return .written
  }
  func deleteWeighIn(syncId: String) async -> HealthOutcome {
    if denyingDeletes { return .denied }
    if refusingDeletes { return .failed }
    weighIns[syncId] = nil
    return .removed
  }
  func readWeighIns(anchor: String?, since: Int64) async -> (samples: [HealthSample], anchor: String)? { nil }
  func readDaySteps(days: [String], timeZone: TimeZone) async -> [String: Double?]? { nil }
}

@Suite struct AttachTests {
  let defaults = UserDefaults(suiteName: "attach-\(UUID().uuidString)")!
  let folder: URL
  let origin = URL(string: "https://belay.example")!
  let token = AttachToken()
  let finishing = Finishing()

  var finish: AttachFinish { finishing.finish }
  /// The local store, opened for one use: the test holds no reference the erase would meet.
  var local: AccountStore { try! AccountStore.openLocal(id: "local", in: folder) }
  var localExists: Bool {
    FileManager.default.fileExists(atPath: AccountStore.localFileURL(id: "local", in: folder).path)
  }

  init() throws {
    folder = try Fixture.folder()
    _ = try AccountStore.openLocal(id: "local", in: folder)
  }

  /// The keychain answers « tokenB » for any origin but the attach's own.
  func attach(_ instance: AttachInstance, at origin: URL? = nil) -> Attach {
    let token = token
    let origin = origin ?? self.origin
    return Attach(
      marks: AttachMarks(defaults: defaults), folder: folder,
      session: AttachSession(
        instance: Instance(uncheckedOrigin: origin), client: instance,
        token: { asked in asked == origin ? token.value.withLock { $0 } : "tokenB" },
        forget: {
          token.value.withLock { $0 = nil }
          instance.note("forget")
        }))
  }

  var marks: AttachMarks { AttachMarks(defaults: defaults) }
  let consent = AttachConsent(version: 1, at: "2026-11-06T08:00:00.000Z")

  /// One session with two sets, written on this phone and finished, unless `open`; one started two
  /// days later closes it.
  @discardableResult
  func session(at minutes: Double = 0, open: Bool = false) throws -> String {
    let id = Fixture.id(minutes)
    let w = try local.startWorkout(
      Fixture.start(id, at: minutes), now: Fixture.t0.addingTimeInterval(minutes * 60))
    let active = Fixture.active(w)
    _ = try local.recordSet(Fixture.set(w, position: 3, at: minutes + 1), at: Fixture.time(minutes + 1), active: active)
    _ = try local.recordSet(Fixture.set(w, position: 4, at: minutes + 2), at: Fixture.time(minutes + 2), active: active)
    if !open { try local.writer.write { try Rows.clearSingle($0, "activeSession") } }
    return w
  }

  func account() throws -> AccountStore {
    try AccountStore.open(userId: "u1", origin: origin, in: folder)
  }

  func rows(_ store: AccountStore) throws -> ExportFile.Rows {
    try store.writer.read(AccountStore.exportRows)
  }

  var storeExists: Bool {
    FileManager.default.fileExists(
      atPath: AccountStore.fileURL(userId: "u1", origin: origin, in: folder).path)
  }

  // One attach, twice, and after a stop.

  @Test func theAccountHoldsTheLocalRowsOnce() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    #expect(await attach.openPreview(userId: "u1") == nil)
    // Everything sent, then the finish fails once: the next run sends it all again.
    let file = AccountStore.localFileURL(id: "local", in: folder)
    let aside = folder.appendingPathComponent("aside.sqlite")
    finishing.atSeal.withLock { $0 = { _ in try FileManager.default.moveItem(at: file, to: aside) } }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.failed))
    try FileManager.default.moveItem(at: aside, to: file)
    finishing.atSeal.withLock { $0 = { _ in } }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    let held = try rows(account())
    #expect(held.workouts.count == 1)
    #expect(held.sets.count == 2)
    #expect(try rows(instance.server).sets.count == 2)
    #expect(try account().outbox(limit: nil).isEmpty)
  }

  @Test func aStopBeforeTheMarkGivesTheSameRows() async throws {
    try session()
    try session(at: 3000)
    // The second batch is not reached: the first was taken, the run stops offline.
    let instance = try AttachInstance(script: { sync, changes in sync == 2 ? 0 : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.batchSize = 3
    marks.write(mark)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.offline))
    #expect(marks.read()?.state == .offline)

    #expect(await attach.resume(localId: "local", finish: finish) == .done)
    let held = try rows(account())
    #expect(held.workouts.count == 2)
    #expect(held.sets.count == 4)
    #expect(try rows(instance.server).sets.count == 4)
  }

  @Test func nothingIsSentBeforeEnvoyer() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    let keeper = ConsentKeeper(defaults: defaults)
    keeper.keep(KeptConsent(version: 1, at: Fixture.t0, postedFor: nil), for: attach.session.instance)
    _ = await attach.identity()
    #expect(await attach.recordConsent(userId: "u1", keeper: keeper) != nil)
    _ = await attach.openPreview(userId: "u1")
    _ = try attach.plan(local: local, userId: "u1")
    #expect(!instance.syncs.isEmpty)
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })

    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    #expect(instance.syncs.contains { $0.changes > 0 })
  }

  @Test func onlyTheAttachRoutesAreReached() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    let keeper = ConsentKeeper(defaults: defaults)
    keeper.keep(KeptConsent(version: 1, at: Fixture.t0, postedFor: nil), for: attach.session.instance)
    _ = await attach.identity()
    _ = await attach.recordConsent(userId: "u1", keeper: keeper)
    _ = await attach.openPreview(userId: "u1")
    _ = try attach.plan(local: local, userId: "u1")
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    await attach.cancel(userId: "u1")

    let reached = Set(instance.seen.map(\.path))
    #expect(reached == ["/api/me", "/api/consent", "/api/sync", "/auth/logout"])
  }

  @Test func noRequestCarriesAnotherInstancesToken() async throws {
    try session()
    let instance = try AttachInstance(script: { sync, changes in sync == 2 ? 0 : nil })
    let attach = attach(instance)
    let keeper = ConsentKeeper(defaults: defaults)
    keeper.keep(KeptConsent(version: 1, at: Fixture.t0, postedFor: nil), for: attach.session.instance)
    _ = await attach.identity()
    _ = await attach.recordConsent(userId: "u1", keeper: keeper)
    _ = await attach.openPreview(userId: "u1")
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    _ = await attach.resume(localId: "local", finish: finish)
    await attach.cancel(userId: "u1")

    #expect(!instance.bearers.isEmpty)
    #expect(instance.bearers.allSatisfy { !$0.contains("tokenB") })
  }

  // The preview.

  @Test func thePreviewPullsTheAccountWithNoChange() async throws {
    let instance = try instance(holding: 1)
    #expect(await attach(instance).openPreview(userId: "u1") == nil)
    #expect(try rows(account()).weights.count == 1)
    #expect(try account().outbox(limit: nil).isEmpty)
    #expect(instance.syncs == [.init(path: "/api/sync", changes: 0)])
  }

  @Test func thePreviewMarksAStoreItMadeAsPulled() async throws {
    let attach = attach(try AttachInstance())
    #expect(await attach.openPreview(userId: "u1") == nil)
    #expect(marks.read()?.state == .preview)
    #expect(marks.read()?.pulled == true)
  }

  @Test func thePreviewNeverMarksAStoreAlreadyHereAsPulled() async throws {
    _ = try account()
    let attach = attach(try AttachInstance())
    #expect(await attach.openPreview(userId: "u1") == nil)
    #expect(marks.read()?.pulled == false)
  }

  // The plan.

  @Test func thePlanCountsTheLocalRowsWhatTheAccountHoldsAndTheSidedOverlaps() async throws {
    try session()
    try BodyActions(store: local, now: { Fixture.t0.addingTimeInterval(3600) }, timeZone: .gmt)
      .weigh(date: "2026-11-05", kg: 70)
    let instance = try instance(holding: 2)
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")

    let plan = try attach.plan(local: local, userId: "u1")
    #expect(plan.counts.sessions == 1)
    #expect(plan.counts.sets == 2)
    #expect(plan.counts.weighIns == 1)
    #expect(plan.held.weighIns == 2)
    // This phone's weigh-in of that day is the later one: the merge keeps it.
    #expect(plan.overlap.map(\.key) == ["2026-11-05"])
    #expect(plan.overlap.allSatisfy { $0.keepsFile })
    #expect(plan.changes > 0)
    #expect(try rows(account()).sets.isEmpty)
  }

  // The send.

  @Test func theAccountStoreIsNotWrittenBeforeEveryBatchIsAcknowledged() async throws {
    try session()
    try session(at: 3000)
    let seenRows = Mutex<[Int]>([])
    let folder = folder
    let origin = origin
    let instance = try AttachInstance(onSync: { _ in
      let store = try? AccountStore.open(userId: "u1", origin: origin, in: folder)
      let count = (try? store?.writer.read(AccountStore.exportRows).sets.count) ?? -1
      seenRows.withLock { $0.append(count) }
    })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.batchSize = 3
    marks.write(mark)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    // The preview's pull, then the batches: the account store held nothing until the last pull.
    #expect(Array(seenRows.withLock { $0 }.dropLast()).allSatisfy { $0 == 0 })
    #expect(try rows(account()).sets.count == 4)
  }

  @Test func aTooLargeBatchIsHalvedAndTheHalvingKept() async throws {
    try session()
    try session(at: 3000)
    let instance = try AttachInstance(script: { _, changes in changes > 5 ? 413 : (changes == 5 ? 0 : nil) })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.offline))
    // Eleven changes: refused whole, then the first half goes out.
    #expect(marks.read()?.batchSize == 5)
    #expect(instance.syncs.filter { $0.changes > 0 }.map(\.changes) == [11, 5])
  }

  @Test func aRunRefusesWhileASeanceIsOpenAndResumesAfter() async throws {
    try session(open: true)
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .busy)
    #expect(marks.read()?.state == .offline)
    #expect(marks.read()?.consent == consent)
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })

    try await local.writer.write { try Rows.clearSingle($0, "activeSession") }
    #expect(await attach.resume(localId: "local", finish: finish) == .done)
    #expect(try rows(account()).sets.count == 2)
  }

  @Test func aRunOverAnotherAccountsMarkDropsTheStoreItPulled() async throws {
    try session()
    let instance = try AttachInstance()
    _ = await attach(instance).openPreview(userId: "u2")
    let other = AccountStore.fileURL(userId: "u2", origin: origin, in: folder)
    #expect(FileManager.default.fileExists(atPath: other.path))
    #expect(await attach(instance).run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    #expect(!FileManager.default.fileExists(atPath: other.path))
    #expect(marks.read() == nil)
  }

  @Test func aRunWithNoRecordedConsentSendsNothing() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: nil, finish: finish) == .stopped(.consent))
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })
    #expect(marks.read() == nil)
  }

  @Test(arguments: [(403, AttachStop.consent), (409, .expired), (410, .deleted)])
  func aStopThatCannotResumeClearsTheMarkAndKeepsEverythingLocal(status: Int, stop: AttachStop)
    async throws
  {
    try session()
    let instance = try AttachInstance(script: { _, changes in changes > 0 ? status : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(stop))
    #expect(marks.read() == nil)
    #expect(!storeExists)
    #expect(try rows(local).sets.count == 2)
  }

  @Test func aResumeSendsNothingToAnInstanceAnsweringOneAndKeepsTheMark() async throws {
    try session()
    let stopped = try AttachInstance(script: { _, changes in changes > 0 ? 0 : nil })
    _ = await attach(stopped).openPreview(userId: "u1")
    #expect(await attach(stopped).run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.offline))

    let behind = try AttachInstance(api: 1)
    #expect(await attach(behind).resume(localId: "local", finish: finish) == .held(.instanceBehind))
    #expect(behind.syncs.isEmpty)
    #expect(marks.read()?.state == .offline)
    #expect(localExists)
    #expect(token.value.withLock { $0 } != nil)
  }

  @Test func anOfflineStopKeepsTheMarkForTheResume() async throws {
    try session()
    let instance = try AttachInstance(script: { _, changes in changes > 0 ? 0 : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.offline))
    #expect(marks.read()?.state == .offline)
    #expect(marks.read()?.consent == consent)
    #expect(storeExists)
  }

  @Test func aRefusedChangeStopsTheAttachWithItsTime() async throws {
    let w = try session()
    let instance = try AttachInstance(refusing: "set")
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    guard case .refused(let refused) = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    else {
      Issue.record("not refused")
      return
    }
    // Each set's creation and its values.
    #expect(refused.count == 4)
    #expect(refused.allSatisfy { $0.kind == "set" && $0.reason == "refused" })
    #expect(Set(refused.map { $0.at }) == Set([Fixture.time(1), Fixture.time(2)]))
    #expect(marks.read()?.state == .refused)
    #expect(marks.read()?.refused == refused)
    #expect(try rows(local).workouts.map(\.id) == [w])
    #expect(try rows(account()).workouts.isEmpty)
  }

  @Test func aRunNoLongerInTheMarkWritesNothing() async throws {
    try session()
    let marks = marks
    let instance = try AttachInstance(
      onSync: { sync in
        guard sync == 1, var other = marks.read() else { return }
        other.run = "another run"
        marks.write(other)
      },
      script: { _, changes in changes > 0 ? 0 : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.offline))
    #expect(marks.read()?.run == "another run")
    #expect(marks.read()?.state == .sending)
  }

  // The resume at launch.

  @Test func aResumeOnAnotherInstanceClearsTheMarkAndLeavesThatInstancesSession() async throws {
    try session()
    let instance = try AttachInstance(script: { _, changes in changes > 0 ? 0 : nil })
    _ = await attach(instance).openPreview(userId: "u1")
    _ = await attach(instance).run(localId: "local", userId: "u1", consent: consent, finish: finish)

    let elsewhere = attach(instance, at: URL(string: "https://other.example")!)
    #expect(await elsewhere.resume(localId: "local", finish: finish) == nil)
    #expect(marks.read() == nil)
    #expect(token.value.withLock { $0 } == "token")
  }

  @Test func aResumeWithNoTokenClearsTheMark() async throws {
    try session()
    let instance = try AttachInstance(script: { _, changes in changes > 0 ? 0 : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    token.value.withLock { $0 = nil }
    let before = instance.syncs.count

    #expect(await attach.resume(localId: "local", finish: finish) == nil)
    #expect(marks.read() == nil)
    #expect(instance.syncs.count == before)
  }

  @Test func aResumeWithNoRecordedConsentClearsTheMark() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.state = .failed
    marks.write(mark)

    #expect(await attach.resume(localId: "local", finish: finish) == nil)
    #expect(marks.read() == nil)
    #expect(token.value.withLock { $0 } == nil)
  }

  @Test func aPreviewCutShortIsNotResumed() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")

    #expect(await attach.resume(localId: "local", finish: finish) == nil)
    #expect(marks.read() == nil)
    #expect(!storeExists)
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })
  }

  @Test func aKillBetweenTheSignInAndThePreviewEndsTheSessionAtTheNextLaunch() async throws {
    let instance = try AttachInstance()
    attach(instance).markSignIn()
    // The sign-in kept its token, then the app was killed before the preview.

    await attach(instance).endSignInCutShort()
    #expect(token.value.withLock { $0 } == nil)
    #expect(instance.events.filter { $0 == "/auth/logout" }.count == 1)
    #expect(marks.signingIn() == nil)
  }

  @Test func aKillDuringASignInEndsItsSessionBesideAnotherInstancesMark() async throws {
    let other = try AttachInstance()
    _ = await attach(other, at: URL(string: "https://other.example")!).openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.state = .offline
    marks.write(mark)
    let instance = try AttachInstance()
    attach(instance).markSignIn()

    #expect(marks.read() == mark, "the other attach's mark stays")
    #expect(marks.signingIn() == origin.absoluteString)
    await attach(instance).endSignInCutShort()
    #expect(token.value.withLock { $0 } == nil)
    #expect(instance.events.filter { $0 == "/auth/logout" }.count == 1)
    #expect(marks.read() == mark)
  }

  @Test func thePreviewClearsTheSignInKey() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    attach.markSignIn()
    _ = await attach.openPreview(userId: "u1")
    #expect(marks.signingIn() == nil)
    await attach.endSignInCutShort()
    #expect(!instance.events.contains("/auth/logout"), "a launch after the preview leaves it to the mark")
  }

  @Test func aStopBeforeTheAccountIsKnownDropsTheSignInMarkAndTheKeptTap() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    let keeper = ConsentKeeper(defaults: defaults)
    let at = Instance(uncheckedOrigin: origin)
    keeper.keep(KeptConsent(version: 1, at: Fixture.t0, postedFor: nil), for: at)
    attach.markSignIn()

    await attach.cancel(userId: nil, keeper: keeper)

    #expect(marks.signingIn() == nil)
    #expect(keeper.kept(for: at) == nil)
    #expect(Array(instance.events.suffix(2)) == ["forget", "/auth/logout"])
  }

  @Test func aStopAfterTheIdentityDropsTheSignInMarkAndTheKeptTap() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    let keeper = ConsentKeeper(defaults: defaults)
    let at = Instance(uncheckedOrigin: origin)
    keeper.keep(KeptConsent(version: 1, at: Fixture.t0, postedFor: nil), for: at)
    attach.markSignIn()

    await attach.cancel(userId: "u1", keeper: keeper)

    #expect(marks.read() == nil)
    #expect(keeper.kept(for: at) == nil)
  }

  // « Pas maintenant ».

  @Test func pasMaintenantDropsThePulledStoreAndEndsTheSessionTokenFirst() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    await attach.cancel(userId: "u1")

    #expect(marks.read() == nil)
    #expect(!storeExists)
    #expect(try rows(local).sets.count == 2)
    #expect(Array(instance.events.suffix(2)) == ["forget", "/auth/logout"])
  }

  @Test func pasMaintenantKeepsAStoreAlreadyHere() async throws {
    _ = try account()
    let attach = attach(try AttachInstance())
    _ = await attach.openPreview(userId: "u1")
    await attach.cancel(userId: "u1")
    #expect(marks.read() == nil)
    #expect(storeExists)
  }

  @Test func pasMaintenantKeepsAPulledStoreWithAQueue() async throws {
    let attach = attach(try AttachInstance())
    _ = await attach.openPreview(userId: "u1")
    try BodyActions(store: account(), now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-05", kg: 70)
    await attach.cancel(userId: "u1")
    #expect(storeExists)
  }

  @Test func aRunSendsInTheBatchSizeTheMarkKept() async throws {
    try session()
    try session(at: 3000)
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.batchSize = 3
    marks.write(mark)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    let sent = instance.syncs.map(\.changes).filter { $0 > 0 }
    #expect(sent == [3, 3, 3, 2])
  }

  @Test func aRunSaysHowManyChangesWentAfterEachBatch() async throws {
    try session()
    try session(at: 3000)
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.batchSize = 3
    marks.write(mark)
    let seen = Mutex<[[Int]]>([])
    let result = await attach.run(
      localId: "local", userId: "u1", consent: consent, finish: finish,
      progress: { sent, total in seen.withLock { $0.append([sent, total]) } })
    #expect(result == .done)
    #expect(seen.withLock { $0 } == [[0, 11], [3, 11], [6, 11], [9, 11], [11, 11]])
  }

  @Test func aResumeAtLaunchPullsABoundedNumberOfRounds() async throws {
    try session()
    // The first batch meets no network; then the server never reaches the end of its rows.
    let instance = try AttachInstance(script: { sync, changes in changes > 0 && sync == 1 ? 0 : nil })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    instance.endless.withLock { $0 = true }
    let before = instance.syncs.count

    #expect(await attach.resume(localId: "local", finish: finish) == .stopped(.failed))
    // One batch, then the launch's rounds.
    #expect(instance.syncs.count == before + 1 + Attach.launchRounds)
  }

  @Test func everyStopAndTheResumeReachOnlyTheAttachRoutes() async throws {
    try session()
    var reached: Set<String> = []
    let instances = try [0, 403, 409, 410, 500].map { status in
      try AttachInstance(script: { sync, changes in changes > 0 && sync < 3 ? status : nil })
    } + [AttachInstance(refusing: "set")]
    for instance in instances {
      token.value.withLock { $0 = "token" }
      let attach = attach(instance)
      _ = await attach.openPreview(userId: "u1")
      _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
      _ = await attach.resume(localId: "local", finish: finish)
      await attach.cancel(userId: "u1")
      reached.formUnion(instance.seen.map(\.path))
    }
    // The resume asks the version first, without the token.
    #expect(reached == ["/api/instance", "/api/sync", "/auth/logout"])
  }

  // Two steps at once.

  @Test func aResumeAndACancelTogetherEndAsOneOrderOrTheOther() async throws {
    try session()
    // Each send of changes is slow, so a step that does not wait for the other runs inside it.
    let instance = try AttachInstance(script: { _, changes in
      if changes > 0 { Thread.sleep(forTimeInterval: 0.3) }
      return nil
    })
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.state = .sending
    mark.consent = consent
    mark.local = "local"
    marks.write(mark)

    let finish = finish
    async let resumed = attach.resume(localId: "local", finish: finish)
    async let cancelled: Void = {
      try? await Task.sleep(for: .milliseconds(100))
      await attach.cancel(userId: "u1")
    }()
    let result = await resumed
    await cancelled

    let held = try rows(instance.server).sets.count
    // Resume first: everything sent. Cancel first: nothing sent.
    #expect((result == .done && held == 2) || (result == nil && held == 0))
    #expect(marks.read() == nil)
  }

  // What a stop drops.

  @Test func aPulledStoreHoldingAnEffortOfItsOwnStays() async throws {
    let attach = attach(try AttachInstance())
    _ = await attach.openPreview(userId: "u1")
    try await account().writer.write {
      try $0.execute(sql: "INSERT INTO efforts (workoutId, row) VALUES ('w', x'00')")
    }
    await attach.cancel(userId: "u1")
    #expect(storeExists)
  }

  @Test func aMarkThatNoLongerReadsIsClearedWithTheStoreItPulled() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    let unread = #"{"account":"u1","origin":"https://belay.example","pulled":true,"state":"gone"}"#
    defaults.set(Data(unread.utf8), forKey: AttachMarks.key)

    #expect(await attach.resume(localId: "local", finish: finish) == nil)
    #expect(defaults.data(forKey: AttachMarks.key) == nil)
    #expect(!storeExists)
  }

  @Test func clearingTheMarkDropsTheStoreItPulled() async throws {
    _ = await attach(try AttachInstance()).openPreview(userId: "u1")
    marks.clear(in: folder)
    #expect(marks.read() == nil)
    #expect(!storeExists)
  }

  @Test func anAttachNeverResumesIntoAnotherLocalStore() async throws {
    let instance = try AttachInstance()
    let attach = attach(instance)
    _ = await attach.openPreview(userId: "u1")
    var mark = try #require(marks.read())
    mark.state = .sending
    mark.consent = consent
    mark.local = "erased"
    marks.write(mark)
    _ = try AccountStore.openLocal(id: "erased", in: folder)
    try AccountStore.removeLocal(id: "erased", in: folder)

    let next = try AccountStore.openLocal(id: "next", in: folder)
    try BodyActions(store: next, now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-05", kg: 70)
    #expect(await attach.resume(localId: "next", finish: finish) == nil)
    #expect(marks.read() == nil)
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })
  }

  /// An instance whose account holds weigh-ins on `days` days, the last one 2026-11-05, written
  /// before this phone's.
  func instance(holding days: Int) throws -> AttachInstance {
    let instance = try AttachInstance()
    let changes = (0..<days).map { i in
      Change.weight(WeightChange(date: "2026-11-0\(5 - i)", weightKg: 80, at: Fixture.time(-60)))
    }
    _ = try instance.server.importChanges(changes)
    return instance
  }
}

// The sealed finish: the local store erased once the account holds it all, and what moves with it.

extension AttachTests {
  func weigh(_ date: String, _ kg: Double, minutes: Double = 0) throws {
    try BodyActions(store: local, now: { Fixture.t0.addingTimeInterval(minutes * 60) }, timeZone: .gmt)
      .weigh(date: date, kg: kg)
  }

  func sent(_ instance: AttachInstance) async throws -> Attach {
    let attach = attach(instance)
    #expect(await attach.openPreview(userId: "u1") == nil)
    return attach
  }

  @Test func theLocalStoreGoesAfterTheFirstCompleteSync() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    #expect(!localExists)
    #expect(try rows(account()).sets.count == 2)
    #expect(marks.read() == nil)
    // Sealed once, never given back: the store is gone. The last user before the id goes.
    #expect(finishing.seen == ["seal", "adopt u1", "forgetLocal"])
    // The session now belongs to the account: kept.
    #expect(token.value.withLock { $0 } == "token")
    #expect(!instance.events.contains("/auth/logout"))
  }

  @Test func healthRecordsMoveWithIt() async throws {
    try session()
    try await local.writer.write { db in
      try db.execute(sql: "INSERT INTO healthSettings (key, row) VALUES (1, x'01')")
      try db.execute(sql: "INSERT INTO healthWritten (key, row) VALUES ('mine', x'01'), ('both', x'01')")
      try db.execute(sql: "INSERT INTO stepsWritten (date, value) VALUES ('2026-11-05', 100), ('2026-11-06', 200)")
    }
    let attach = try await sent(try AttachInstance())
    try await account().writer.write { db in
      try db.execute(sql: "INSERT INTO healthWritten (key, row) VALUES ('theirs', x'02'), ('both', x'02')")
      try db.execute(sql: "INSERT INTO stepsWritten (date, value) VALUES ('2026-11-06', 900)")
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    let held = try await account().writer.read { db in
      (
        written: try Row.fetchAll(db, sql: "SELECT key, hex(row) AS row FROM healthWritten ORDER BY key")
          .map { "\($0["key"] as String)=\($0["row"] as String)" },
        settings: try Int.fetchOne(db, sql: "SELECT count(*) FROM healthSettings")
      )
    }
    #expect(held.written == ["both=02", "mine=01", "theirs=02"])
    #expect(try account().stepsWritten() == ["2026-11-05": 100, "2026-11-06": 900])
    #expect(held.settings == 1)
  }

  @Test func theEffortsMoveWithoutReplacingTheAccounts() async throws {
    let settled = try session()
    let bare = try session(at: 3000)
    let both = try session(at: 6000)
    try local.giveEffort(workoutId: settled, floor: 3)
    try local.settleEffort(workoutId: settled, at: Fixture.time(40))
    try local.giveEffort(workoutId: bare, floor: nil)
    try local.giveEffort(workoutId: both, floor: 1)
    let attach = try await sent(try AttachInstance())
    try account().giveEffort(workoutId: both, floor: 5)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    let efforts = try account().efforts()
    #expect(efforts.count == 3)
    #expect(try account().effort(workoutId: settled) == SessionEffort(workoutId: settled, floor: 3, settled: true, relatedAt: nil))
    #expect(try account().effort(workoutId: bare)?.floor == nil)
    #expect(try account().effort(workoutId: both)?.floor == 5)
  }

  @Test func theAccountHoldsTheLocalEffortsOnce() async throws {
    let w = try session()
    try local.giveEffort(workoutId: w, floor: 3)
    try local.settleEffort(workoutId: w, at: Fixture.time(40))
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    let row = try #require(try rows(account()).workouts.first { $0.id == w })
    #expect(row.effort == 3 && row.effortAt == Fixture.time(40))
    #expect(try rows(instance.server).workouts.first { $0.id == w }?.effort == 3)
    #expect(try account().outbox(limit: nil).isEmpty)
  }

  @Test func theEffortsTableMovesOnlyThisPhonesBookkeeping() async throws {
    let w = try session()
    try local.giveEffort(workoutId: w, floor: 3)
    try local.settleEffort(workoutId: w, at: Fixture.time(40))
    try local.markEffortRelated(workoutId: w, floor: 3, at: Fixture.time(45))
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    #expect(
      try account().effort(workoutId: w)
        == SessionEffort(workoutId: w, floor: 3, settled: true, relatedAt: Fixture.time(45), relatedFloor: 3))
    // Settling again on the account finds the effort already its own: nothing queued twice.
    try account().settleEndedEfforts(except: nil, at: Fixture.time(90))
    #expect(try account().outbox(limit: nil).isEmpty)
  }

  @Test func anEffortOnlyTheAccountHoldsIsNoOverlap() async throws {
    let w = try session()
    let instance = try AttachInstance()
    _ = try instance.server.importChanges(
      try changesFromRows(try rows(local), exportedAt: Fixture.time(60))
        + [.workout(WorkoutChange(id: w, at: Fixture.time(50), edit: .effort(4)))])
    let attach = try await sent(instance)
    #expect(try rows(account()).workouts.first { $0.id == w }?.effort == 4)

    let plan = try attach.plan(local: local, userId: "u1")
    #expect(!plan.overlap.contains { $0.field == "effort" })
  }

  @Test func aCopyCutBeforeTheEraseRepeatsAndTheAccountStoreStays() async throws {
    let w = try session()
    try local.giveEffort(workoutId: w, floor: 2)
    let attach = try await sent(try AttachInstance())
    // The erase's marking fails once, as a kill there would leave it: the copy is in, the local
    // store still here.
    let folder = folder
    let locked = Mutex(false)
    finishing.atAdopt.withLock {
      $0 = {
        guard !locked.withLock({ $0 }) else { return }
        locked.withLock { $0 = true }
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
      }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.failed))
    #expect(marks.read()?.pulled == false)
    #expect(try account().effort(workoutId: w)?.floor == 2)
    // A stop now never deletes the store holding the copy.
    await attach.cancel(userId: "u1")
    #expect(storeExists)

    token.value.withLock { $0 = "token" }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    let again = try await sent(try AttachInstance())
    #expect(await again.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    #expect(try account().efforts().count == 1)
    #expect(!localExists)
  }

  @Test func aWriteAtEachPasssSealIsSentInAnotherPass() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    let local: @Sendable () throws -> AccountStore = { [folder] in try AccountStore.openLocal(id: "local", in: folder) }
    finishing.atSeal.withLock {
      $0 = { pass in
        guard pass <= 2 else { return }
        try BodyActions(store: local(), now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-0\(pass)", kg: 70)
      }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    #expect(try rows(instance.server).weights.map(\.date) == ["2026-11-01", "2026-11-02"])
    #expect(finishing.seen == ["seal", "unseal", "seal", "unseal", "seal", "adopt u1", "forgetLocal"])
  }

  @Test func aSeanceOpenedAtTheLastPasssSealStopsTheRunAsBusy() async throws {
    try session()
    let attach = try await sent(try AttachInstance())
    let local: @Sendable () throws -> AccountStore = { [folder] in try AccountStore.openLocal(id: "local", in: folder) }
    finishing.atSeal.withLock {
      $0 = { pass in
        if pass < 5 {
          try BodyActions(store: local(), now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-0\(pass)", kg: 70)
        } else {
          _ = try local().startWorkout(Fixture.start(Fixture.id(9000), at: 9000), now: Fixture.t0.addingTimeInterval(9000 * 60))
        }
      }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .busy)
    #expect(marks.read()?.state == .offline)
    #expect(finishing.seen.count { $0 == "seal" } == 5)
    #expect(localExists)
  }

  @Test func aSeanceOpenedDuringTheRunStopsItAsBusy() async throws {
    try session()
    let attach = try await sent(try AttachInstance())
    let local: @Sendable () throws -> AccountStore = { [folder] in try AccountStore.openLocal(id: "local", in: folder) }
    finishing.atSeal.withLock {
      $0 = { _ in _ = try local().startWorkout(Fixture.start(Fixture.id(9000), at: 9000), now: Fixture.t0.addingTimeInterval(9000 * 60)) }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .busy)
    #expect(marks.read()?.state == .offline)
    #expect(finishing.seen == ["seal", "unseal"])
    #expect(localExists)
  }

  @Test func aSeanceOpenedAsTheRunStartsIsReadWithTheRows() async throws {
    try session()
    // Opened while the preview's pull answers: the run's one read sees it with the rows.
    let local: @Sendable () throws -> AccountStore = { [folder] in try AccountStore.openLocal(id: "local", in: folder) }
    let instance = try AttachInstance(onSync: { _ in
      _ = try? local().startWorkout(Fixture.start(Fixture.id(9000), at: 9000), now: Fixture.t0.addingTimeInterval(9000 * 60))
    })
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .busy)
    #expect(instance.syncs.allSatisfy { $0.changes == 0 })
    #expect(finishing.seen.isEmpty)
  }

  @Test func anErrorAfterTheSealGivesTheStoreBack() async throws {
    try session()
    let attach = try await sent(try AttachInstance())
    let file = AccountStore.localFileURL(id: "local", in: folder)
    let aside = folder.appendingPathComponent("aside.sqlite")
    finishing.atSeal.withLock {
      $0 = { _ in try FileManager.default.moveItem(at: file, to: aside) }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.failed))
    #expect(finishing.seen == ["seal", "unseal"])
    #expect(marks.read()?.state == .failed)
  }

  @Test func abandonThenFinish() async throws {
    try session()
    try weigh("2026-11-05", 70)
    let attach = try await sent(try AttachInstance(refusing: "weight"))
    guard case .refused(let refused) = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    else { return #expect(Bool(false)) }
    #expect(refused.count == 1)
    #expect(localExists)

    #expect(await attach.abandonRefused(localId: "local", userId: "u1", finish: finish) == .done)
    #expect(!localExists)
    #expect(try rows(account()).sets.count == 2)
  }

  @Test func aWeighInWrittenAfterTheRefusalStillHoldsTheFinish() async throws {
    try weigh("2026-11-05", 70)
    let attach = try await sent(try AttachInstance(refusing: "weight"))
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    try weigh("2026-11-05", 71, minutes: 60)
    guard case .refused = await attach.abandonRefused(localId: "local", userId: "u1", finish: finish)
    else { return #expect(Bool(false)) }
    #expect(localExists)
  }

  @Test(arguments: [403, 409, 410])
  func aStopThatEndsTheAttachEndsTheSession(status: Int) async throws {
    try session()
    let instance = try AttachInstance(script: { _, changes in changes > 0 ? status : nil })
    let attach = try await sent(instance)
    _ = await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    #expect(token.value.withLock { $0 } == nil)
    let events = instance.events
    let forget = try #require(events.firstIndex(of: "forget"))
    #expect(events.firstIndex(of: "/auth/logout").map { $0 > forget } == true)
  }

  @Test func aCancelledResumeMovesNothing() async throws {
    try session()
    let attach = try await sent(try AttachInstance())
    var mark = try #require(marks.read())
    mark.state = .sending
    mark.consent = consent
    mark.local = "local"
    marks.write(mark)
    let finish = finish
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await attach.resume(localId: "local", finish: finish)
    }
    #expect(await task.value != .done)
    #expect(localExists)
    #expect(finishing.seen.isEmpty)
  }

  /// The account's weigh-in for a day this phone already wrote into Santé under the local
  /// account's tag: Santé ends with one weigh-in for that day, under the account's tag.
  var localPath: String { AccountStore.localFileURL(id: "local", in: folder).path }

  /// « Effacer »'s first part runs before any await: a kill right after it never reopens the store.
  @Test func theLocalEraseMarksTheFilesAndDropsTheIdBeforeItWaits() throws {
    defaults.set("local", forKey: "belay.local")
    #expect(LocalErase.begin(id: "local", in: folder, defaults: defaults, key: "belay.local"))
    #expect(!localExists)
    #expect(FileManager.default.fileExists(
      atPath: folder.appendingPathComponent("erasing.belay.local@local.sqlite").path))
    #expect(defaults.string(forKey: "belay.local") == nil)
  }

  @Test func theDelayedEraseKeepsALocalIdStartedMeanwhile() async throws {
    defaults.set("local", forKey: "belay.local")
    await AttachGate.shared.enter()
    #expect(LocalErase.begin(id: "local", in: folder, defaults: defaults, key: "belay.local"))
    let folder = folder
    // UserDefaults is documented thread-safe.
    nonisolated(unsafe) let defaults = defaults
    let ended = Task { await LocalErase.end(in: folder, defaults: defaults) }
    defaults.set("next", forKey: "belay.local")
    await AttachGate.shared.leave()
    await ended.value
    #expect(defaults.string(forKey: "belay.local") == "next")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix("erasing.") })
  }

  /// The store renamed, its side file not: the erase counts as done, and nothing of it is left
  /// where a launch would open it again.
  @Test func anEraseCutAfterItsFirstRenameLeavesNoFileAtTheStoresPlace() throws {
    try Data("wal".utf8).write(to: URL(fileURLWithPath: localPath + "-wal"))
    let blocked = folder.appendingPathComponent("erasing.belay.local@local.sqlite-wal")
    try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: true)
    try Data().write(to: blocked.appendingPathComponent("held"))
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: blocked.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path) }
    defaults.set("local", forKey: "belay.local")

    #expect(LocalErase.begin(id: "local", in: folder, defaults: defaults, key: "belay.local"))
    #expect(!FileManager.default.fileExists(atPath: localPath))
    #expect(!FileManager.default.fileExists(atPath: localPath + "-wal"))
    #expect(defaults.string(forKey: "belay.local") == nil)
  }

  @Test func anEraseThatMarksNothingKeepsTheId() throws {
    defaults.set("local", forKey: "belay.local")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    #expect(!LocalErase.begin(id: "local", in: folder, defaults: defaults, key: "belay.local"))
    #expect(defaults.string(forKey: "belay.local") == "local")
    #expect(localExists)
  }

  @Test func aRunWithNoConsentEndsTheSession() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: nil, finish: finish) == .stopped(.consent))
    #expect(token.value.withLock { $0 } == nil)
    #expect(instance.events.contains("/auth/logout"))
  }

  @Test func aRunWhoseLocalStoreIsGoneEndsTheSession() async throws {
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    try AccountStore.removeLocal(id: "local", in: folder)
    #expect(await attach.abandonRefused(localId: "local", userId: "u1", finish: finish) == .stopped(.failed))
    #expect(token.value.withLock { $0 } == nil)
  }

  @Test func theFinishSweepsTheLocalStoresExport() async throws {
    try session()
    let export = ExportFolder(holder: "local")
    let file = try export.write(BuiltExport(name: "left.json", data: Data("{}".utf8), behind: false, lastSync: nil))
    let attach = try await sent(try AttachInstance())
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    #expect(!FileManager.default.fileExists(atPath: file.path))
  }

  @Test func aWeighInMovedWithTheHealthStateStaysOneInSante() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(86_400)
    try local.setHealthOn(true, now: Fixture.t0.addingTimeInterval(-86_400))
    try weigh(day, 72)
    let sante = Sante()
    _ = await runHealth(store: local, writer: sante, owner: ownerOf("local"), now: now, timeZone: .gmt)
    #expect(try local.healthWritten()[weighingKey(day)] != nil)
    let instance = try AttachInstance()
    _ = try instance.server.importChanges([
      .weight(WeightChange(date: day, weightKg: 71.5, at: Fixture.time(600)))
    ])
    try local.askHealthHistory()
    let attach = try await sent(instance)
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    // The history's state moves with the rest of the phone's Health settings.
    #expect(try account().healthSettings().history == .asked)

    _ = await runHealth(store: try account(), writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    _ = await runHealth(store: try account(), writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    let held = await sante.weighIns
    #expect(held.count == 1)
    #expect(held[weighingSyncId(owner: ownerOf("u1"), date: day)] == 71.5)
  }

  /// The account's store as an attach leaves it: the local account's weigh-in of `day` moved
  /// under its Santé id as `kept`, the account on since two days after `day`, with `kg` that day.
  func movedWeighIn(_ day: String, _ kept: HealthWritten, kg: Double) throws -> AccountStore {
    let account = try account()
    try account.setHealthOn(true, now: Fixture.t0.addingTimeInterval(2 * 86_400))
    try BodyActions(store: account, now: { Fixture.t0 }, timeZone: .gmt).weigh(date: day, kg: kg)
    try account.recordHealthWritten(weighingSyncId(owner: ownerOf("local"), date: day), kept)
    return account
  }

  @Test func aRemovedSampleGoesBackUnderTheAccountBeforeItsOwnTurnOn() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(3 * 86_400)
    let account = try movedWeighIn(day, .weighing(version: 1, kg: 79), kg: 79)
    let sante = Sante()
    await sante.put(weighingSyncId(owner: ownerOf("local"), date: day), 79)

    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    #expect(await sante.weighIns == [weighingSyncId(owner: ownerOf("u1"), date: day): 79])
  }

  @Test func aMovedDayTheLocalStoreHadRemovedIsNotWrittenBack() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(3 * 86_400)
    let account = try movedWeighIn(day, .removed(version: 1), kg: 79)
    let sante = Sante()

    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    #expect(await sante.weighIns.isEmpty)
    #expect(try account.healthWritten().isEmpty)
  }

  @Test func aRemovalSanteKeepsRefusingGivesTheDayBackToTheAccountsPlan() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(3 * 86_400)
    let account = try movedWeighIn(day, .weighing(version: 1, kg: 79), kg: 82)
    let sante = Sante()
    let foreign = weighingSyncId(owner: ownerOf("local"), date: day)
    await sante.put(foreign, 79)
    await sante.refuseDeletes(true)
    let own = weighingSyncId(owner: ownerOf("u1"), date: day)
    // The history asked lifts the skip of a day before the switch: the day must still wait.
    try account.askHealthHistory()

    for _ in 1..<movedRemovalTries {
      _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    }
    #expect(await sante.weighIns[own] == nil, "still waiting for the removal")
    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    #expect(await sante.weighIns[own] == 82)
    #expect(try account.healthWritten()[foreign] == nil)
  }

  /// An asked history whose only weigh-ins from before the switch are held under another
  /// account's id, the removal denied: the history stays asked, as on the web.
  @Test func aDeniedRemovalOfAMovedWeighInKeepsTheHistoryAsked() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(3 * 86_400)
    let account = try movedWeighIn(day, .weighing(version: 1, kg: 79), kg: 79)
    let sante = Sante()
    await sante.put(weighingSyncId(owner: ownerOf("local"), date: day), 79)
    await sante.denyDeletes(true)
    try account.askHealthHistory()

    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    #expect(try account.healthSettings().history == .asked)
  }

  /// Days held elsewhere never block the history for good once weigh-ins are allowed.
  @Test func weighInsHeldElsewhereLetAnAllowedAskedHistoryBeSent() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(3 * 86_400)
    let account = try movedWeighIn(day, .weighing(version: 1, kg: 79), kg: 79)
    let sante = Sante()
    await sante.put(weighingSyncId(owner: ownerOf("local"), date: day), 79)
    await sante.refuseDeletes(true)
    try account.askHealthHistory()

    _ = await runHealth(store: account, writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)

    #expect(try account.healthSettings().history == .sent)
  }

  /// A weigh-in save under way when the seal cancels the local store's Health run: Santé answers
  /// after the cancel, the run records it before it stops, and the account's runs replace it.
  @Test func aWeighInSavedAsTheSealCancelsTheRunStaysOneInSante() async throws {
    let day = toISODate(Fixture.t0, timeZone: .gmt)
    let now = Fixture.t0.addingTimeInterval(86_400)
    try local.setHealthOn(true, now: Fixture.t0.addingTimeInterval(-86_400))
    try weigh(day, 72)
    let sante = Sante()
    await sante.hold()
    let kept = try AccountStore.openLocal(id: "local", in: folder)
    let runs = await HealthRuns(writer: sante, now: { now })
    await runs.trigger(store: kept, owner: ownerOf("local"))
    while !(await sante.saving) { await Task.yield() }
    let attach = try await sent(try AttachInstance())
    let finish = AttachFinish(
      seal: {
        await runs.cancel()
        await sante.release()
        await runs.idle()
        return (closed: kept.close(), unseal: {})
      }, adopt: { _ in }, forgetLocal: {})
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)

    _ = await runHealth(store: try account(), writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    _ = await runHealth(store: try account(), writer: sante, owner: ownerOf("u1"), now: now, timeZone: .gmt)
    #expect(await sante.weighIns.count == 1)
  }

  @Test func aSealThatCannotCloseTheStoreNeverErases() async throws {
    try session()
    let attach = try await sent(try AttachInstance())
    let finishing = finishing
    let finish = AttachFinish(
      seal: { (closed: false, unseal: { finishing.note("unseal") }) },
      adopt: { _ in finishing.note("adopt") }, forgetLocal: { finishing.note("forgetLocal") })
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .stopped(.failed))
    #expect(localExists)
    #expect(finishing.seen == ["unseal"])
    #expect(marks.read()?.state == .failed)
    #expect(try account().efforts().isEmpty)
  }

  @Test func aWriteThroughTheScreensStoreAfterTheSealNeverGetsLost() async throws {
    try session()
    let instance = try AttachInstance()
    let attach = try await sent(instance)
    // The screens' one store, held across the run: the seal closes it.
    let kept = try AccountStore.openLocal(id: "local", in: folder)
    finishing.atSeal.withLock { $0 = { _ in kept.close() } }
    let wrote = Mutex<Bool?>(nil)
    finishing.atAdopt.withLock {
      $0 = {
        let ok = (try? BodyActions(store: kept, now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-05", kg: 70)) != nil
        wrote.withLock { $0 = ok }
      }
    }
    #expect(await attach.run(localId: "local", userId: "u1", consent: consent, finish: finish) == .done)
    let reached = try rows(instance.server).weights.contains { $0.date == "2026-11-05" }
    #expect(wrote.withLock { $0 } == false || reached)
  }

  @Test func aClosedStoreRefusesEveryAccess() throws {
    let kept = try AccountStore.openLocal(id: "local", in: folder)
    #expect(kept.close())
    #expect(throws: (any Error).self) { try kept.healthSettings() }
    #expect(throws: (any Error).self) { try BodyActions(store: kept, now: { Fixture.t0 }, timeZone: .gmt).weigh(date: "2026-11-05", kg: 70) }
  }

  @Test func anEraseLandingDuringARunLeavesNoMark() async throws {
    try session()
    let instance = try AttachInstance(script: { _, changes in
      if changes > 0 { Thread.sleep(forTimeInterval: 0.3) }
      return nil
    })
    let attach = try await sent(instance)
    let finish = finish
    let consent = consent
    async let ran = attach.run(localId: "local", userId: "u1", consent: consent, finish: finish)
    try await Task.sleep(for: .milliseconds(100))
    let marks = marks
    await marks.clear(in: folder) {}
    _ = await ran
    #expect(marks.read() == nil)
  }
}
