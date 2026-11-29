const BASE = "http://belay.invalid";
const MAX_LENGTH = 2048;

// Where a sign-in may come back to, by the server's own rules (apps/server/src/auth/return-to.ts):
// a path of this app only, never another host, a backslash, a control character or an over-long
// value; checked again once normalised, since dot segments can make "//host" of "/.//host".
// `new URL` in a try, not URL.parse, which Safari before 17.4 lacks.
export function safeReturnTo(value: unknown): string {
  if (
    typeof value !== "string" ||
    value.length > MAX_LENGTH ||
    !value.startsWith("/") ||
    value.startsWith("//") ||
    value.startsWith("/\\") ||
    /[\p{Cc}\\]/u.test(value)
  )
    return "/";
  let url: URL;
  try {
    url = new URL(value, BASE);
  } catch {
    return "/";
  }
  const path = url.pathname + url.search + url.hash;
  return url.origin === BASE && !path.startsWith("//") && path.length <= MAX_LENGTH ? path : "/";
}
