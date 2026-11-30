public import Foundation

/// What became of an export once the share sheet is done.
public enum ExportOutcome: Sendable, Equatable {
  case done, cancelled, failed
}

/// Where the export's file waits for the share sheet. It holds health data: it is removed once
/// the sheet is done, whatever came of it. Each account's file waits in its own folder, so an
/// erase sweeps that account's alone; with no holder, the folder is every account's, swept at
/// launch for a file a killed share sheet left behind.
public struct ExportFolder: Sendable {
  public let root: URL

  /// `holder`: the account's user id, or the local store's id.
  public init(
    holder: String? = nil,
    root: URL = FileManager.default.temporaryDirectory.appending(path: "export", directoryHint: .isDirectory)
  ) {
    self.root = holder.map { root.appending(path: $0, directoryHint: .isDirectory) } ?? root
  }

  /// The file under its plain name, alone in the folder.
  public func write(_ built: BuiltExport) throws -> URL {
    sweep()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let url = root.appending(path: built.name)
    #if os(iOS)
      try built.data.write(to: url, options: .completeFileProtection)
    #else
      try built.data.write(to: url)
    #endif
    return url
  }

  /// The share sheet is done: the file goes, and the outcome says whether it went somewhere.
  public func finish(_ url: URL, completed: Bool, error: (any Error)?) -> ExportOutcome {
    try? FileManager.default.removeItem(at: url)
    if error != nil { return .failed }
    return completed ? .done : .cancelled
  }

  public func sweep() {
    try? FileManager.default.removeItem(at: root)
  }
}
