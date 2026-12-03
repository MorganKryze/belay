import Foundation
import Testing

@testable import BelayCore

@Suite struct ReportTests {
  private let mail = (subject: "Problème dans Belay", body: "Belay 0.4\nios")

  private func query(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: Report.unreserved)!
  }

  @Test func theIssueAddressOpensTheBugTemplateWithTheVersionAndThePlatformOnly() {
    let body =
      "<!-- Leave your own health data, names and addresses out of screenshots and logs. -->\n\n"
      + "**What happened**\n\n\n**What you expected**\n\n\n**How to reproduce it**\n\n1.\n\n"
      + "**Where**\n\n- Belay version: 0.4 beta&x=1\n- Platform: ios\n"
    let url = Report.issueURL(version: "0.4 beta&x=1")
    #expect(
      url.absoluteString
        == "https://github.com/MorganKryze/belay/issues/new?template=bug_report.md&body=\(query(body))")
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
    #expect(items.map(\.name) == ["template", "body"])
  }

  @Test func theMailGoesToTheInstanceOrTheBuildsAddressOrIsNotOffered() {
    func choice(_ support: String?, _ op: String?) -> Report.MailChoice? {
      let privacy = Privacy(operator: op, contact: "mailto:privacy@x.org", support: support, location: nil, backupDays: nil)
      return Report.mailChoice(from: .instance(privacy), subject: mail.subject, body: mail.body)
    }
    let tail = "?subject=\(query(mail.subject))&body=\(query(mail.body))"
    #expect(choice("mailto:help@example.org", "mailto:op@example.org") == .mail(URL(string: "mailto:help@example.org\(tail)")!))
    #expect(choice(nil, "mailto:op@example.org") == .mail(URL(string: "mailto:op@example.org\(tail)")!))
    #expect(choice("https://example.org/aide", nil) == .page(URL(string: "https://example.org/aide")!))
    // An unreadable support contact falls to the operator's.
    #expect(choice("javascript:alert(1)", "op@example.org") == .mail(URL(string: "mailto:op@example.org\(tail)")!))
    // The privacy contact is not a support address, and an instance never gets the build's address.
    #expect(choice(nil, nil) == nil)
    #expect(choice("http://example.org", "tel:+331") == nil)
    // The build's address is for local mode alone.
    #expect(
      Report.mailChoice(from: .local(built: "build@example.org"), subject: mail.subject, body: mail.body)
        == .mail(URL(string: "mailto:build@example.org\(tail)")!))
    #expect(Report.mailChoice(from: .local(built: nil), subject: mail.subject, body: mail.body) == nil)
    #expect(Report.mailChoice(from: .local(built: ""), subject: mail.subject, body: mail.body) == nil)
    #expect(Report.mailChoice(from: .local(built: "a,evil@x.yz"), subject: mail.subject, body: mail.body) == nil)
  }

  @Test func theAddressIsWrittenEncodedButItsAt() {
    let tail = "?subject=s&body=b"
    #expect(
      Report.mailChoice(from: .local(built: "first.last+tag@mail.sub.example.co.uk"), subject: "s", body: "b")
        == .mail(URL(string: "mailto:first.last%2Btag@mail.sub.example.co.uk\(tail)")!))
    #expect(
      Report.mailChoice(from: .local(built: "a@café.fr"), subject: "s", body: "b")
        == .mail(URL(string: "mailto:a@caf%C3%A9.fr\(tail)")!))
  }
}

@Suite struct ContactSafetyTests {
  @Test func aMailtoWithAQueryOrAFragmentIsNoLink() {
    for served in ["mailto:a@b.co?bcc=evil@x.yz", "mailto:a@b.co?", "mailto:a@b.co#x", "mailto:a@b.co%3Fbcc=e@x.yz"] {
      #expect(Contact(served).link == nil, "\(served)")
    }
  }

