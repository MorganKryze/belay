import { parseContact, plainAddress } from "@/components/consent";

const REPOSITORY = "https://github.com/MorganKryze/belay";

// The new-issue address on the repository's bug report template, its headings left empty and the
// app's version and platform filled in. No account, instance address or data goes in it. The
// iPhone writes the same body (Report.swift).
export function issueUrl(version: string, platform: string): string {
  const body =
    "<!-- Leave your own health data, names and addresses out of screenshots and logs. -->\n\n" +
    "**What happened**\n\n\n**What you expected**\n\n\n**How to reproduce it**\n\n1.\n\n" +
    `**Where**\n\n- Belay version: ${version}\n- Platform: ${platform}\n`;
  return `${REPOSITORY}/issues/new?template=bug_report.md&body=${encodeURIComponent(body)}`;
}

// Every character but the one @ is encoded, so nothing written here can add a recipient.
const encodeAddress = (address: string): string => {
  const at = address.lastIndexOf("@");
  return `${encodeURIComponent(address.slice(0, at))}@${encodeURIComponent(address.slice(at + 1))}`;
};

export type MailChoice = { href: string; web: boolean };

// Where a report by mail goes: the instance's support contact, else its operator's, else the
// address this build carries, else nowhere. A mailto: contact gets the subject and the body; an
// https one opens as it is. Both are read again here, whatever the instance said.
export function mailChoice(
  notice: { support: string | null; operator: string | null } | null,
  built: string | null,
  mail: { subject: string; body: string },
): MailChoice | null {
  const write = (address: string): MailChoice => ({
    href: `mailto:${encodeAddress(address)}?subject=${encodeURIComponent(mail.subject)}&body=${encodeURIComponent(mail.body)}`,
    web: false,
  });
  for (const value of [notice?.support, notice?.operator]) {
    const link = value ? parseContact(value) : null;
    if (link === null) continue;
    if (link.web) return { href: link.href, web: true };
    if (plainAddress(link.label)) return write(link.label);
  }
  return built !== null && plainAddress(built) ? write(built) : null;
}
