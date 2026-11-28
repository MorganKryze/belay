import { describe, expect, it } from "vitest";
import { safeReturnTo } from "./return-to";

describe("safeReturnTo", () => {
  it.each(["/", "/body", "/workouts?tab=history", "/settings/profile#top"])("keeps %s", (v) =>
    expect(safeReturnTo(v)).toBe(v),
  );
  it.each([
    undefined,
    42,
    "",
    "body",
    "//evil.example",
    "/\\evil.example",
    "/.//evil.example",
    "https://evil.example/",
    "/a\u0000b",
    "/a\nb",
    `/${"a".repeat(2048)}`,
  ])("refuses %j", (v) => expect(safeReturnTo(v)).toBe("/"));

  it("never needs URL.parse", () => {
    const parse = URL.parse;
    // @ts-expect-error: an older Safari has no URL.parse
    delete URL.parse;
    try {
      expect(safeReturnTo("/body")).toBe("/body");
    } finally {
      URL.parse = parse;
    }
  });
});
