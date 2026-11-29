import { IDBFactory } from "fake-indexeddb";
import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "../i18n";
import { readLastUser } from "../sync/last-user";
import { fakeApi } from "../test/fake-api";
import { renderRoute } from "../test/render-route";
import { ADA } from "../test/seed";

let instance: () => Promise<Response>;

// The fake server, plus the instance's public notice.
function serve(options: Parameters<typeof fakeApi>[0]) {
  const api = fakeApi(options);
  vi.stubGlobal(
    "fetch",
    vi.fn(async (input: RequestInfo | URL, init?: RequestInit) =>
      String(input) === "/api/instance" ? instance() : api.fetchMock(input, init),
    ),
  );
  return api;
}
const notice =
  (privacy: Record<string, unknown> = {}) =>
  async () =>
    Response.json({ consentVersion: 1, privacy });

beforeEach(() => {
  indexedDB = new IDBFactory();
  instance = notice({ backupDays: 14, support: "mailto:help@example.org" });
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const sheetFor = async (row: string, title: RegExp | string) => {
  fireEvent.click(await screen.findByRole("button", { name: row }));
  return screen.findByRole("dialog", { name: title });
};

describe("Settings › Delete my account", () => {
  it("names the instance and the backups' length, and deletes nothing until confirmed", async () => {
    const api = serve({ me: ADA });
    renderRoute("/settings");
    const sheet = await sheetFor("Delete my account", /^Delete your account on /);
    await waitFor(() => expect(sheet.textContent).toContain("14"));
    expect(api.fetchMock.mock.calls.some(([u]) => u === "/api/me/delete")).toBe(false);
  });

  it("says no backups when the instance keeps none", async () => {
    instance = notice({ backupDays: 0 });
    serve({ me: ADA });
    renderRoute("/settings");
    const sheet = await sheetFor("Delete my account", /^Delete your account on /);
    await waitFor(() => expect(sheet.textContent).not.toContain("14"));
  });

  it("erases the account here once the server has, and goes to the start", async () => {
    const api = serve({ me: ADA });
    const router = renderRoute("/settings");
    const sheet = await sheetFor("Delete my account", /^Delete your account on /);
    fireEvent.click(within(sheet).getByRole("button", { name: "Delete" }));
    await waitFor(() =>
      expect(api.fetchMock.mock.calls.some(([u]) => u === "/api/me/delete")).toBe(true),
    );
    await waitFor(() => expect(router.state.location.pathname).toBe("/"));
  });

  it.each([
    ["the server fails", async () => new Response("no", { status: 502 }), /couldn.t be deleted/],
    [
      "another account holds the session",
      async () => Response.json({ error: "wrong_account" }, { status: 409 }),
      /wasn.t deleted/,
    ],
  ])("when %s, says so and keeps the account", async (_, deleteMe, message) => {
    serve({ me: ADA, deleteMe });
    renderRoute("/settings");
    const sheet = await sheetFor("Delete my account", /^Delete your account on /);
    fireEvent.click(within(sheet).getByRole("button", { name: "Delete" }));
    expect((await screen.findByText(message)).getAttribute("role")).toBe("alert");
    expect(readLastUser()?.id).toBe(ADA.id);
  });

  it("offers the export first, and says when the file cannot be made", async () => {
    serve({ me: ADA });
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: () => {
          throw new Error("no");
        },
      }),
    );
    renderRoute("/settings");
    const sheet = await sheetFor("Delete my account", /^Delete your account on /);
    fireEvent.click(within(sheet).getByRole("button", { name: "Export first" }));
    expect(await screen.findByText(/^Couldn't export/)).toBeTruthy();
  });
});

describe("Settings › Report a problem", () => {
  it("offers GitHub and the instance's mail, with the version and platform only", async () => {
    serve({ me: ADA });
    renderRoute("/settings");
    const sheet = await sheetFor("Report a problem", "Report a problem");
    const github = within(sheet).getByRole("link", { name: /On GitHub/ });
    expect(github.getAttribute("href")).toContain("github.com");
    expect(github.getAttribute("href")).not.toContain(ADA.id);
    const mail = await within(sheet).findByRole("link", { name: "By email" });
    expect(mail.getAttribute("href")).toMatch(/^mailto:help@example\.org\?subject=/);
  });

  it("says when the instance gives no address", async () => {
    instance = notice({});
    serve({ me: ADA });
    renderRoute("/settings");
    const sheet = await sheetFor("Report a problem", "Report a problem");
    expect(await within(sheet).findByText(/gives no email address/)).toBeTruthy();
    expect(within(sheet).queryByRole("link", { name: "By email" })).toBeNull();
  });

  it("says when the instance's contacts cannot be read", async () => {
    instance = async () => new Response("no", { status: 503 });
    serve({ me: ADA });
    renderRoute("/settings");
    const sheet = await sheetFor("Report a problem", "Report a problem");
    expect(await within(sheet).findByText(/Try again in a moment/)).toBeTruthy();
    expect(within(sheet).getByRole("link", { name: /On GitHub/ })).toBeTruthy();
  });
});

describe("the public pages", () => {
  it.each([
    ["/privacy", "Privacy"],
    ["/delete-account", "Delete your account"],
  ])("%s shows the instance's contacts", async (path, heading) => {
    instance = notice({
      operatorName: "Camille",
      contact: "mailto:privacy@example.org",
      backupDays: 7,
    });
    serve({ me: null });
    renderRoute(path);
    await screen.findByRole("heading", { level: 1, name: new RegExp(heading) });
    expect(await screen.findByRole("link", { name: "privacy@example.org" })).toBeTruthy();
  });

  it.each(["/privacy", "/delete-account"])(
    "%s says when the instance cannot be reached, then retries",
    async (path) => {
      instance = async () => new Response("no", { status: 503 });
      serve({ me: null });
      renderRoute(path);
      expect(await screen.findByRole("alert")).toBeTruthy();
      instance = notice({ contact: "mailto:privacy@example.org" });
      fireEvent.click(screen.getByRole("button", { name: /retry|try again/i }));
      expect(await screen.findByRole("link", { name: "privacy@example.org" })).toBeTruthy();
      expect(screen.queryByRole("alert")).toBeNull();
    },
  );
});
