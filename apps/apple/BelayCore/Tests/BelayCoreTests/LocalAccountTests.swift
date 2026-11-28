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

  @Test func aSweepRemovesEveryOtherLocalAccountsFilesAndKeepsTheRest() throws {
    let dir = folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let current = LocalAccount.make(now: Fixture.t0).id
    let orphan = LocalAccount.make(now: Fixture.t0.addingTimeInterval(1)).id
    _ = try AccountStore.openLocal(id: current, in: dir)
    try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.localURL(id: current, in: dir))
    try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.localURL(id: orphan, in: dir))
    let orphanStore = AccountStore.localFileURL(id: orphan, in: dir).path
    for suffix in ["", "-wal", "-shm"] {
      #expect(FileManager.default.createFile(atPath: orphanStore + suffix, contents: Data([0])))
    }
    let instance = try #require(URL(string: "https://belay.example"))
    _ = try AccountStore.open(userId: "u1", origin: instance, in: dir)
    try ToolMemoryFile.write(ToolMemory(), to: ToolMemoryFile.url(userId: "u1", origin: instance, in: dir))

    AccountStore.removeLocalOrphans(keeping: current, in: dir)
    let left = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(!left.contains { $0.contains(orphan) })
    #expect(left.contains("belay.\(current)@local.sqlite"))
    #expect(left.contains("belay.\(current)@local.tools.json"))
    #expect(FileManager.default.fileExists(atPath: ToolMemoryFile.url(userId: "u1", origin: instance, in: dir).path))
    #expect(left.contains { $0.hasSuffix(".sqlite") && !$0.contains("@local") })

    // With no local account, every local file goes and the instance's stay.
    AccountStore.removeLocalOrphans(keeping: nil, in: dir)
    let after = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    #expect(!after.contains { $0.contains("@local.") })
    #expect(FileManager.default.fileExists(atPath: ToolMemoryFile.url(userId: "u1", origin: instance, in: dir).path))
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
