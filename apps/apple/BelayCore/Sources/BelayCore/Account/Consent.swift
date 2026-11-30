import Foundation

/// What an instance says of the privacy notice it asks consent to, before any sign-in: the notice's
/// version, and who runs it and how to reach them. A setting the operator left unset reads nil.
public struct Notice: Sendable, Equatable {
  public let version: Int
  public let privacy: Privacy

  public init(version: Int, privacy: Privacy) {
    self.version = version
    self.privacy = privacy
  }
}

/// The instance's privacy settings, as `api/instance` serves them.
public struct Privacy: Sendable, Equatable, Codable {
  /// The operator's name, as `BELAY_OPERATOR_NAME` sets it: words to show, never a link.
  public let operatorName: String?
  /// How to reach the operator: an e-mail or an https page, read through `Contact`.
  public let `operator`: String?
  public let contact: String?
  public let support: String?
  public let location: String?
  public let backupDays: Int?

  public init(
    operator: String?, contact: String?, support: String?, location: String?, backupDays: Int?,
    operatorName: String? = nil
  ) {
    self.operatorName = operatorName
    self.operator = `operator`
    self.contact = contact
    self.support = support
    self.location = location
    self.backupDays = backupDays.flatMap { Self.backupRange.contains($0) ? $0 : nil }
  }

  /// Days of backups a notice may state: none below zero, and none past ten years, which no
  /// operator keeps and would only be a typo. Anything else reads as unset.
  static let backupRange = 0...3_650

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    func text(_ key: CodingKeys) -> String? {
      (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }
    self.init(
      operator: text(.operator), contact: text(.contact), support: text(.support), location: text(.location),
      backupDays: try? c.decodeIfPresent(Int.self, forKey: .backupDays), operatorName: text(.operatorName))
  }
}

/// An operator's contact as the instance serves it, an e-mail or an address, ready to show: an
/// e-mail without its `mailto:`, linked as mail; an https page linked as it is. Any other scheme,
/// or plain words, is shown as text and never opened: the instance's value is not trusted to be safe,
/// so a link never carries a recipient, a header or a look-alike the words do not show.
public struct Contact: Sendable, Equatable {
  public let shown: String
  public let link: URL?
  /// The one plain address a mail link writes to; nil for a page or plain words.
  public let address: String?

  /// `shown` with a zero-width space after each @ . / -: an address or a link wraps at those
  /// points only, never mid-word nor cut short. Plain words stay as served.
  public var wrapped: String {
    link != nil ? Self.breakable(shown) : shown
  }

  /// An address or a host with a zero-width space after each @ . / -, its only break points.
  public static func breakable(_ text: String) -> String {
    text.reduce(into: "") { out, c in
      out.append(c)
      if "@./-".contains(c) { out.append("\u{200B}") }
    }
  }

  public init(_ served: String) {
    let value = served.trimmingCharacters(in: .whitespacesAndNewlines)
    var address: String?
    var shown = value
    var link: URL?
    if value.lowercased().hasPrefix("mailto:") {
      let rest = String(value.dropFirst("mailto:".count))
      // A query or a fragment, raw or escaped, leaves a ? or a # the plain address refuses.
      let decoded = rest.removingPercentEncoding
      shown = decoded ?? rest
      if let decoded, Self.isPlain(decoded) { address = decoded }
    } else if Self.isPlain(value) {
      address = value
    } else if value.lowercased().hasPrefix("https://"), let url = URL(string: value), url.host() != nil,
      url.user() == nil, url.password() == nil
    {
      link = url
    }
    if let address { link = Self.mailto(address) }
    self.shown = shown
    self.link = link
    self.address = address
  }

  /// `address` as a mail link, every character but its one @ percent-encoded.
  static func mailto(_ address: String, query: String = "") -> URL? {
    guard let (name, domain) = atSplit(address),
      let user = name.addingPercentEncoding(withAllowedCharacters: Report.unreserved),
      let host = domain.addingPercentEncoding(withAllowedCharacters: Report.unreserved)
    else { return nil }
    return URL(string: "mailto:\(user)@\(host)\(query)")
  }

  /// The two sides of the one U+0040 in `value`, counted by code point so that an @ fused with a
  /// combining mark or a variation selector still counts; nil for any other number.
  static func atSplit(_ value: String) -> (String, String)? {
    let parts = value.unicodeScalars.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    return (String(String.UnicodeScalarView(parts[0])), String(String.UnicodeScalarView(parts[1])))
  }

  /// One plain address: one @ between a name and a dotted domain, nothing a mail link would read
  /// as a separator, no control or format character, and no look-alike that normalises to one
  /// (a full-width comma or @).
  static func isPlain(_ value: String) -> Bool {
    guard let (name, domain) = atSplit(value), !name.isEmpty, let dot = domain.lastIndex(of: "."),
      domain.startIndex < dot, domain.index(after: dot) < domain.endIndex
    else { return false }
    // Scalar by scalar: `String ==` holds a canonical equivalent (an NFD é, a Greek question mark
    // for a semicolon) equal to its normal form.
    guard value.unicodeScalars.elementsEqual(value.precomposedStringWithCompatibilityMapping.unicodeScalars)
    else { return false }
    return !value.unicodeScalars.contains {
      $0.properties.isWhitespace || "?&=,;%:/#<>\"".unicodeScalars.contains($0)
        || [.control, .format].contains($0.properties.generalCategory)
    }
  }
}

