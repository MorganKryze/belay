import Foundation

/// « Signaler un problème »: a new issue on the project's repository, or a mail to whoever runs the
/// instance. Neither carries anything of the person: no account, no instance address, no record.
public enum Report {
  static let repository = "https://github.com/MorganKryze/belay"

  /// What a query value keeps as it is, as JavaScript's `encodeURIComponent`: everything else is
  /// percent-encoded, so no value can add a parameter, a recipient or a header.
  public static let unreserved = CharacterSet(
    charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

  /// The new-issue address with the app's version and the platform, under headings left empty.
  public static func issueURL(version: String) -> URL {
    let body = "## Version\n\(version)\n\n## Platform\nios\n\n## What happened\n\n\n## What you expected\n\n"
    // Every character is from `unreserved` or escaped: the address always reads.
    return URL(string: "\(repository)/issues/new?body=\(encoded(body))")!
  }

  /// Where the contacts for a mail come from: the instance's notice, or in local mode, with no
  /// instance, the support address this build carries, if any.
  public enum Source: Sendable, Equatable {
    case instance(Privacy)
    case local(built: String?)
  }

  public enum MailChoice: Sendable, Equatable {
    /// A mail to write, its subject and body filled in.
    case mail(URL)
    /// The instance's support page, opened as it is.
    case page(URL)
  }

  /// The instance's support contact, else its operator's, each read again here; in local mode the
  /// build's address. Nil when none can be written to: the choice is not offered.
  public static func mailChoice(from source: Source, subject: String, body: String) -> MailChoice? {
    let query = "?subject=\(encoded(subject))&body=\(encoded(body))"
    switch source {
    case let .instance(privacy):
      for served in [privacy.support, privacy.operator].compactMap({ $0 }) {
        let contact = Contact(served)
        if let address = contact.address { return Contact.mailto(address, query: query).map(MailChoice.mail) }
        if let page = contact.link { return .page(page) }
      }
      return nil
    case let .local(built):
      guard let built, Contact.isPlain(built) else { return nil }
      return Contact.mailto(built, query: query).map(MailChoice.mail)
    }
  }

  private static func encoded(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }
}
