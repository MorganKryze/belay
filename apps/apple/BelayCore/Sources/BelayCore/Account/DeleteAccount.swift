public import Foundation

/// How « Supprimer mon compte » ended on the instance.
public enum AccountDeletion: Sendable, Equatable {
  /// The account is gone from the instance: the phone erases its copy.
  case deleted
  /// Not reached, or not taken: nothing was deleted, so nothing is erased.
  case failed
}

/// Deletes the account behind `token` on `instance`. A 204 says it is done; so does a 410 with the
/// deleted account's code, the answer a retry meets once a first 204 was lost on the way back.
/// Any other answer, or none, deletes nothing.
public func deleteAccount(token: String, at instance: Instance, using client: HTTPClient) async -> AccountDeletion {
  var http = request("api/me/delete", token: token, at: instance)
  http.httpMethod = "POST"
  // JSON, as the web sends it: the server's cross-site guard answers a form post 403, which would
  // read as a refused token.
  http.setValue("application/json", forHTTPHeaderField: "Content-Type")
  http.httpBody = Data("{}".utf8)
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
