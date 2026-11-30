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
}
