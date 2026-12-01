import Foundation
import Testing

@testable import BelayCore

// The exported file holds health data: it stays on the phone only while the share sheet is up.
@Suite struct ExportFolderTests {
  static func folder() -> ExportFolder {
    ExportFolder(root: FileManager.default.temporaryDirectory.appending(path: "export-test-\(UUID().uuidString)"))
  }

  static let built = BuiltExport(name: "Belay — tes données — 20 nov. 2026.json", data: Data("{}".utf8), behind: false, lastSync: nil)

  struct Failed: Error {}

  @Test(arguments: [(true, false), (false, false), (false, true)])
  func theFileIsGoneOnceTheShareSheetIsDone(completed: Bool, failed: Bool) throws {
    let folder = Self.folder()
    let url = try folder.write(Self.built)
    #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    let outcome = folder.finish(url, completed: completed, error: failed ? Failed() : nil)
    #expect(outcome == (failed ? .failed : completed ? .done : .cancelled))
    #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
  }

  @Test func aSweepLeavesNoExportFolder() throws {
    let folder = Self.folder()
    _ = try folder.write(Self.built)
    folder.sweep()
    #expect(!FileManager.default.fileExists(atPath: folder.root.path(percentEncoded: false)))
  }

  @Test func eachAccountsFileWaitsInItsOwnFolderAndAnAccountsSweepLeavesTheOthers() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "export-test-\(UUID().uuidString)")
    let deleted = ExportFolder(holder: "user-1", root: root)
    let other = ExportFolder(holder: "local-2", root: root)
    let gone = try deleted.write(Self.built)
    let kept = try other.write(Self.built)
    #expect(gone.deletingLastPathComponent().lastPathComponent == "user-1")
    #expect(kept.deletingLastPathComponent().lastPathComponent == "local-2")
    deleted.sweep()
    #expect(!FileManager.default.fileExists(atPath: gone.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: kept.path(percentEncoded: false)))
  }

  @Test func theLaunchSweepTakesEveryAccountsFile() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "export-test-\(UUID().uuidString)")
    let one = try ExportFolder(holder: "user-1", root: root).write(Self.built)
    let two = try ExportFolder(holder: "local-2", root: root).write(Self.built)
    ExportFolder(root: root).sweep()
    #expect(!FileManager.default.fileExists(atPath: one.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: two.path(percentEncoded: false)))
  }
}
