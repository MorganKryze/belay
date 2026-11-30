import Foundation
import Synchronization
import Testing

@testable import BelayCore

// The instance's privacy notice read before sign-in, the consent kept on the phone until a session
// exists, its one recording with the server, and the sync's answers for a missing consent and a
// deleted account.

/// A server answering each path from the test's table, keeping every request it was sent.
private final class PathServer: HTTPClient, Sendable {
  typealias Answer = @Sendable (URLRequest) throws -> (Int, String)
  private let answers: Mutex<[String: Answer]>
  private let seen = Mutex<[URLRequest]>([])

  init(_ answers: [String: Answer]) { self.answers = Mutex(answers) }

  func answer(_ path: String, _ answer: @escaping Answer) { answers.withLock { $0[path] = answer } }

  var requests: [URLRequest] { seen.withLock { $0 } }
  func requests(to path: String) -> [URLRequest] { requests.filter { $0.url?.path == path } }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    seen.withLock { $0.append(request) }
    let path = request.url?.path ?? ""
    guard let answer = answers.withLock({ $0[path] }) else { throw URLError(.cannotFindHost) }
    let (status, body) = try answer(request)
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (Data(body.utf8), response)
  }
}

private let instance = Instance(uncheckedOrigin: URL(string: "https://belay.example.org")!)
private let other = Instance(uncheckedOrigin: URL(string: "https://other.example.org")!)
private let tapped = Date(timeIntervalSince1970: 1_800_000_000)

private func instanceAnswer(version: Int) -> String {
  #"{"app":"belay","api":\#(Bounds.apiVersion),"origin":"https://belay.example.org","consentVersion":\#(version),"privacy":{"operator":"Ada","contact":"privacy@example.org","support":null,"location":"France","backupDays":14}}"#
}

private func keeper() -> ConsentKeeper {
  let name = "consent-tests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return ConsentKeeper(defaults: defaults)
}

private func notice(_ version: Int) -> Notice {
  Notice(version: version, privacy: Privacy(operator: nil, contact: nil, support: nil, location: nil, backupDays: nil))
}

