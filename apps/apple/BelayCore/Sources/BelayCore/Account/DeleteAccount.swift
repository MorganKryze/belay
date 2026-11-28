public import Foundation

/// How « Supprimer mon compte » ended on the instance.
public enum AccountDeletion: Sendable, Equatable {
  /// The account is gone from the instance: the phone erases its copy.
  case deleted
  /// Not reached, or not taken: nothing was deleted, so nothing is erased.
  case failed
  /// The instance answered for another account than the one named: nothing was deleted.
  case wrongAccount
}

/// Deletes `userId`'s account, the one behind `token`, on `instance`: the account is named, so a
/// token that turned out to be another account's deletes nothing. A 204 says it is done; so does a 410 with the
/// deleted account's code, the answer a retry meets once a first 204 was lost on the way back.
/// Any other answer, or none, deletes nothing. A deletion is recorded in `defaults` as soon as it
/// is known, before the caller acts on it, so whatever the screen did meanwhile, the account's files
/// are erased.
public func deleteAccount(
  userId: String, token: String, at instance: Instance, using client: HTTPClient, recordingIn record: DeletionRecord? = nil
) async -> AccountDeletion {
  let answer = await postDeletion(userId: userId, token: token, at: instance, using: client)
  if answer == .deleted, let record {
    DeletedAccountErase.begin(userId: userId, origin: instance.origin, defaults: record.defaults)
  }
  return answer
}

private func postDeletion(userId: String, token: String, at instance: Instance, using client: HTTPClient) async
  -> AccountDeletion
{
  var http = request("api/me/delete", token: token, at: instance)
  http.httpMethod = "POST"
  // JSON, as the web sends it: the server's cross-site guard answers a form post 403, which would
  // read as a refused token.
  http.setValue("application/json", forHTTPHeaderField: "Content-Type")
  guard let body = try? JSONSerialization.data(withJSONObject: ["account": userId]) else { return .failed }
  http.httpBody = body
  let data: Data
  let response: HTTPURLResponse
  do {
    (data, response) = try await client.send(http)
  } catch {
    return .failed
  }
  switch response.statusCode {
  case 204: return .deleted
  case 410 where errorCode(data) == "account_deleted": return .deleted
  case 409 where errorCode(data) == "wrong_account": return .wrongAccount
  default: return .failed
  }
}

extension AccountStore {
  /// The erase's first step for `userId` on `origin`, once every reference to its store is gone:
  /// the store, its side files and the tools' memory are marked as `markLocalForErase` marks a
  /// local account's, so only `removeMarkedForErase` ever takes them.
  public static func markForErase(userId: String, origin: URL, in folder: URL) throws {
    guard isInstance(origin) else { throw OpenError.notAnInstance }
    try markForErase(
      store: fileURL(userId: userId, origin: origin, in: folder),
      tools: ToolMemoryFile.url(userId: userId, origin: origin, in: folder), in: folder)
  }
}

/// The defaults a deletion is recorded in, carried across the request's suspension.
public struct DeletionRecord: @unchecked Sendable {
  // UserDefaults is documented thread-safe.
  let defaults: UserDefaults

  public init(defaults: UserDefaults) { self.defaults = defaults }
}

/// The deleted accounts whose files this phone still has to erase, kept in the defaults until
/// their files are marked: a mark that fails, or a kill before it, is tried again at the next
/// launch, so a deleted account's copy never stays behind unswept once its ids are gone.
public enum DeletedAccountErase {
  static let key = "belay.erasing"

  private struct Pending: Codable, Equatable {
    let userId: String
    let origin: URL
  }

  private static func pending(_ defaults: UserDefaults) -> [Pending] {
    defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? []
  }

  private static func keep(_ pending: [Pending], _ defaults: UserDefaults) {
    guard !pending.isEmpty, let data = try? JSONEncoder().encode(pending) else {
      return defaults.removeObject(forKey: key)
    }
    defaults.set(data, forKey: key)
  }

  /// Whether `userId` on `origin` is a deleted account whose erase is not finished: a session kept
  /// for it is dead, and is dropped rather than opened.
  public static func isPending(userId: String, origin: URL, defaults: UserDefaults) -> Bool {
    pending(defaults).contains(Pending(userId: userId, origin: origin))
  }

  /// Recorded before anything of `userId` on `origin` is dropped.
  public static func begin(userId: String, origin: URL, defaults: UserDefaults) {
    let one = Pending(userId: userId, origin: origin)
    let all = pending(defaults)
    if !all.contains(one) { keep(all + [one], defaults) }
  }

  /// Marks each recorded account's files, forgets those marked, then sweeps every marked file of
  /// `folder`. Every reference to those stores must be gone. Whether nothing is left to do.
  @discardableResult
  public static func finish(in folder: URL, defaults: UserDefaults) -> Bool {
    let left = pending(defaults).filter { account in
      (try? AccountStore.markForErase(userId: account.userId, origin: account.origin, in: folder)) == nil
    }
    keep(left, defaults)
    AccountStore.removeMarkedForErase(in: folder)
    return left.isEmpty
  }
}
