import { describe, expect, it } from "vitest";
import { issueUrl, mailChoice } from "./report";

const mail = { subject: "Belay: a problem", body: "Belay 0.4\nweb" };

describe("issueUrl", () => {
  it("opens the bug report template with its headings empty, the version and platform filled in", () => {
    expect(issueUrl("0.4 beta&x=1", "web")).toBe(
      "https://github.com/MorganKryze/belay/issues/new?template=bug_report.md&body=" +
        encodeURIComponent(
          "<!-- Leave your own health data, names and addresses out of screenshots and logs. -->\n\n" +
            "**What happened**\n\n\n**What you expected**\n\n\n**How to reproduce it**\n\n1.\n\n" +
            "**Where**\n\n- Belay version: 0.4 beta&x=1\n- Platform: web\n",
        ),
    );
    const url = new URL(issueUrl("0.4 beta&x=1", "web"));
    expect([...url.searchParams.keys()]).toEqual(["template", "body"]);
  });
});

describe("mailChoice", () => {
  it("writes to the instance's support contact, opens it when it is a URL, else the build's address, else nothing", () => {
    const m = (support: string | null, operator: string | null, build: string | null) =>
      mailChoice({ support, operator }, build, mail);
    const written = m("mailto:help@example.org", null, "build@example.org");
    expect(written).toEqual({
      href: `mailto:help@example.org?subject=${encodeURIComponent(mail.subject)}&body=${encodeURIComponent(mail.body)}`,
      web: false,
    });
    // The operator's contact stands in for a missing support contact.
    expect(m(null, "mailto:op@example.org", null)?.href).toMatch(/^mailto:op@example\.org\?/);
    // A URL opens as it is, with nothing added.
    expect(m("https://example.org/help", null, null)).toEqual({
      href: "https://example.org/help",
      web: true,
    });
    // Another scheme is no contact: nothing, as the web passes no built address.
    expect(m("javascript:alert(1)", null, null)).toBeNull();
    expect(m("http://example.org", null, null)).toBeNull();
    // The build's address is for local mode alone, where there is no notice.
    expect(m(null, null, null)).toBeNull();
    expect(mailChoice(null, "build@example.org", mail)?.href).toMatch(/^mailto:build@/);
    expect(mailChoice(null, "not an address", mail)).toBeNull();
  });

  it("adds no recipient, header or field whatever the contact says", () => {
    const m = (support: string) => mailChoice({ support, operator: null }, null, mail);
    expect(m("mailto:help@example.org%3Fbcc%3Devil%2540x.example%26x%3D")).toBeNull();
    expect(m("mailto:help@example.org,evil%2540x.example")).toBeNull();
    expect(m("mailto:help@example.org?bcc=evil@x.example")).toBeNull();
    expect(m("mailto:a@b.co%EF%BC%8Cevil%EF%BC%A0x.yz")).toBeNull();
    expect(m("mailto:a@b.co%EF%BC%9Fbcc%EF%BC%9Devil%EF%BC%A0x.yz")).toBeNull();
    expect(m("mailto:a@b.co%00")).toBeNull();
    expect(m("mailto:a@b.co%E2%80%AE")).toBeNull();
    expect(m("mailto:a@b.co#bcc=evil")).toBeNull();
    expect(m("https://user:pw@example.org/")).toBeNull();
    expect(m("https://user@example.org/")).toBeNull();
    expect(m("mailto:a@caf%C3%A9.fr")).not.toBeNull();
    expect(m("mailto:first.last+tag@mail.sub.example.co.uk")).not.toBeNull();
    // What is written is encoded except its one @.
    expect(m("mailto:a+b@example.org")?.href).toMatch(/^mailto:a%2Bb@example\.org\?subject=/);
  });
});
