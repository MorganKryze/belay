// Where the app runs and which server it talks to. In a browser the page comes from its own
// server, always asked at the same origin with the session cookie. In the phone app the page comes
// from the app itself: the person gives their instance's address once, it is kept here, and each
// request carries the session token the app's native side keeps for that address. Startup-safe:
// the native code itself stays in lazy modules.
import { readLocalId } from "./local-mode";

type WithCapacitor = typeof globalThis & {
  Capacitor?: { isNativePlatform?: () => boolean; getPlatform?: () => string };
};

// The app's native side defines this global before the page's first script runs; a browser never
// has it.
export const isNative = (): boolean =>
  (globalThis as WithCapacitor).Capacitor?.isNativePlatform?.() === true;

// "android" in the Android app; null in a browser and on any other platform the bridge names.
// Android's app hands a page off its own origin to the system's browser: such a link takes no
// new tab there, and says where it opens.
export const opensInBrowser = (): boolean => nativePlatform() === "android";

export const nativePlatform = (): "android" | null =>
  isNative() && (globalThis as WithCapacitor).Capacitor?.getPlatform?.() === "android"
    ? "android"
    : null;

// The Android app opens on local mode or a server; the iPhone's web build and a browser never do.
export const offersLocalMode = (): boolean => nativePlatform() === "android";

// What a report and an export name: "android" in the Android app, "web" everywhere else.
export const platformName = (): "android" | "web" => nativePlatform() ?? "web";

const KEY = "belay.instance";

// The address is written only once the instance has answered (native/address.ts). Where storage
// refuses, nothing is kept and the app asks again at the next launch.
export function readInstance(): string | null {
  try {
    return localStorage.getItem(KEY);
  } catch {
    return null;
  }
}

export function forgetInstance(): void {
  try {
    localStorage.removeItem(KEY);
  } catch {
    // Nothing was kept.
  }
}

export function writeInstance(origin: string): void {
  try {
    localStorage.setItem(KEY, origin);
  } catch {
    // Asked again at the next launch.
  }
}

// The app's native side, once it has read the token kept for the stored instance.
export interface NativeSession {
  // The token kept for exactly this origin, or null: one instance's token never goes to another.
  token(origin: string): string | null;
  // Signs this app out: the token leaves the device.
  forget(): Promise<void>;
}
let session: NativeSession | null = null;
export const setNativeSession = (s: NativeSession): void => {
  session = s;
};
export const nativeSession = (): NativeSession | null => session;

// A path of the server (`/api/sync`) as this app must ask for it: unchanged in a browser, on the
// stored instance in the app.
export function apiUrl(path: string): string {
  return isNative() ? `${readInstance() ?? ""}${path}` : path;
}

// fetch for the server's own routes. In a browser: same origin, with the cookie, as always. In
// the app: the stored instance, the token in an Authorization header, never a cookie; with no
// instance stored nothing leaves the device.
export function apiFetch(path: string, init: RequestInit = {}): Promise<Response> {
  // A local account asks no server anything, whatever address or cookie is still around.
  if (readLocalId() !== null) return Promise.reject(new Error("local mode"));
  return serverFetch(path, init);
}

// The one exception to the local refusal, for an attach the person started: its identity
// (`/api/me`), the consent the server records (`/api/consent`), its batches (`/api/sync`) and
// the end of the session it opened (`/auth/logout`, POST only),
// and only those, while the store is still local. Imported by the attach's code only.
export const ATTACH_PATHS = ["/api/sync", "/api/me", "/api/consent", "/auth/logout"] as const;
export type AttachPath = (typeof ATTACH_PATHS)[number];
export function attachFetch(path: AttachPath, init: RequestInit = {}): Promise<Response> {
  if (
    !(ATTACH_PATHS as readonly string[]).includes(path) ||
    (path === "/auth/logout" && init.method !== "POST")
  )
    return Promise.reject(new Error("not an attach route"));
  return serverFetch(path, init);
}

function serverFetch(path: string, init: RequestInit): Promise<Response> {
  if (!isNative()) return fetch(path, { ...init, credentials: "same-origin" });
  const origin = readInstance();
  if (origin === null) return Promise.reject(new Error("no instance address yet"));
  const headers = new Headers(init.headers);
  const token = session?.token(origin) ?? null;
  if (token !== null) headers.set("Authorization", `Bearer ${token}`);
  return fetch(`${origin}${path}`, { ...init, headers, credentials: "omit" });
}

// The sync's check of the instance's contract version, in the Android app only: a browser is
// always served by its own instance. The question loads with the first check, outside the startup bundle.
export function contractCheck():
  (() => Promise<"instance-ahead" | "instance-behind" | null | "unreached">) | undefined {
  if (nativePlatform() !== "android") return undefined;
  return async () => {
    const origin = readInstance();
    if (origin === null) return "unreached";
    return import("./contract").then((m) => m.askVersionGap(origin));
  };
}
