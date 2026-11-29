import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import i18n from "@/i18n";
import { attachSignedIn, markAttachSignIn } from "@/lib/local-mode";
import { setNativeSession } from "@/lib/platform";

const attach = vi.hoisted(() => ({
  attachIdentity: vi.fn(),
  recordAttachConsent: vi.fn(),
  openPreview: vi.fn(),
  pullAccount: vi.fn(),
  planAttach: vi.fn(),
  runAttach: vi.fn(),
  abandonRefused: vi.fn(),
  cancelAttach: vi.fn(),
}));
const local = vi.hoisted(() => ({ get: vi.fn(), close: vi.fn() }));
const control = vi.hoisted(() => ({ begin: vi.fn(), seal: vi.fn() }));
vi.mock("@/sync/attach", () => attach);
vi.mock("@/sync/db", () => ({ openAccountDb: vi.fn(async () => local) }));
vi.mock("@/sync/account", () => ({
  useAccount: () => ({ kind: "open", local: true, attach: control }),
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
  changes: 3,
  overlaps: [
    { kind: "weights", key: "2026-11-29", field: "weightKg", kept: "local" },
    { kind: "profile", key: "profile", field: "height", kept: "account" },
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
    expect(screen.getByText("2 séances")).toBeTruthy();
    expect(screen.getByText("1 série")).toBeTruthy();
    expect(screen.getByText("0 activité")).toBeTruthy();
    expect(screen.getByText(/^2 valeurs existent des deux côtés/)).toBeTruthy();
    const toggle = screen.getByRole("button", { name: "Voir les valeurs" });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(toggle);
    expect(screen.getByText(/^Pesée, 2026-11-29.*celle de ce téléphone$/)).toBeTruthy();
    expect(screen.getByText(/^Profil, profile.*celle de ton compte$/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Masquer les valeurs" }));
    expect(screen.queryByText(/^Pesée, 2026-11-29/)).toBeNull();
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
    expect((await screen.findByRole("status")).textContent).toBe(
      "Envoi de tes données vers belay.test…",
    );
    expect(control.begin).toHaveBeenCalledOnce();
    expect(attach.runAttach).toHaveBeenCalledWith(
      expect.objectContaining({
        local,
        account: remote,
        localId: "local-1",
        userId: "ada",
        displayName: "Ada",
        consent: { version: 1, at: "2026-11-29T08:00:00.000Z" },
        seal: control.seal,
      }),
    );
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

describe("before the preview", () => {
  it("an open séance says to finish it, and nothing is asked of the server", async () => {
    local.get.mockResolvedValue({ id: "w1" });
    show();
    await screen.findByRole("heading", {
      name: "Termine ta séance avant de connecter un serveur.",
    });
    expect(attach.recordAttachConsent).not.toHaveBeenCalled();
    expect(forget).toHaveBeenCalled();
  });

  for (const [what, setup] of [
    ["an identity not read", () => attach.attachIdentity.mockResolvedValue("unreached")],
    ["a consent not recorded", () => attach.recordAttachConsent.mockResolvedValue(null)],
    ["a pull refused", () => attach.pullAccount.mockResolvedValue("expired")],
    ["a throw", () => attach.openPreview.mockRejectedValue(new Error("x"))],
  ] as const)
    it(`${what} says nothing was sent`, async () => {
      setup();
      const onClose = show();
      await screen.findByText("Rien n’a été envoyé : tes données restent sur ce téléphone.", {
        normalizer: (s) => s.replace(/\u202f/g, " "),
      });
      expect(attach.runAttach).not.toHaveBeenCalled();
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
  const text = (s: string) => screen.findByText(s, { normalizer: (v) => v.replace(/\u202f/g, " ") });

  it("an open séance waits for its end", async () => {
    await sendWith({ kind: "busy" });
    await screen.findByRole("heading", { name: "Termine ta séance d’abord" });
    expect(end).toHaveBeenCalled();
    expect(forget).not.toHaveBeenCalled();
  });

  for (const reason of ["offline", "failed"])
    it(`a stop ${reason} resumes at the next launch, the session kept`, async () => {
      await sendWith({ kind: "stopped", reason });
      await text("L’envoi reprendra à la prochaine ouverture.");
      expect(forget).not.toHaveBeenCalled();
    });

  for (const reason of ["consent", "expired", "deleted"])
    it(`a stop for ${reason} says nothing was sent and ends the session`, async () => {
      await sendWith({ kind: "stopped", reason });
      await text("Rien n’a été envoyé : tes données restent sur ce téléphone.");
      expect(forget).toHaveBeenCalled();
    });

  it("a throw reads as a stop that resumes", async () => {
    attach.runAttach.mockRejectedValue(new Error("x"));
    show();
    await previewed();
    fireEvent.click(sendButton());
    await text("L’envoi reprendra à la prochaine ouverture.");
  });

  const REFUSED = {
    kind: "refused",
    refused: [
      { kind: "weight", key: "2026-11-29", at: "2026-11-29T08:00:00.000Z", reason: "refused" },
      { kind: "mystery", key: "x", at: "2026-11-29T08:00:00.000Z", reason: "unknown" },
    ],
  };

  it("refused entries are listed, and kept on this phone says the export comes later", async () => {
    const onClose = await sendWith(REFUSED);
    await screen.findByRole("heading", { name: "Le serveur a refusé ces saisies" });
    expect(screen.getByText("Pesée, 2026-11-29")).toBeTruthy();
    expect(screen.getByText("Saisie, x")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Les garder sur ce téléphone" }));
    expect(screen.getByRole("status").textContent).toMatch(/^L’export de tes données arrive/);
    fireEvent.click(screen.getByRole("button", { name: "OK" }));
    expect(onClose).toHaveBeenCalled();
    expect(attach.abandonRefused).not.toHaveBeenCalled();
  });

  it("abandoning asks first, then reruns without the refused entries", async () => {
    attach.abandonRefused.mockResolvedValue({ kind: "done" });
    await sendWith(REFUSED);
    fireEvent.click(await screen.findByRole("button", { name: "Abandonner ces saisies" }));
    expect(attach.abandonRefused).not.toHaveBeenCalled();
    const sheet = await screen.findByRole("dialog");
    fireEvent.click(
      Array.from(sheet.querySelectorAll("button")).find((b) => b.textContent === "Abandonner")!,
    );
    await screen.findByRole("heading", { name: "Tes données sont sur belay.test" });
    expect(attach.abandonRefused).toHaveBeenCalledWith(expect.objectContaining({ userId: "ada" }));
  });
});