@Suite struct ConsentTests {
  @Test func theNoticeIsReadFromTheInstanceBeforeSignIn() async throws {
    let server = PathServer(["/api/instance": { _ in (200, instanceAnswer(version: 3)) }])
    let read = try #require(await Instance.notice(at: instance, using: server))
    #expect(read.version == 3)
    #expect(
      read.privacy
        == Privacy(operator: "Ada", contact: "privacy@example.org", support: nil, location: "France", backupDays: 14))
    let request = try #require(server.requests.first)
    // Public: no session exists yet, so nothing names one.
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    // An instance that serves no notice, or is not reached, gives none.
    let old = PathServer(["/api/instance": { _ in (200, #"{"app":"belay","api":1,"origin":"https://belay.example.org"}"#) }])
    #expect(await Instance.notice(at: instance, using: old) == nil)
    #expect(await Instance.notice(at: instance, using: PathServer([:])) == nil)
  }

  @Test func anAcceptedConsentIsKeptPerOriginAndPostedOnceAfterSignIn() async throws {
    let keeper = keeper()
    keeper.accept(notice(2), at: instance, on: tapped)
    #expect(keeper.kept(for: instance) == KeptConsent(version: 2, at: tapped, postedFor: nil))
    #expect(keeper.kept(for: other) == nil)

    let server = PathServer(["/api/consent": { _ in (204, "") }])
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .recorded)
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .nothingKept)
    let posts = server.requests(to: "/api/consent")
    try #require(posts.count == 1)
    let post = posts[0]
    #expect(post.httpMethod == "POST")
    #expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer t1")
    let body = try #require(post.httpBody)
    let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    #expect(sent["version"] as? Int == 2)
    #expect(sent["at"] as? String == "2027-01-15T08:00:00Z")
    #expect(sent["account"] as? String == "u1", "the server checks the consent is for this account")
    // Recorded, the tap is no longer the phone's to keep: another account here is asked anew.
    #expect(keeper.kept(for: instance) == nil)
    #expect(keeper.asks(notice(2), at: instance))
    #expect(await keeper.post(userId: "u2", token: "t2", at: instance, using: server) == .nothingKept)
    #expect(server.requests.count == 1)

    // Nothing kept for an origin: nothing is sent there.
    #expect(await keeper.post(userId: "u1", token: "t1", at: other, using: server) == .nothingKept)
    #expect(server.requests.count == 1)
  }

  @Test func aFailedPostIsRetriedBeforeTheNextSync() async throws {
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    let server = PathServer(["/api/consent": { _ in (503, "") }])
    let store = try AccountStore.inMemory(userId: "u1")
    let transport = ScriptedTransport { _, _ in Fixture.ok() }
    let engine = SyncEngine(
      userId: "u1", store: store, transport: transport, probe: nil,
      consent: ConsentSender(keeper: keeper, userId: "u1", token: "t1", instance: instance, client: server),
      onLanded: {})

    await engine.sync()
    #expect(server.requests(to: "/api/consent").count == 1)
    #expect(keeper.kept(for: instance)?.postedFor == nil)

    server.answer("/api/consent") { _ in (204, "") }
    await engine.sync()
    #expect(server.requests(to: "/api/consent").count == 2)
    #expect(keeper.kept(for: instance) == nil)
    await engine.sync()
    #expect(server.requests(to: "/api/consent").count == 2)
  }

  @Test func aConsentRecordedForOneAccountIsNeverSentForAnother() async throws {
    let keeper = keeper()
    keeper.keep(KeptConsent(version: 1, at: tapped, postedFor: "u1"), for: instance)
    let server = PathServer(["/api/consent": { _ in (204, "") }])
    #expect(await keeper.post(userId: "u2", token: "t2", at: instance, using: server) == .nothingKept)
    #expect(server.requests.isEmpty)
    #expect(keeper.kept(for: instance) == nil)
  }

  @Test(arguments: [
    (409, #"{"error":"consent_version"}"#, SyncStatus.consentRequired),
    (410, #"{"error":"account_deleted"}"#, .accountDeleted),
  ])
  func aRefusedConsentStopsTheSyncBeforeAnythingIsSent(status: Int, body: String, expected: SyncStatus)
    async throws
  {
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    let server = PathServer(["/api/consent": { _ in (status, body) }])
    let store = try AccountStore.inMemory(userId: "u1")
    let transport = ScriptedTransport { _, _ in Fixture.ok() }
    let engine = SyncEngine(
      userId: "u1", store: store, transport: transport, probe: nil,
      consent: ConsentSender(keeper: keeper, userId: "u1", token: "t1", instance: instance, client: server),
      onLanded: {})
    await engine.sync()
    #expect(await engine.status == expected)
    #expect(await transport.requests.isEmpty)
    #expect(keeper.kept(for: instance) == nil)
  }

  @Test func a403ConsentRequiredHoldsTheQueueAndKeepsTheToken() async throws {
    let client = PathServer(["/api/sync": { _ in (403, #"{"error":"consent_required"}"#) }])
    let http = HTTPTransport(instance: instance, token: "t1", client: client)
    let request = SyncRequest(account: "u1", cursor: "0", changes: [])
    #expect(await http.send(request).status == .consentRequired)

    let store = try AccountStore.inMemory(userId: "u1")
    let w = Fixture.id()
    _ = try store.startWorkout(Fixture.start(w), now: Fixture.t0)
    try store.recordChanges([Fixture.note(w, "kept", at: 1)], active: .keep)
    let queued = try store.outbox(limit: 10).count
    let engine = SyncEngine(userId: "u1", store: store, transport: http, probe: nil, onLanded: {})
    await engine.sync()
    #expect(await engine.status == .consentRequired)
    #expect(try store.outbox(limit: 10).count == queued)
    #expect(queued == 2)
    // Not a refused session: the token stays, so no sign-in is asked.
    #expect(await engine.status != .expired)
  }

  @Test func a410SaysTheAccountWasDeleted() async throws {
    let gone: PathServer.Answer = { _ in (410, #"{"error":"account_deleted"}"#) }
    let server = PathServer(["/api/me": gone, "/api/sync": gone, "/api/consent": gone])
    let request = SyncRequest(account: "u1", cursor: "0", changes: [])
    #expect(await HTTPTransport(instance: instance, token: "t1", client: server).send(request).status == .accountDeleted)
    #expect(await me(token: "t1", at: instance, using: server) == .failure(.accountDeleted))
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .accountDeleted)
  }

  // A 410 counts only with the deleted account's code: a proxy's bare 410 says nothing of the
  // account, so it must never erase the phone's store.
  static let bare410Bodies = ["{}", "", #"{"error":"gone"}"#, "<html>Gone</html>"]

  @Test(arguments: bare410Bodies)
  func aSyncAnsweredABare410IsNotADeletedAccount(body: String) async throws {
    let server = PathServer(["/api/sync": { _ in (410, body) }])
    let request = SyncRequest(account: "u1", cursor: "0", changes: [])
    #expect(await HTTPTransport(instance: instance, token: "t1", client: server).send(request).status == .failed)
  }

  @Test(arguments: bare410Bodies)
  func aMeAnsweredABare410IsNotADeletedAccount(body: String) async throws {
    let server = PathServer(["/api/me": { _ in (410, body) }])
    #expect(await me(token: "t1", at: instance, using: server) == .failure(.unavailable))
  }

  @Test(arguments: bare410Bodies)
  func aConsentAnsweredABare410IsNotADeletedAccount(body: String) async throws {
    let server = PathServer(["/api/consent": { _ in (410, body) }])
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .failed)
  }

  @Test func anotherNoticeVersionAsksAgain() async throws {
    let keeper = keeper()
    #expect(keeper.asks(notice(1), at: instance))
    keeper.accept(notice(1), at: instance, on: tapped)
    #expect(!keeper.asks(notice(1), at: instance))
    #expect(keeper.asks(notice(2), at: instance))
    #expect(keeper.asks(notice(1), at: other))

    // The server holds a newer notice than the one accepted: the kept consent goes, to be asked again.
    let server = PathServer(["/api/consent": { _ in (409, #"{"error":"consent_version"}"#) }])
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .outdated)
    #expect(keeper.kept(for: instance) == nil)
    #expect(keeper.asks(notice(1), at: instance))
  }

  @Test func aTapForAnotherAccountIsDroppedUnsent() async throws {
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    let server = PathServer(["/api/consent": { _ in (409, #"{"error":"wrong_account"}"#) }])
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .nothingKept)
    #expect(keeper.kept(for: instance) == nil)
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .nothingKept)
    #expect(server.requests.count == 1, "the dropped tap is never sent again")
  }

  @Test func anyOther409IsKeptToRetry() async throws {
    let keeper = keeper()
    keeper.accept(notice(1), at: instance, on: tapped)
    let server = PathServer(["/api/consent": { _ in (409, #"{"error":"something_else"}"#) }])
    #expect(await keeper.post(userId: "u1", token: "t1", at: instance, using: server) == .failed)
    #expect(keeper.kept(for: instance) == KeptConsent(version: 1, at: tapped, postedFor: nil))
  }
}

@Suite struct ConsentRefusalAndContactTests {
  @Test func refusingForgetsAnOlderKeptTap() {
    let keeper = keeper()
    keeper.accept(notice(2), at: instance, on: tapped)
    keeper.forget(at: instance)
    #expect(keeper.kept(for: instance) == nil)
    #expect(keeper.asks(notice(2), at: instance))
  }

  @Test func anEmailIsShownWithoutItsSchemeAndLinkedAsMail() {
    let mail = Contact("mailto:privacy@example.org")
    #expect(mail.shown == "privacy@example.org")
    #expect(mail.link == URL(string: "mailto:privacy@example.org"))
    let bare = Contact("privacy@example.org")
    #expect(bare.shown == "privacy@example.org")
    #expect(bare.link == URL(string: "mailto:privacy@example.org"))
  }

  @Test func onlyHttpsAndMailAreLinked() {
    let page = Contact("https://example.org/aide")
    #expect(page.shown == "https://example.org/aide")
    #expect(page.link == URL(string: "https://example.org/aide"))
    for plain in ["https:foo", "http://example.org", "javascript:alert(1)", "tel:+33100000000", "Le club, 3 rue du Roc"] {
      let contact = Contact(plain)
      #expect(contact.shown == plain)
      #expect(contact.link == nil, "\(plain)")
    }
  }
}

@Suite struct NoticeValueTests {
  @Test func theOperatorsNameIsReadAndAnAbsurdBackupIsUnset() throws {
    func read(_ days: String) throws -> Privacy {
      try JSONDecoder().decode(
        Privacy.self, from: Data(#"{"operatorName":"Club du Rocher","operator":"mailto:a@b.org","backupDays":\#(days)}"#.utf8))
    }
    #expect(try read("30").operatorName == "Club du Rocher")
    #expect(try read("30").backupDays == 30)
    #expect(try read("-1").backupDays == nil)
    #expect(try read("100000").backupDays == nil)
    #expect(try read("1.5").backupDays == nil)
  }
}
