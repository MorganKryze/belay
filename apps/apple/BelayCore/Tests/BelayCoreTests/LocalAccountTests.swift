import Foundation
import Testing

@testable import BelayCore

// A local account: a store named for a local id on no instance, written through the same path
// as a signed-in one, removed with every file SQLite made beside it, and nothing for the watch.

/// A fresh folder per test, removed after it.
private func folder() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(
    "LocalAccountTests.\(UUID().uuidString)", isDirectory: true)
}

@Suite struct LocalAccountTests {
  @Test func theLocalFileNameNoInstanceCanTake() {
    let dir = folder()
    let id = LocalAccount.make(now: Fixture.t0).id
    let local = AccountStore.localFileURL(id: id, in: dir)
    #expect(local.lastPathComponent == "belay.\(id)@local.sqlite")
    let instance = AccountStore.fileURL(userId: id, origin: URL(string: "https://local")!, in: dir)
    #expect(instance != local)
    #expect(local.deletingLastPathComponent() == dir)
  }

  @Test(arguments: ["local", "file:///local", "local:8080"])
  func anOriginWithoutAWebSchemeOpensNoStore(_ origin: String) {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(throws: AccountStore.OpenError.notAnInstance) {
      try AccountStore.open(userId: "u1", origin: URL(string: origin)!, in: dir)
    }
    #expect(!FileManager.default.fileExists(atPath: dir.path))
  }

