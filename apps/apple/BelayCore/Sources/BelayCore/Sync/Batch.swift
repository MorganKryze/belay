import Foundation

/// The part of the queue one request carries.
enum Batch {
  /// The oldest entries whose request, written as `SyncRequest.body()` writes it, holds at most
  /// `most` changes and `Bounds.maxBodyBytes` bytes. At least one, whatever its size: `Bounds` keeps a
  /// single change far below the server's limit (a plan holds 16 KiB, a note 500 characters). One
  /// that a stricter intermediary still refuses stays queued and fails each run: nothing is lost.
  static func fit(
    _ entries: [OutboxEntry], account: String, cursor: String, most: Int = Bounds.maxChanges
  ) -> [OutboxEntry] {
    let empty = SyncRequest(account: account, cursor: cursor, changes: [])
    var size = (try? empty.body().count) ?? 0
    var out: [OutboxEntry] = []
    for entry in entries {
      if out.count == most { break }
      let next = size + entry.bytes.count + (out.isEmpty ? 0 : 1)
      if !out.isEmpty, next > Bounds.maxBodyBytes { break }
      size = next
      out.append(entry)
    }
    return out
  }
}
