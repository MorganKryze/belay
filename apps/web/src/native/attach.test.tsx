import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { attachSignedIn, markAttachSignIn, tokenForgetPending } from "@/lib/local-mode";
import { setNativeSession } from "@/lib/platform";
import type { Label } from "@/sync/attach";

const attach = vi.hoisted(() => ({
  attachIdentity: vi.fn(),
  recordAttachConsent: vi.fn(),
  openPreview: vi.fn(),
  pullAccount: vi.fn(),
  planAttach: vi.fn(),
  runAttach: vi.fn(),
  abandonRefused: vi.fn(),
  cancelAttach: vi.fn(),
  logoutAttach: vi.fn(async () => {}),
  labelsOf: vi.fn(async (_db: unknown, refused: { kind: string }[]): Promise<Label[]> =>
    refused.map((r) =>
      r.kind === "set"
        ? { kind: "sets", exerciseId: "nope", n: 2, date: "2026-11-18" }
        : r.kind === "weight"
          ? { kind: "weights", date: "2026-11-29" }
          : { kind: "other" },
    ),
  ),
}));
const local = vi.hoisted(() => ({ get: vi.fn(), close: vi.fn() }));
const control = vi.hoisted(() => ({ begin: vi.fn(), seal: vi.fn() }));
vi.mock("@/sync/attach", () => attach);
vi.mock("@/sync/db", () => ({ openAccountDb: vi.fn(async () => local) }));
const accounts = vi.hoisted(() => ({ next: [] as unknown[] }));
vi.mock("@/sync/account", () => ({
  useAccount: () => accounts.next.shift() ?? { kind: "open", local: true, attach: control },
}));

const ORIGIN = "https://belay.test";
const remote = { close: vi.fn() };
const forget = vi.fn(async () => {});
const end = vi.fn();
const replace = vi.fn();
const COUNTS = {
  sessions: 2,
  sets: 1,
  activities: 0,
  weighIns: 1,
  measures: 0,
  intake: 0,
  steps: 0,
  supplements: 0,
  programs: 0,
};
const plan = (counts = COUNTS) => ({
  counts,
  accountCounts: { ...COUNTS, sessions: 18, sets: 240, weighIns: 22 },
  changes: 3,
  overlaps: [
    {
      kind: "weights",
      key: "2026-11-18",
      field: "weightKg",
      kept: "local",
      local: 80.6,
      account: 80.4,
      label: { kind: "weights", date: "2026-11-18" },
      localAt: "2026-11-19T08:00:00.000Z",
      accountAt: "2026-11-18T08:00:00.000Z",
    },
    {
      kind: "profile",
      key: "profile",
      field: "heightCm",
      kept: "account",
      local: 180,
      account: 181,
      label: { kind: "profile" },
    },
  ],
});

let AttachFlow: typeof import("./attach").AttachFlow;
beforeAll(async () => {
  ({ AttachFlow } = await import("./attach"));
}, 30_000);

beforeEach(async () => {
  await i18n.changeLanguage("fr");
  vi.stubGlobal("location", { ...window.location, replace });
  localStorage.setItem("belay.instance", ORIGIN);
  localStorage.setItem("belay.localId", "local-1");
  setNativeSession({ token: () => "tok", forget });
  attach.attachIdentity.mockResolvedValue({ id: "ada", displayName: "Ada" });
  attach.recordAttachConsent.mockResolvedValue({ version: 1, at: "2026-11-29T08:00:00.000Z" });
  attach.openPreview.mockResolvedValue(remote);
  attach.pullAccount.mockResolvedValue(null);
  attach.planAttach.mockResolvedValue(plan());
  attach.cancelAttach.mockResolvedValue(undefined);
  local.get.mockResolvedValue(undefined);
  control.begin.mockReturnValue(end);
});
afterEach(async () => {
  cleanup();
  // A window left while it read or showed the preview ends its session after the unmount.
  await new Promise((r) => setTimeout(r, 0));
  localStorage.clear();
  sessionStorage.clear();
  vi.clearAllMocks();
  vi.unstubAllGlobals();
  await i18n.changeLanguage("en");
});

