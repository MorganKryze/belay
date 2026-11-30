import Foundation
import Synchronization
import Testing

@testable import BelayCore

// « Supprimer mon compte »: one post to the instance, taken as done on a 204 or on the 410 a retry
// meets after a lost 204, and an erase on the phone that marks the account's files first, so a
// kill midway is finished at the next launch and never takes another account's files.

/// A server answering `/api/me/delete` from the test's list, one answer per request, keeping each.
private final class DeleteServer: HTTPClient, Sendable {
  typealias Answer = @Sendable () throws -> (Int, String)
  private let answers: Mutex<[Answer]>
  private let seen = Mutex<[URLRequest]>([])

  init(_ answers: [Answer]) { self.answers = Mutex(answers) }

  var requests: [URLRequest] { seen.withLock { $0 } }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    seen.withLock { $0.append(request) }
    let answer = answers.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    guard let answer else { throw URLError(.cannotFindHost) }
    let (status, body) = try answer()
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (Data(body.utf8), response)
  }
}

private let origin = URL(string: "https://belay.example.org")!
private let instance = Instance(uncheckedOrigin: origin)
private let gone = #"{"error":"account_deleted"}"#

private func folder() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(
    "DeleteAccountTests.\(UUID().uuidString)", isDirectory: true)
}

/// An account's store with its side files and its tools' memory, written in `dir`.
private func accountFiles(_ userId: String, _ origin: URL, in dir: URL) throws {
  try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.url(userId: userId, origin: origin, in: dir))
  let store = AccountStore.fileURL(userId: userId, origin: origin, in: dir).path
  for suffix in ["", "-wal", "-shm"] {
    #expect(FileManager.default.createFile(atPath: store + suffix, contents: Data([0])))
  }
}

private func names(_ dir: URL) throws -> Set<String> {
  Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
}

@Suite struct DeleteAccountTests {
  @Test func deletingPostsOnceAndErasesOnlyOn204() async throws {
    let server = DeleteServer([{ (204, "") }])
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .deleted)
    let sent = try #require(server.requests.first)
    #expect(server.requests.count == 1)
    #expect(sent.httpMethod == "POST")
    #expect(sent.url?.path == "/api/me/delete")
    // JSON, or the server's cross-site guard answers 403, which reads as a refused token.
    #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    // The account is named, so a token that turned out to be another account's deletes nothing.
    let body = try #require(sent.httpBody)
    #expect(try JSONSerialization.jsonObject(with: body) as? [String: String] == ["account": "ada"])

    // The erase takes this account's store, side files and memory, and nothing else.
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    try accountFiles("ada", origin, in: dir)
    try accountFiles("bob", origin, in: dir)
    try accountFiles("ada", URL(string: "https://other.example.org")!, in: dir)
    let others = try names(dir).filter { !$0.hasPrefix("belay.ada@https%3A%2F%2Fbelay.example.org.") }
    try AccountStore.markForErase(userId: "ada", origin: origin, in: dir)
    AccountStore.removeMarkedForErase(in: dir)
    #expect(try names(dir) == others)
    #expect(others.count == 8)
  }

  @Test(arguments: [500, 401, 403, 404, 410])
  func aFailureErasesNothing(_ status: Int) async {
    // A 410 counts only with the deleted account's code: a proxy's 410 says nothing of the account.
    let server = DeleteServer([{ (status, "{}") }])
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .failed)
  }

  @Test func anotherAccountsAnswerErasesNothingAndIsToldApart() async {
    let server = DeleteServer([{ (409, #"{"error":"wrong_account"}"#) }])
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .wrongAccount)
  }

  @Test func a410CountsOnlyWithTheDeletedAccountsCode() async {
    for body in ["{}", "", #"{"error":"gone"}"#, "<html>Gone</html>"] {
      let server = DeleteServer([{ (410, body) }])
      #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .failed, "\(body)")
    }
  }

  @Test func anInstanceNotReachedErasesNothing() async {
    let server = DeleteServer([{ throw URLError(.notConnectedToInternet) }])
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .failed)
  }

  @Test func aRetryAfterALost204IsTakenAsDeleted() async {
    let server = DeleteServer([{ throw URLError(.networkConnectionLost) }, { (410, gone) }])
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .failed)
    #expect(await deleteAccount(userId: "ada", token: "tok", at: instance, using: server) == .deleted)
  }

  @Test func aKillAfterTheMarkIsFinishedAtLaunchAndSparesEveryOtherAccount() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    try accountFiles("ada", origin, in: dir)
    try accountFiles("bob", origin, in: dir)
    let local = LocalAccount.make(now: Date()).id
    try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.localURL(id: local, in: dir))
    let others = try names(dir).filter { !$0.hasPrefix("belay.ada@") }
    try AccountStore.markForErase(userId: "ada", origin: origin, in: dir)
    // Killed here: the ids are still kept. The next launch sweeps what was marked, only that.
    #expect(try names(dir).filter { $0.hasPrefix(AccountStore.erasingPrefix) }.count == 4)
    AccountStore.removeMarkedForErase(in: dir)
    #expect(try names(dir) == others)
  }
}

