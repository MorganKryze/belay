import { IDBFactory } from "fake-indexeddb";
import { cleanup, fireEvent, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "../i18n";
import { buildExport } from "../lib/export-file";
import { openAccountDb, recordChanges } from "../sync/db";
import { fakeApi } from "../test/fake-api";
import { renderRoute } from "../test/render-route";
import { ADA, seed, weight } from "../test/seed";

// Recent days, whatever today is: a file may not hold a day that has not come.
const day = (back: number) => new Date(Date.now() - back * 864e5).toISOString().slice(0, 10);

const ORIGIN = window.location.origin;
const app = { platform: "web", version: "1.0.0" } as const;

// A file another device wrote: `weights` weigh-ins, from an instance account or local mode.
async function fileOf(days: string[], source: "mine" | "other" | "local" = "other") {
  const store = await openAccountDb("writer");
  await recordChanges(
    store,
    days.map((d) => weight(d, 80)),
  );
  const built = await buildExport(store, {
    source:
      source === "local"
        ? { kind: "local", id: "0199c3a2-0000-7000-8000-0000000000bb" }
        : {
            kind: "instance",
            origin: ORIGIN,
            account: source === "mine" ? ADA.id : "0199c3a2-0000-7000-8000-0000000000aa",
          },
    app,
    lang: "en",
  });
  store.close();
  return built.text;
}

const upload = async (text: string) => {
  await screen.findByRole("button", { name: /^Import your data/ });
  const input = document.querySelector<HTMLInputElement>('input[type="file"]')!;
  const file = new File([text], "in.json", { type: "application/json" });
  file.text = async () => text;
  fireEvent.change(input, { target: { files: [file] } });
};

beforeEach(() => {
  indexedDB = new IDBFactory();
});
afterEach(async () => {
  cleanup();
  localStorage.clear();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
  await i18n.changeLanguage("en");
});

describe("Settings data export", () => {
  it("downloads one file and says its name", async () => {
    fakeApi({ me: ADA });
    const create = vi.fn(() => "blob:x");
    vi.stubGlobal("URL", Object.assign(URL, { createObjectURL: create, revokeObjectURL: vi.fn() }));
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {});
    renderRoute("/settings");
    fireEvent.click(await screen.findByRole("button", { name: /^Export my data/ }));
    expect(await screen.findByText(/^File downloaded/)).toBeTruthy();
    expect(create).toHaveBeenCalledTimes(1);
    expect(click).toHaveBeenCalledTimes(1);
  });

  it("says so when the file cannot be made, and offers the export again", async () => {
    fakeApi({ me: ADA });
    vi.stubGlobal(
      "URL",
      Object.assign(URL, {
        createObjectURL: () => {
          throw new Error("no");
        },
      }),
    );
    renderRoute("/settings");
    const row = await screen.findByRole("button", { name: /^Export my data/ });
    fireEvent.click(row);
    const alert = await screen.findByText(/^Couldn't export/);
    expect(alert.getAttribute("role")).toBe("alert");
    await waitFor(() => expect((row as HTMLButtonElement).disabled).toBe(false));
  });

  it("offers to sync first when changes wait, and says when the sync fails", async () => {
    await seed(ADA.id, [weight("2026-11-20", 80)]);
    fakeApi({ me: ADA, sync: async () => new Response("no", { status: 500 }) });
    renderRoute("/settings");
    const row = await screen.findByRole("button", { name: /^Sync first/ });
    expect(row.textContent).toMatch(/waiting to be sent|Nothing synced/);
    fireEvent.click(row);
    expect(await screen.findByText(/^Couldn't sync right now/)).toBeTruthy();
    await waitFor(() =>
      expect(document.activeElement).toBe(screen.getByRole("button", { name: /^Export my data/ })),
    );
  });

  it("says when the file holds what the device knew at a past sync", async () => {
    fakeApi({ me: ADA });
    renderRoute("/settings");
    expect(await screen.findByText(/^Up to date: synced at/)).toBeTruthy();
  });
});

describe("Settings data import", () => {
  const open = async () => {
    fakeApi({ me: ADA });
    renderRoute("/settings");
  };

  it("previews a file from another instance account, then writes it once", async () => {
    const text = await fileOf([day(1), day(2)]);
    await open();
    await upload(text);
    const sheet = await screen.findByRole("dialog", { name: "Import this data?" });
    expect(sheet.textContent).toContain(new URL(ORIGIN).host);
    expect(sheet.textContent).toContain("another account on this instance");
    expect(within(sheet).getByText("Weigh-ins")).toBeTruthy();
    fireEvent.click(within(sheet).getByRole("button", { name: "Import" }));
    expect(await screen.findByText("2 entries imported.")).toBeTruthy();
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });

  it("says it is from a device in local mode, and what already sits here", async () => {
    await seed(ADA.id, [weight(day(1), 79)]);
    const text = await fileOf([day(1), day(3)], "local");
    await open();
    await upload(text);
    const sheet = await screen.findByRole("dialog", { name: "Import this data?" });
    expect(sheet.textContent).toContain("local mode");
    expect(sheet.textContent).toMatch(/exist on both sides|exists on both sides/);
    fireEvent.click(sheet.querySelector("summary")!);
    expect(sheet.querySelector("details li")?.textContent).toMatch(/weigh/i);
  });

  it("says nothing is new when this device has the whole file", async () => {
    const text = await fileOf([day(1)], "mine");
    await open();
    await upload(text);
    const first = await screen.findByRole("dialog", { name: "Import this data?" });
    fireEvent.click(within(first).getByRole("button", { name: "Import" }));
    await screen.findByText("1 entry imported.");
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    await upload(text);
    const again = await screen.findByRole("dialog", { name: "Import this data?" });
    expect(again.textContent).toContain("Nothing new");
    expect(within(again).queryByRole("button", { name: "Import" })).toBeNull();
  });

  it.each([
    ["not a Belay file", async () => "hello", "This file holds no Belay data."],
    ["a damaged file", async () => '{"format":"belay-export", "v', "This file is damaged"],
    [
      "a newer version",
      async () => JSON.stringify({ ...JSON.parse(await fileOf([day(1)])), version: 99 }),
      "newer version of Belay",
    ],
  ])("refuses %s and offers another file", async (_, make, message) => {
    const text = await make();
    await open();
    await upload(text);
    const sheet = await screen.findByRole("dialog", { name: "Import this data?" });
    expect(within(sheet).getByRole("alert").textContent).toContain(message);
    expect(within(sheet).getByRole("button", { name: "Choose another file" })).toBeTruthy();
  });

  it("says when the file cannot be read at all", async () => {
    await open();
    await screen.findByRole("button", { name: /^Import your data/ });
    const input = document.querySelector<HTMLInputElement>('input[type="file"]')!;
    const file = new File(["x"], "in.json");
    file.text = async () => {
      throw new Error("io");
    };
    fireEvent.change(input, { target: { files: [file] } });
    const sheet = await screen.findByRole("dialog", { name: "Import this data?" });
    expect(sheet.textContent).toMatch(/read|Couldn't/);
  });
});
