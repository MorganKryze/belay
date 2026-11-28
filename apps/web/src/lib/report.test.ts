import { describe, expect, it } from "vitest";
import { issueUrl, mailChoice } from "./report";

const mail = { subject: "Belay: a problem", body: "Belay 0.4\nweb" };

describe("issueUrl", () => {
  it("builds the exact issue address with version, platform and empty headings only", () => {
    expect(issueUrl("0.4", "web")).toBe(
      "https://github.com/MorganKryze/belay/issues/new?body=" +
        encodeURIComponent(
          "## Version\n0.4\n\n## Platform\nweb\n\n## What happened\n\n\n## What you expected\n\n",
        ),
    );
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
    // Another scheme is no contact: the build's address, then nothing.
    expect(m("javascript:alert(1)", null, "build@example.org")?.href).toMatch(
      /^mailto:build@example\.org\?/,
    );
    expect(m("http://example.org", null, "not an address")).toBeNull();
    expect(m(null, null, null)).toBeNull();
    expect(mailChoice(null, "build@example.org", mail)?.href).toMatch(/^mailto:build@/);
  });
});