extension DeleteAccountTests {
  private func defaults() -> UserDefaults {
    let name = "delete-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test func aMarkThatFailsIsKeptAndRetriedUntilNothingOfTheAccountRemains() throws {
    let dir = folder()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    try accountFiles("ada", origin, in: dir)
    try accountFiles("bob", origin, in: dir)
    let others = try names(dir).filter { !$0.hasPrefix("belay.ada@") }
    let kept = defaults()
    DeletedAccountErase.begin(userId: "ada", origin: origin, defaults: kept)

    // A folder that refuses renames: the mark fails, and the record that the files must go stays.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    #expect(!DeletedAccountErase.finish(in: dir, defaults: kept))
    #expect(try names(dir).contains { $0.hasPrefix("belay.ada@") })

    // The next launch tries again, and then nothing of the account remains.
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    #expect(DeletedAccountErase.finish(in: dir, defaults: kept))
    #expect(try names(dir) == others)
    #expect(DeletedAccountErase.finish(in: dir, defaults: kept), "nothing is left to do")
  }
}

/// A server that holds `/api/me/delete` until the test lets the 204 through.
private final class HeldServer: HTTPClient, Sendable {
  private let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
  private let arrived = Mutex(false)

  var waiting: Bool { arrived.withLock { $0 } }

  func release() { gate.withLock { $0?.resume(); $0 = nil } }

  func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    await withCheckedContinuation { continuation in
      gate.withLock { $0 = continuation }
      arrived.withLock { $0 = true }
    }
    return (Data(), HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!)
  }
}

extension DeleteAccountTests {
  private func freshDefaults() -> UserDefaults {
    let name = "delete-held-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
  }

  @Test func theSameAccountStillInPlaceIsErasedWhole() {
    let ada = DeletedAccountErase.Holder(userId: "ada", instance: instance, token: "tok")
    #expect(DeletedAccountErase.scope(deleted: ada, current: ada) == .whole)
  }

  @Test func aSignOutOrAnotherAccountLeavesOnlyTheFilesToErase() {
    let ada = DeletedAccountErase.Holder(userId: "ada", instance: instance, token: "tok")
    let bob = DeletedAccountErase.Holder(userId: "bob", instance: instance, token: "tok")
    #expect(DeletedAccountErase.scope(deleted: ada, current: nil) == .filesOnly)
    #expect(DeletedAccountErase.scope(deleted: ada, current: bob) == .filesOnly)
  }

  @Test func theSamePersonSignedInAgainWaitsForTheNextLaunch() {
    let ada = DeletedAccountErase.Holder(userId: "ada", instance: instance, token: "tok")
    let again = DeletedAccountErase.Holder(userId: "ada", instance: instance, token: "new")
    #expect(DeletedAccountErase.scope(deleted: ada, current: again) == .later)
  }

  @Test func a204ThatComesAfterTheAccountLeftTheScreenStillErasesItsFiles() async throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    try accountFiles("ada", origin, in: dir)
    try accountFiles("bob", origin, in: dir)
    let others = try names(dir).filter { !$0.hasPrefix("belay.ada@") }
    let name = "delete-held-\(UUID().uuidString)"
    let kept = UserDefaults(suiteName: name)!
    kept.removePersistentDomain(forName: name)
    let server = HeldServer()
    let deletion = Task {
      await deleteAccount(userId: "ada", token: "tok", at: instance, using: server, recordingIn: DeletionRecord(defaults: UserDefaults(suiteName: name)!))
    }
    while !server.waiting { await Task.yield() }
    // Meanwhile the person signed out, or another account opened: nothing names ada any more.
    server.release()
    #expect(await deletion.value == .deleted)
    #expect(DeletedAccountErase.isPending(userId: "ada", origin: origin, defaults: kept), "recorded as soon as it is deleted")
    #expect(DeletedAccountErase.finish(in: dir, defaults: kept))
    #expect(try names(dir) == others)
    #expect(kept.data(forKey: DeletedAccountErase.key) == nil, "nothing is left to erase")
  }

  @Test func aSessionKeptForAnAccountStillToEraseIsNamedDead() {
    let kept = freshDefaults()
    DeletedAccountErase.begin(userId: "ada", origin: origin, defaults: kept)
    #expect(DeletedAccountErase.isPending(userId: "ada", origin: origin, defaults: kept))
    #expect(!DeletedAccountErase.isPending(userId: "bob", origin: origin, defaults: kept))
    #expect(!DeletedAccountErase.isPending(userId: "ada", origin: URL(string: "https://other.example.org")!, defaults: kept))
  }
}