/// A consent given on this phone to one instance's notice: its version and the time of the tap. It
/// stays only until the server records it; `postedFor` names an account it was already sent for.
public struct KeptConsent: Sendable, Equatable, Codable {
  public let version: Int
  public let at: Date
  public var postedFor: String?
}

/// How sending the kept consent ended.
public enum ConsentPost: Sendable, Equatable {
  /// The server holds it for this account, now or from before.
  case recorded
  /// Nothing kept for this instance: nothing was sent.
  case nothingKept
  /// The server asks consent to another notice: the kept one is dropped, to be asked again.
  case outdated
  /// The account behind the token was deleted.
  case accountDeleted
  /// Not reached or not taken: kept, and sent again before the next sync.
  case failed
}

/// The consents given on this phone, one per instance origin, kept until the server records them.
/// One tap is one account's consent: once recorded, or once its account is gone, it is removed, so
/// another account signing in here is asked again.
/// Neither a token nor health data: the phone's settings hold them.
public struct ConsentKeeper: @unchecked Sendable {
  // UserDefaults is documented thread-safe.
  private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  private static func key(_ instance: Instance) -> String { "consent.\(instance.origin.absoluteString)" }

  public func kept(for instance: Instance) -> KeptConsent? {
    guard let data = defaults.data(forKey: Self.key(instance)) else { return nil }
    return try? JSONDecoder().decode(KeptConsent.self, from: data)
  }

  /// Whether the notice must be shown: nothing kept for this instance, or a consent to another
  /// version of its notice.
  public func asks(_ notice: Notice, at instance: Instance) -> Bool {
    kept(for: instance)?.version != notice.version
  }

  /// « J'accepte » tapped on `notice` at `date`, before sign-in.
  public func accept(_ notice: Notice, at instance: Instance, on date: Date) {
    keep(KeptConsent(version: notice.version, at: date, postedFor: nil), for: instance)
  }

  /// « Refuser » tapped: a tap kept from an earlier visit goes too, so nothing is sent for it.
  public func forget(at instance: Instance) {
    keep(nil, for: instance)
  }

  func keep(_ consent: KeptConsent?, for instance: Instance) {
    guard let consent, let data = try? JSONEncoder().encode(consent) else {
      return defaults.removeObject(forKey: Self.key(instance))
    }
    defaults.set(data, forKey: Self.key(instance))
  }

  /// Sends the kept consent for `userId`'s session, once: recorded, it leaves the phone, and the
  /// server tells it from then on. One already sent for another account is dropped unsent.
  public func post(userId: String, token: String, at instance: Instance, using client: HTTPClient) async
    -> ConsentPost
  {
    guard let consent = kept(for: instance) else { return .nothingKept }
    if consent.postedFor != nil {
      keep(nil, for: instance)
      return .nothingKept
    }
    var http = request("api/consent", token: token, at: instance)
    http.httpMethod = "POST"
    // Always JSON: the server refuses any other body, and its cross-site guard a form post.
    http.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let at = ISO8601DateFormatter().string(from: consent.at)
    guard let body = try? JSONSerialization.data(withJSONObject: [
      "version": consent.version, "at": at, "account": userId,
    ])
    else { return .failed }
    http.httpBody = body
    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await client.send(http)
    } catch {
      return .failed
    }
    switch response.statusCode {
    case 204:
      keep(nil, for: instance)
      return .recorded
    case 409 where errorCode(data) == "consent_version":
      keep(nil, for: instance)
      return .outdated
    // The session belongs to another account than the one asked for: the tap was never this
    // account's, so it goes, sent nowhere.
    case 409 where errorCode(data) == "wrong_account":
      keep(nil, for: instance)
      return .nothingKept
    case 410 where errorCode(data) == "account_deleted":
      keep(nil, for: instance)
      return .accountDeleted
    default:
      return .failed
    }
  }
}

/// Sends one account's kept consent before its sync; the engine asks it at every run, and it sends
/// only while the server does not hold the consent yet.
public protocol ConsentPoster: Sendable {
  func post() async -> ConsentPost
}

public struct ConsentSender: ConsentPoster {
  private let keeper: ConsentKeeper
  private let userId: String
  private let token: String
  private let instance: Instance
  private let client: HTTPClient

  public init(keeper: ConsentKeeper, userId: String, token: String, instance: Instance, client: HTTPClient) {
    self.keeper = keeper
    self.userId = userId
    self.token = token
    self.instance = instance
    self.client = client
  }

  public func post() async -> ConsentPost {
    await keeper.post(userId: userId, token: token, at: instance, using: client)
  }
}

/// The `error` code of a JSON answer, nil for any other body.
func errorCode(_ data: Data) -> String? {
  struct Answer: Decodable { let error: String }
  return (try? JSONDecoder().decode(Answer.self, from: data))?.error
}