  @Test func aFileNameForAnOriginWithoutAWebSchemeIsRefused() async {
    await #expect(processExitsWith: .failure) {
      _ = AccountStore.fileURL(
        userId: "u1", origin: URL(string: "local")!, in: URL(fileURLWithPath: "/tmp"))
    }
  }

  @Test func aWebOriginIsAnInstance() {
    #expect(AccountStore.isInstance(URL(string: "https://belay.example.org")!))
    #expect(AccountStore.isInstance(URL(string: "http://localhost:3000")!))
    #expect(!AccountStore.isInstance(URL(string: "local")!))
  }

  @Test func theLocalIdIsAUUIDv7() throws {
    let id = LocalAccount.make(now: Fixture.t0).id
    #expect(UUID(uuidString: id) != nil)
    #expect(id == id.lowercased())
    let hex = id.replacingOccurrences(of: "-", with: "")
    #expect(Array(hex)[12] == "7")
    let millis = try #require(UInt64(hex.prefix(12), radix: 16))
    #expect(millis == UInt64(Fixture.t0.timeIntervalSince1970 * 1000))
    #expect(id != LocalAccount.make(now: Fixture.t0).id)
  }

  @Test func aLocalWriteKeepsItsFieldTimes() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = LocalAccount.make(now: Fixture.t0).id
    let w = Fixture.id()
    do {
      let store = try AccountStore.openLocal(id: id, in: dir)
      _ = try store.startWorkout(Fixture.start(w), now: Fixture.t0)
      _ = try store.recordSet(
        Fixture.set(w, at: 2), at: Fixture.time(2), active: Fixture.active(w))
    }
    // Read back from the file, as after a relaunch.
    let sets = try AccountStore.openLocal(id: id, in: dir).history().sets
    #expect(sets.count == 1)
    #expect(sets.first?.fieldsAt == Fixture.time(2))
  }

  @Test func removingTheLocalStoreLeavesNoFile() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = LocalAccount.make(now: Fixture.t0).id
    let path = AccountStore.localFileURL(id: id, in: dir).path
    do {
      let store = try AccountStore.openLocal(id: id, in: dir)
      let w = Fixture.id()
      _ = try store.startWorkout(Fixture.start(w), now: Fixture.t0)
      #expect(FileManager.default.fileExists(atPath: path + "-wal"))
    }
    // SQLite removes its side files on a clean close; a crash or a kill leaves them behind.
    for suffix in ["-wal", "-shm"] {
      #expect(FileManager.default.createFile(atPath: path + suffix, contents: Data([0])))
    }
    let other = try AccountStore.openLocal(id: LocalAccount.make(now: Fixture.t0).id, in: dir)
    try AccountStore.removeLocal(id: id, in: dir)
    for suffix in ["", "-wal", "-shm"] {
      #expect(!FileManager.default.fileExists(atPath: path + suffix))
    }
    // Another local store in the same folder stays.
    _ = try other.history()
    let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(!left.contains { $0.hasPrefix("belay.\(id)@") })
    #expect(left.contains { $0.hasSuffix("@local.sqlite") })
  }

  /// A local account's store with its side files and its tools' memory, written in `dir`.
  private func localFiles(_ id: String, in dir: URL) throws {
    // The memory first: its write makes the folder.
    try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.localURL(id: id, in: dir))
    let store = AccountStore.localFileURL(id: id, in: dir).path
    for suffix in ["", "-wal", "-shm"] {
      #expect(FileManager.default.createFile(atPath: store + suffix, contents: Data([0])))
    }
  }

  private func names(_ dir: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: dir.path)
  }

  @Test func withNoEraseMarkedTheSweepRemovesNothingEvenWithNoKeptId() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let one = LocalAccount.make(now: Fixture.t0).id
    let two = LocalAccount.make(now: Fixture.t0.addingTimeInterval(1)).id
    try localFiles(one, in: dir)
    try localFiles(two, in: dir)
    let before = Set(try names(dir))
    // A launch before the first unlock reads no kept id: nothing may go for that.
    AccountStore.removeMarkedForErase(in: dir)
    #expect(Set(try names(dir)) == before)
    #expect(before.count == 8)
  }

  @Test func markingForEraseThenSweepingRemovesOnlyThatAccountsFiles() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let erased = LocalAccount.make(now: Fixture.t0).id
    let other = LocalAccount.make(now: Fixture.t0.addingTimeInterval(1)).id
    try localFiles(erased, in: dir)
    try localFiles(other, in: dir)
    let instance = try #require(URL(string: "https://belay.example"))
    let instanceTools = ToolMemoryFile.url(userId: "u1", origin: instance, in: dir)
    try ToolMemoryFile.write(ToolMemory(), to: instanceTools)

    try AccountStore.markLocalForErase(id: erased, in: dir)
    let marked = try names(dir).filter { $0.hasPrefix("erasing.") }
    #expect(marked.count == 4)
    #expect(!(try names(dir)).contains { $0.hasPrefix("belay.\(erased)@") })

    AccountStore.removeMarkedForErase(in: dir)
    let left = try names(dir)
    #expect(!left.contains { $0.contains(erased) })
    #expect(left.filter { $0.contains(other) }.count == 4)
    #expect(FileManager.default.fileExists(atPath: instanceTools.path))
  }

  @Test func anEraseCutAfterTheMarkingEndsAtTheNextLaunch() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let erased = LocalAccount.make(now: Fixture.t0).id
    try localFiles(erased, in: dir)
    try AccountStore.markLocalForErase(id: erased, in: dir)
    // Killed here: the next launch's sweep ends it.
    AccountStore.removeMarkedForErase(in: dir)
    #expect(try names(dir).isEmpty)
    // Marking an account with no files left succeeds.
    try AccountStore.markLocalForErase(id: erased, in: dir)
  }

  @Test func removingAStoreNeverWrittenSucceeds() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    try AccountStore.removeLocal(id: LocalAccount.make(now: Fixture.t0).id, in: dir)
  }

  @Test func aLocalAccountHandsTheWatchNoSession() throws {
    let reply = LocalAccount.make(now: Fixture.t0).handoverReply
    #expect(reply == ["v": Handover.version, "state": "signedOut"])
    #expect(reply["token"] == nil)
    #expect(HandoverReply(reply) == .signedOut)
    let answer = Handover.answer(to: Handover.request) { reply }
    #expect(HandoverReply(answer) == .signedOut)
  }
}