  @Test func aSeparatorOnceDecodedIsNoLink() {
    for c in ["?", "&", "=", ",", ";", "%", ":", "/", "#", "<", ">", "\""] {
      #expect(Contact("a\(c)x@b.co").link == nil, "\(c)")
      let escaped = c.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
      #expect(Contact("mailto:a\(escaped)x@b.co").link == nil, "\(escaped)")
    }
    #expect(Contact("mailto:a%252Cevil@b.co").link == nil, "double encoding")
    #expect(Contact("mailto:a@b.co%252Cevil@x.yz").link == nil, "double encoding")
    #expect(Contact("mailto:a%E0@b.co").link == nil, "a malformed escape")
  }

  @Test func aControlOrFormatCharacterIsNoLink() {
    for served in ["a\u{0}@b.co", "a@b\u{202E}oc.", "mailto:a%00@b.co", "mailto:a@b.co%E2%80%AE", "a\u{200B}@b.co"] {
      #expect(Contact(served).link == nil, "\(served.unicodeScalars.map { String($0.value, radix: 16) })")
    }
  }

  @Test func aLookAlikeIsNoLink() {
    for served in ["a@b.c，evil＠x.yz", "a@b.c？bcc＝evil＠x.yz", "mailto:a@b.c，evil＠x.yz", "ａ@b.co"] {
      #expect(Contact(served).link == nil, "\(served)")
    }
  }

  @Test func anAtSignFusedWithAMarkIsNoLink() {
    for served in ["a@\u{301}evil@x.co", "mailto:a@%CC%81evil@x.co", "a@\u{FE0F}e@x.co", "a\u{D4E}@evil@x.co"] {
      #expect(Contact(served).link == nil, "\(served.unicodeScalars.map { String($0.value, radix: 16) })")
    }
  }

  @Test func aFormThatNormalisesElsewhereIsNoLink() {
    for served in ["a\u{37E}b@x.co", "\u{212A}@b.co", "a@cafe\u{301}.fr", "help@belay.org\u{37E}evil@\u{34F}x.co"] {
      #expect(Contact(served).link == nil, "\(served.unicodeScalars.map { String($0.value, radix: 16) })")
    }
  }

  @Test func aComposedOrTaggedAddressStaysALink() {
    for served in ["a@caf\u{E9}.fr", "first.last+tag@mail.sub.example.co.uk"] {
      #expect(Contact(served).link != nil, "\(served)")
    }
  }

  @Test func aPageWithAUserOrAPasswordIsNoLink() {
    for served in ["https://user@example.org/aide", "https://user:pw@example.org", "https://:pw@example.org"] {
      #expect(Contact(served).link == nil, "\(served)")
    }
    #expect(Contact("https://example.org/aide").link == URL(string: "https://example.org/aide"))
  }

  @Test func plainAddressesStillPass() {
    #expect(Contact("a@café.fr").link == URL(string: "mailto:a@caf%C3%A9.fr"))
    #expect(Contact("a@café.fr").shown == "a@café.fr")
    #expect(Contact("first.last+tag@mail.sub.example.co.uk").link == URL(string: "mailto:first.last%2Btag@mail.sub.example.co.uk"))
    #expect(Contact("mailto:first.last%2Btag@mail.sub.example.co.uk").shown == "first.last+tag@mail.sub.example.co.uk")
  }

  @Test func anAddressBreaksOnlyAfterItsSeparators() {
    let z = "\u{200B}"
    #expect(Contact("mailto:privacy@belay-club.example").wrapped == "privacy@\(z)belay-\(z)club.\(z)example")
    #expect(Contact("https://belay.example/aide").wrapped == "https:/\(z)/\(z)belay.\(z)example/\(z)aide")
    #expect(Contact.breakable("be-lay.example") == "be-\(z)lay.\(z)example")
    // Plain words are no address: they wrap as words do.
    #expect(Contact("Le club, 3 rue du Roc").wrapped == "Le club, 3 rue du Roc")
  }
}