const show = () => {
  const onClose = vi.fn();
  render(<AttachFlow onClose={onClose} />);
  return onClose;
};
const previewed = () =>
  screen.findByRole("heading", { name: /^Envoyer tes données vers belay\.test.\?$/ });
const sendButton = () => screen.getByRole("button", { name: "Envoyer" });

describe("the attach's preview", () => {
  it("counts what goes, lists the values on both sides on demand, and sends nothing yet", async () => {
    markAttachSignIn(ORIGIN);
    show();
    await previewed();
    expect(attachSignedIn(ORIGIN)).toBe(false);
    const row = (list: string, name: string) =>
      Array.from(screen.getByRole("list", { name: list }).querySelectorAll("li")).find((li) =>
        li.textContent?.startsWith(name),
      )?.textContent;
    expect(row("Part de ce téléphone", "Séances")).toBe("Séances2");
    // A kind's icon on each count row, and ⇄ with a chevron on the overlap card.
    for (const li of screen
      .getByRole("list", { name: "Part de ce téléphone" })
      .querySelectorAll("li"))
      expect(li.querySelector("svg")).not.toBeNull();
    expect(
      screen.getByRole("button", { name: /^2 valeurs existent/ }).querySelectorAll("svg"),
    ).toHaveLength(2);
    expect(row("Part de ce téléphone", "Activités")).toBe("Activités0");
    expect(row("Déjà sur ton compte", "Séries")).toBe("Séries240");
    expect(screen.getByText("Rien ne sera en double.")).toBeTruthy();
    expect(screen.getByText(/^2 valeurs existent des deux côtés/)).toBeTruthy();
    const toggle = screen.getByRole("button", { name: /^2 valeurs existent/ });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(toggle);
    const nbsp = (v: string) => v.replace(/[\u202f\u00a0]/g, " ");
    const list = nbsp(screen.getByRole("list", { name: "Des deux côtés" }).textContent ?? "");
    expect(list).toMatch(/Pesée du mercredi 18 novembre/);
    expect(list).toMatch(/Gardé : 80,6 kg, de ce téléphone, saisi le 19 novembre/);
    expect(list).toMatch(/Remplacé : 80,4 kg, de ton compte, saisi le 18 novembre/);
    // Each row as the board draws it: ✓ for the kept value, ↺ for the replaced one.
    const first = screen.getByRole("list", { name: "Des deux côtés" }).querySelector("li")!;
    expect(first.querySelectorAll("svg")).toHaveLength(2);
    expect(
      screen.getByText("La saisie la plus récente gagne, comme entre tes appareils aujourd’hui."),
    ).toBeTruthy();
    expect(list).not.toMatch(/2026-11-18|weightKg/);
    fireEvent.click(toggle);
    expect(screen.queryByRole("list", { name: "Des deux côtés" })).toBeNull();
    expect(attach.runAttach).not.toHaveBeenCalled();
    expect(attach.recordAttachConsent).toHaveBeenCalledWith("ada");
    expect(attach.pullAccount).toHaveBeenCalledWith(remote, "ada");
  });

  it("sends on Envoyer with the recorded consent and the seal, then says where the data is", async () => {
    let finish!: (r: unknown) => void;
    attach.runAttach.mockReturnValue(new Promise((r) => (finish = r)));
    show();
    await previewed();
    fireEvent.click(sendButton());
    expect((await screen.findByRole("status")).textContent).toBe("0 sur 3changements envoyés");
    const progress = attach.runAttach.mock.calls[0]![0].progress as (n: number, t: number) => void;
    act(() => progress(2, 5));
    expect(screen.getByRole("status").textContent).toBe("2 sur 5changements envoyés");
    expect(control.begin).toHaveBeenCalledOnce();
    expect(attach.runAttach).toHaveBeenCalledWith(
      expect.objectContaining({
        local,
        account: remote,
        localId: "local-1",
        userId: "ada",
        displayName: "Ada",
        consent: { version: 1, at: "2026-11-29T08:00:00.000Z" },
      }),
    );
    void attach.runAttach.mock.calls[0]![0].seal();
    expect(control.seal).toHaveBeenCalledOnce();
    finish({ kind: "done" });
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(end).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Continuer" }));
    expect(replace).toHaveBeenCalledWith("/");
  });

  it("skips the preview when this phone holds nothing", async () => {
    attach.planAttach.mockResolvedValue({
      ...plan(),
      counts: { ...COUNTS, sessions: 0, sets: 0, weighIns: 0 },
    });
    attach.runAttach.mockResolvedValue({ kind: "done" });
    show();
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(screen.queryByRole("button", { name: "Envoyer" })).toBeNull();
  });

  it("a token clear that fails at Pas maintenant stays marked for the next launch", async () => {
    forget.mockRejectedValueOnce(new Error("keystore"));
    const onClose = show();
    await previewed();
    fireEvent.click(screen.getByRole("button", { name: "Pas maintenant" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    await waitFor(() => expect(forget).toHaveBeenCalled());
    expect(tokenForgetPending()).toBe(true);
  });

  it("a token clear that lands at Pas maintenant leaves no mark", async () => {
    const onClose = show();
    await previewed();
    fireEvent.click(screen.getByRole("button", { name: "Pas maintenant" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    await waitFor(() => expect(tokenForgetPending()).toBe(false));
    expect(forget).toHaveBeenCalled();
  });

  it("Pas maintenant cancels, ends the session and closes", async () => {
    const onClose = show();
    await previewed();
    fireEvent.click(screen.getByRole("button", { name: "Pas maintenant" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(attach.cancelAttach).toHaveBeenCalledWith(remote, "ada");
    expect(local.close).toHaveBeenCalled();
    expect(forget).toHaveBeenCalled();
    expect(attach.runAttach).not.toHaveBeenCalled();
  });
});

describe("the attach's session and window", () => {
  it("waits for the account to open before it starts, then seals and begins", async () => {
    accounts.next = [{ kind: "loading" }];
    attach.runAttach.mockResolvedValue({ kind: "done" });
    const { rerender } = render(<AttachFlow onClose={vi.fn()} />);
    await new Promise((r) => setTimeout(r, 20));
    expect(attach.attachIdentity).not.toHaveBeenCalled();
    rerender(<AttachFlow onClose={vi.fn()} />);
    await previewed();
    fireEvent.click(sendButton());
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(control.begin).toHaveBeenCalledOnce();
    void attach.runAttach.mock.calls[0]![0].seal();
    expect(control.seal).toHaveBeenCalledOnce();
  });

  it("a preview that cannot open ends the session on the instance", async () => {
    attach.openPreview.mockRejectedValue(new Error("x"));
    show();
    await screen.findByRole("button", { name: "OK" });
    expect(attach.logoutAttach).toHaveBeenCalledOnce();
    expect(forget).toHaveBeenCalled();
  });

  it("Pas maintenant gives the phone back its earlier address", async () => {
    markAttachSignIn(ORIGIN, "https://old.test");
    const onClose = show();
    await previewed();
    fireEvent.click(screen.getByRole("button", { name: "Pas maintenant" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(attach.logoutAttach).toHaveBeenCalledOnce();
    expect(localStorage.getItem("belay.instance")).toBe("https://old.test");
  });

  it("Back while the preview shows ends the session as Pas maintenant does", async () => {
    const onClose = show();
    await previewed();
    act(() => void window.dispatchEvent(new PopStateEvent("popstate")));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(attach.cancelAttach).toHaveBeenCalledWith(remote, "ada");
    expect(forget).toHaveBeenCalled();
  });

  it("leaving while the preview shows ends the session", async () => {
    show();
    await previewed();
    cleanup();
    await waitFor(() => expect(forget).toHaveBeenCalled());
    expect(attach.logoutAttach).toHaveBeenCalled();
  });

  it("keeps Tab and Shift+Tab inside the window", async () => {
    show();
    await previewed();
    const dialog = screen.getByRole("dialog");
    const buttons = Array.from(dialog.querySelectorAll("button"));
    buttons.at(-1)!.focus();
    fireEvent.keyDown(dialog, { key: "Tab" });
    expect(document.activeElement).toBe(buttons[0]);
    fireEvent.keyDown(dialog, { key: "Tab", shiftKey: true });
    expect(document.activeElement).toBe(buttons.at(-1));
  });

  it("names a set by its exercise, and a session by its title", async () => {
    attach.runAttach.mockResolvedValue({
      kind: "refused",
      refused: [
        { kind: "set", key: "s", at: "2026-11-29T08:00:00.000Z", reason: "x" },
        { kind: "workout", key: "w", at: "2026-11-29T08:00:00.000Z", reason: "x" },
        { kind: "supplement", key: "p", at: "2026-11-29T08:00:00.000Z", reason: "x" },
      ],
    });
    attach.labelsOf.mockResolvedValueOnce([
      { kind: "sets", exerciseId: "bench-press", n: 1, date: "2026-11-18" },
      { kind: "workouts", code: "A", name: "Poussée", date: "2026-11-18" },
      { kind: "supplements", name: "Créatine" },
    ]);
    show();
    await previewed();
    fireEvent.click(sendButton());
    const items = await screen.findByRole("list", { name: "Le serveur a refusé ces saisies" });
    const shown = (items.textContent ?? "").replace(/[\u202f\u00a0]/g, " ");
    expect(shown).toMatch(/Poussée du mercredi 18 novembre/);
    expect(shown).toMatch(/Complément « Créatine »/);
  });

  it("is a modal dialog over an inert app", async () => {
    const app = document.createElement("div");
    app.id = "root";
    document.body.append(app);
    show();
    await previewed();
    expect(screen.getByRole("dialog").getAttribute("aria-modal")).toBe("true");
    expect(app.hasAttribute("inert")).toBe(true);
    cleanup();
    expect(app.hasAttribute("inert")).toBe(false);
    app.remove();
  });
});

describe("the session's end", () => {
  it("a logout that never answers: Pas maintenant closes at once, the token forgotten", async () => {
    attach.logoutAttach.mockReturnValueOnce(new Promise(() => {}));
    markAttachSignIn(ORIGIN, "https://old.test");
    const onClose = show();
    await previewed();
    fireEvent.click(screen.getByRole("button", { name: "Pas maintenant" }));
    await waitFor(() => expect(onClose).toHaveBeenCalledOnce());
    expect(forget).toHaveBeenCalledOnce();
    // Forgotten first, the logout started while the address was still the instance's.
    expect(forget.mock.invocationCallOrder[0]!).toBeLessThan(
      attach.logoutAttach.mock.invocationCallOrder[0]!,
    );
    expect(localStorage.getItem("belay.instance")).toBe("https://old.test");
  });

  it("Back while it reads stops the flow: no consent, no preview, the local store closed", async () => {
    let identify!: (v: unknown) => void;
    attach.attachIdentity.mockReturnValue(new Promise((r) => (identify = r)));
    const onClose = show();
    await waitFor(() => expect(attach.attachIdentity).toHaveBeenCalled());
    act(() => void window.dispatchEvent(new PopStateEvent("popstate")));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    identify({ id: "ada", displayName: "Ada" });
    await new Promise((r) => setTimeout(r, 20));
    expect(attach.recordAttachConsent).not.toHaveBeenCalled();
    expect(attach.openPreview).not.toHaveBeenCalled();
    expect(forget).toHaveBeenCalledOnce();
  });

  it("Back while the consent is recorded opens no preview and closes the local store", async () => {
    let record!: (v: unknown) => void;
    attach.recordAttachConsent.mockReturnValue(new Promise((r) => (record = r)));
    show();
    await waitFor(() => expect(attach.recordAttachConsent).toHaveBeenCalled());
    act(() => void window.dispatchEvent(new PopStateEvent("popstate")));
    record({ version: 1, at: "2026-11-29T08:00:00.000Z" });
    await new Promise((r) => setTimeout(r, 20));
    expect(attach.openPreview).not.toHaveBeenCalled();
    expect(local.close).toHaveBeenCalled();
  });

  it("Back while the account is pulled drops the preview's store and plans nothing", async () => {
    let pull!: (v: unknown) => void;
    attach.pullAccount.mockReturnValue(new Promise((r) => (pull = r)));
    show();
    await waitFor(() => expect(attach.pullAccount).toHaveBeenCalled());
    act(() => void window.dispatchEvent(new PopStateEvent("popstate")));
    pull(null);
    await new Promise((r) => setTimeout(r, 20));
    expect(attach.planAttach).not.toHaveBeenCalled();
    expect(attach.cancelAttach).toHaveBeenCalledWith(remote, "ada");
    expect(local.close).toHaveBeenCalled();
  });
});

describe("before the preview", () => {
  it("an open séance says to finish it, and nothing is asked of the server", async () => {
    local.get.mockResolvedValue({ id: "w1" });
    markAttachSignIn(ORIGIN, null);
    show();
    await screen.findByRole("heading", {
      name: "Termine ta séance avant de connecter un serveur.",
    });
    expect(attach.recordAttachConsent).not.toHaveBeenCalled();
    expect(forget).toHaveBeenCalled();
    expect(localStorage.getItem("belay.instance")).toBeNull();
  });

  for (const [what, setup] of [
    ["an identity not read", () => attach.attachIdentity.mockResolvedValue("unreached")],
    ["a consent not recorded", () => attach.recordAttachConsent.mockResolvedValue(null)],
    ["a pull refused", () => attach.pullAccount.mockResolvedValue("expired")],
    ["a throw", () => attach.openPreview.mockRejectedValue(new Error("x"))],
  ] as const)
    it(`${what} says nothing was sent and gives back the earlier address`, async () => {
      setup();
      markAttachSignIn(ORIGIN, "https://old.test");
      const onClose = show();
      await screen.findByText("Rien n’a été envoyé : tes données restent sur ce téléphone.", {
        normalizer: (s) => s.replace(/\u202f/g, " "),
      });
      expect(attach.runAttach).not.toHaveBeenCalled();
      expect(localStorage.getItem("belay.instance")).toBe("https://old.test");
      fireEvent.click(screen.getByRole("button", { name: "OK" }));
      expect(onClose).toHaveBeenCalled();
    });
});

describe("after Envoyer", () => {
  const sendWith = async (result: unknown) => {
    attach.runAttach.mockResolvedValue(result);
    const onClose = show();
    await previewed();
    fireEvent.click(sendButton());
    return onClose;
  };
  const text = (s: string) =>
    screen.findByText(s, { normalizer: (v) => v.replace(/\u202f/g, " ") });

  it("an open séance waits for its end", async () => {
    await sendWith({ kind: "busy" });
    await screen.findByRole("heading", { name: "Termine ta séance d’abord" });
    expect(end).toHaveBeenCalled();
    expect(forget).not.toHaveBeenCalled();
  });

  for (const reason of ["offline", "failed"])
    it(`a stop ${reason} resumes at the next launch, the session kept`, async () => {
      await sendWith({ kind: "stopped", reason });
      await text(
        reason === "offline"
          ? "Le réseau a coupé. La suite part dès la prochaine ouverture : rien n’est perdu, rien ne sera en double."
          : "L’envoi s’est arrêté. La suite part dès la prochaine ouverture : rien n’est perdu, rien ne sera en double.",
      );
      expect(forget).not.toHaveBeenCalled();
    });

  it("an interrupted send offers a retry now, or later", async () => {
    const onClose = await sendWith({ kind: "stopped", reason: "offline" });
    await screen.findByRole("heading", { name: "Envoi interrompu" });
    expect(screen.getByRole("dialog").querySelector("svg.lucide-wifi-off")).not.toBeNull();
    await text(
      "Le réseau a coupé. La suite part dès la prochaine ouverture : rien n’est perdu, rien ne sera en double.",
    );
    attach.runAttach.mockResolvedValue({ kind: "done" });
    fireEvent.click(screen.getByRole("button", { name: "Réessayer maintenant" }));
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(attach.runAttach).toHaveBeenCalledTimes(2);
    expect(onClose).not.toHaveBeenCalled();
  });

  it("Plus tard keeps the session for the resume", async () => {
    const onClose = await sendWith({ kind: "stopped", reason: "offline" });
    fireEvent.click(await screen.findByRole("button", { name: "Plus tard" }));
    expect(onClose).toHaveBeenCalled();
    expect(forget).not.toHaveBeenCalled();
  });

  for (const reason of ["consent", "expired", "deleted"])
    it(`a stop for ${reason} says nothing was sent and ends the session`, async () => {
      markAttachSignIn(ORIGIN, "https://old.test");
      await sendWith({ kind: "stopped", reason });
      await text("Rien n’a été envoyé : tes données restent sur ce téléphone.");
      expect(forget).toHaveBeenCalled();
      expect(localStorage.getItem("belay.instance")).toBe("https://old.test");
    });

  it("a throw reads as a stop that resumes", async () => {
    attach.runAttach.mockRejectedValue(new Error("x"));
    show();
    await previewed();
    fireEvent.click(sendButton());
    await text(
      "L’envoi s’est arrêté. La suite part dès la prochaine ouverture : rien n’est perdu, rien ne sera en double.",
    );
  });

  const REFUSED = {
    kind: "refused",
    refused: [
      { kind: "weight", key: "2026-11-29", at: "2026-11-29T08:00:00.000Z", reason: "refused" },
      { kind: "mystery", key: "x", at: "2026-11-29T08:00:00.000Z", reason: "unknown" },
      {
        kind: "set",
        key: "0199c3a2-7b1e-7cc0-8f3e-2d4b5a6c7d91",
        at: "2026-11-29T08:00:00.000Z",
        reason: "refused",
      },
    ],
  };

  it("refused entries are listed, and kept on this phone promises no later send", async () => {
    const onClose = await sendWith(REFUSED);
    await screen.findByRole("heading", { name: "Le serveur a refusé ces saisies" });
    const items = await screen.findByRole("list", { name: "Le serveur a refusé ces saisies" });
    const shown = (items.textContent ?? "").replace(/[\u202f\u00a0]/g, " ");
    expect(shown).toMatch(/Pesée du dimanche 29 novembre/);
    expect(shown).toMatch(/Série 2, séance du mercredi 18 novembre/);
    expect(shown).toMatch(/Saisie/);
    expect(document.body.textContent).not.toMatch(/[0-9a-f]{8}-[0-9a-f]{4}-/);
    expect(document.body.textContent).not.toMatch(/2026-11-29|, x/);
    fireEvent.click(screen.getByRole("button", { name: "Les garder sur ce téléphone" }));
    expect(screen.getByRole("status").textContent).toBe("Elles restent sur ce téléphone.");
    fireEvent.click(screen.getByRole("button", { name: "OK" }));
    expect(onClose).toHaveBeenCalled();
    await waitFor(() => expect(forget).toHaveBeenCalled());
    expect(attach.abandonRefused).not.toHaveBeenCalled();
  });

  it("abandoning asks first, then reruns without the refused entries", async () => {
    attach.abandonRefused.mockResolvedValue({ kind: "done" });
    await sendWith(REFUSED);
    fireEvent.click(await screen.findByRole("button", { name: "Abandonner ces saisies" }));
    expect(attach.abandonRefused).not.toHaveBeenCalled();
    const sheet = await screen.findByRole("dialog", { name: /^Abandonner ces saisies/ });
    fireEvent.click(
      Array.from(sheet.querySelectorAll("button")).find((b) => b.textContent === "Abandonner")!,
    );
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(attach.abandonRefused).toHaveBeenCalledWith(expect.objectContaining({ userId: "ada" }));
  });
});
