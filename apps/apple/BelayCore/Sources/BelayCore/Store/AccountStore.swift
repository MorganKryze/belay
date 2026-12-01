public import Foundation
public import GRDB

/// One account's records on this phone: its sessions, sets and programs, the queue of changes
/// waiting for the server, and the session open here. One SQLite file per account and instance,
/// so nothing in it is ever sent under another identity, nor to another server that kept the
/// same account ids. Closed when the last reference goes, or by `close`.
public final class AccountStore: Sendable {
  let writer: any DatabaseWriter

  private init(writer: any DatabaseWriter) throws {
    self.writer = writer
    try Schema.migrator.migrate(writer)
  }

  /// Readable once the phone was unlocked after a restart: a sync in the background, or a
  /// Live Activity's tick, may write while the phone is locked.
  static let protection = FileProtectionType.completeUntilFirstUserAuthentication

  /// The file of `userId` on `origin` inside `folder`. Both are percent-encoded, so no id or
  /// address can reach outside the folder or name another account's file.
  /// Only an http or https origin names an instance's file: a scheme-less one, such as « local »,
  /// would take a local account's name.
  static func fileURL(userId: String, origin: URL, in folder: URL) -> URL {
    precondition(isInstance(origin), "an instance's origin is http or https")
    return folder.appendingPathComponent(
      "belay.\(encode(userId))@\(encode(origin.absoluteString)).sqlite")
  }

  /// Opens, or creates, the store of `userId` on `origin` in `folder`, which must be the app's
  /// own: a shared container would let another app or extension read it.
  public static func open(userId: String, origin: URL, in folder: URL) throws -> AccountStore {
    guard isInstance(origin) else { throw OpenError.notAnInstance }
    return try open(url: fileURL(userId: userId, origin: origin, in: folder), in: folder)
  }

  private static func open(url: URL, in folder: URL) throws -> AccountStore {
    // The folder's class is the one SQLite's side files (-wal, -shm) are created with.
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: protection])
    try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: folder.path)
    let store = try AccountStore(writer: DatabasePool(path: url.path))
    try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
    return store
  }

  /// Closes every connection now, whoever still holds this store: each access after this throws
  /// SQLite's « connection is closed » error, so a write after the attach's sealed read can never
  /// land in a file about to be erased. False when SQLite kept it open (a statement unfinished).
  @discardableResult
  public func close() -> Bool {
    (try? writer.close()) != nil
  }

  /// Why `open` refused to make a store.
  public enum OpenError: Error, Equatable {
    /// The origin is not an http or https address, so it names no instance.
    case notAnInstance
  }

  /// Whether `origin` can name an instance: an http or https address.
  static func isInstance(_ origin: URL) -> Bool {
    origin.scheme == "https" || origin.scheme == "http"
  }

  /// The file of the local account `id` inside `folder`. An instance's file always names its
  /// origin percent-encoded, whose scheme's « :// » reads « %3A%2F%2F », so no instance's file is
  /// ever named « @local.sqlite ».
  static func localFileURL(id: String, in folder: URL) -> URL {
    folder.appendingPathComponent("belay.\(encode(id))@local.sqlite")
  }

  private static func encode(_ text: String) -> String {
    let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
    return text.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
  }

  /// Opens, or creates, the store of the local account `id` in `folder`, as `open` does.
  public static func openLocal(id: String, in folder: URL) throws -> AccountStore {
    try open(url: localFileURL(id: id, in: folder), in: folder)
  }

  /// Removes the local account `id`'s store from `folder` with SQLite's side files. Every
  /// reference to that store must be gone first, or an open connection writes them back.
  public static func removeLocal(id: String, in folder: URL) throws {
    let path = localFileURL(id: id, in: folder).path
    for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: path + suffix) {
      try FileManager.default.removeItem(atPath: path + suffix)
    }
  }

  /// The prefix an erase gives the files it is about to remove: only a file so named is ever
  /// swept, so a launch that cannot read the kept id never takes a store for left over.
  static let erasingPrefix = "erasing."

  /// The erase's first step, once every reference to the store is gone: each file of the local
  /// account `id` (the store, its side files, the tools' memory) is renamed `erasing.<name>` in
  /// `folder`, one atomic rename each. A file not there is skipped.
  public static func markLocalForErase(id: String, in folder: URL) throws {
    try markForErase(store: localFileURL(id: id, in: folder), tools: ToolMemoryFile.localURL(id: id, in: folder), in: folder)
  }

  /// `markLocalForErase`, where a rename failing after the store's own (the first) still counts
  /// as erased: what is left under the old names is removed, so no store opens there again.
  /// Throws only when nothing was marked, and then everything stays.
  static func markLocalErased(id: String, in folder: URL) throws {
    do {
      try markLocalForErase(id: id, in: folder)
    } catch {
      guard !FileManager.default.fileExists(atPath: localFileURL(id: id, in: folder).path) else { throw error }
      try? removeLocal(id: id, in: folder)
      try? FileManager.default.removeItem(at: ToolMemoryFile.localURL(id: id, in: folder))
    }
  }

  /// Renames `store`, its side files and `tools` to `erasing.<name>` in `folder`, as
  /// `markLocalForErase` says.
  static func markForErase(store: URL, tools: URL, in folder: URL) throws {
    let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: store.path + $0) } + [tools]
    for file in files where FileManager.default.fileExists(atPath: file.path) {
      let marked = folder.appendingPathComponent(erasingPrefix + file.lastPathComponent)
      if FileManager.default.fileExists(atPath: marked.path) { try FileManager.default.removeItem(at: marked) }
      try FileManager.default.moveItem(at: file, to: marked)
    }
  }

  /// Removes every file an erase marked in `folder`: the erase's last step, and at launch the end
  /// of one a kill or a failure cut short. A file not so marked always stays.
  public static func removeMarkedForErase(in folder: URL) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where name.hasPrefix(erasingPrefix) {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  /// What a failed `open` may write to the log: the error's domain and code. Its text can carry
  /// the store's path, and the path names the account and its instance.
  public static func logLabel(_ error: any Error) -> String {
    let error = error as NSError
    return "\(error.domain) \(error.code)"
  }

  /// A store that lives as long as the value, for tests and previews; `userId` names no file.
  public static func inMemory(userId: String) throws -> AccountStore {
    try AccountStore(writer: DatabaseQueue())
  }

  /// `fetch`'s value now, then again after each write that changed what it read.
  public func observe<T: Sendable>(_ fetch: @escaping @Sendable (Database) throws -> T)
    -> AsyncThrowingStream<T, Error>
  {
    let values = ValueObservation.tracking(fetch).values(in: writer)
    return AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await value in values { continuation.yield(value) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}
