import Foundation

/// Who a session belongs to, as the instance names them.
public struct Me: Sendable, Equatable, Decodable {
  public let id: String
  public let displayName: String
  /// Whether the instance serves exercise loops; an instance that does not say serves none.
  public let media: Bool
  /// The consent the instance holds for this person, nil before they gave one.
  public let consent: Consent?
  /// The version of the notice the instance asks consent to now; nil from an instance without one.
  public let consentVersion: Int?

  /// A consent as the instance recorded it: the notice's version and when.
  public struct Consent: Sendable, Equatable, Decodable {
    public let version: Int
    public let at: String
  }

  public init(
    id: String, displayName: String, media: Bool = false, consent: Consent? = nil, consentVersion: Int? = nil
  ) {
    self.id = id
    self.displayName = displayName
    self.media = media
    self.consent = consent
    self.consentVersion = consentVersion
  }

  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    displayName = try c.decode(String.self, forKey: .displayName)
    media = try c.decodeIfPresent(Bool.self, forKey: .media) ?? false
    consent = try? c.decodeIfPresent(Consent.self, forKey: .consent)
    consentVersion = try? c.decodeIfPresent(Int.self, forKey: .consentVersion)
  }

  private enum CodingKeys: String, CodingKey { case id, displayName, media, consent, consentVersion }
}

/// A server call made with the session: the token as a bearer, no cookie.
func request(_ path: String, token: String, at instance: Instance) -> URLRequest {
  var request = URLRequest(url: instance.url(path))
  request.timeoutInterval = 20
  request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
  return request
}

/// The person `token` signs in, read from the instance. Only a 401 or a 403 says the token is
/// refused (`failed`), and a 410 that its account was deleted; a missing consent is never a 403
/// here, so it never drops the token. Any other answer, a server error or a captive portal's page, says the
/// instance was not reached (`unavailable`), so the token is kept for the next try.
public func me(token: String, at instance: Instance, using client: HTTPClient) async -> Result<Me, SignInFailure> {
  let data: Data
  let response: HTTPURLResponse
  do {
    (data, response) = try await client.send(request("api/me", token: token, at: instance))
  } catch {
    return .failure(.unavailable)
  }
  if response.statusCode == 401 || response.statusCode == 403 { return .failure(.failed) }
  if response.statusCode == 410, errorCode(data) == "account_deleted" { return .failure(.accountDeleted) }
  guard response.statusCode == 200, let me = try? JSONDecoder().decode(Me.self, from: data) else {
    return .failure(.unavailable)
  }
  return .success(me)
}

/// Ends the session on the instance. The phone drops its token whatever the answer, so a failure
/// leaves nothing to do: the server's row lapses with the session lifetime.
public func logout(token: String, at instance: Instance, using client: HTTPClient) async {
  var request = request("auth/logout", token: token, at: instance)
  request.httpMethod = "POST"
  request.timeoutInterval = 10
  // JSON, as the web app sends it: the server's cross-site guard refuses form posts from elsewhere.
  request.setValue("application/json", forHTTPHeaderField: "Content-Type")
  request.httpBody = Data("{}".utf8)
  _ = try? await client.send(request)
}
