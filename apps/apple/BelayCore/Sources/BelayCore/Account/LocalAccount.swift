public import Foundation

/// An account kept on this phone alone: its records live in a store named for a local id and for
/// no instance, written through the same path as a signed-in account's, and nothing syncs them.
/// It holds no token, so the watch is told the phone is signed out.
public struct LocalAccount: Sendable, Equatable, Codable {
  /// A UUID v7 made on this phone; it names the store and nothing else.
  public let id: String

  public init(id: String) {
    self.id = id
  }

  /// A new local account, its id made at `now`.
  public static func make(now: Date) -> LocalAccount {
    LocalAccount(id: UUIDv7.make(at: now))
  }

  /// What the iPhone answers the watch's request with: signed out, with no token, until the watch
  /// can keep a local account of its own.
  public var handoverReply: [String: String] {
    ["v": Handover.version, "state": "signedOut"]
  }
}
