import { afterEach, describe, expect, it } from "vitest";
import { clearErased, markErased, readErased, wasErased } from "./last-user";

afterEach(() => localStorage.clear());

describe("the erased account mark", () => {
  it("keeps the id with the time it was written", () => {
    markErased("a");
    expect(readErased()).toEqual({ id: "a", at: expect.any(Number) as number });
  });

  it("reads a bare id an earlier version wrote, cleared by any answer", () => {
    localStorage.setItem("belay.erased", "a");
    expect(readErased()).toEqual({ id: "a", at: 0 });
    clearErased("a", 1);
    expect(wasErased("a")).toBe(false);
  });

  it("reads nothing from a value it cannot use", () => {
    localStorage.setItem("belay.erased", "null");
    expect(readErased()).toBeNull();
    localStorage.setItem("belay.erased", JSON.stringify({ id: 1, at: 2 }));
    expect(readErased()).toBeNull();
  });

  it("clears only on an answer for that account, asked for after the erase", () => {
    localStorage.setItem("belay.erased", JSON.stringify({ id: "a", at: 100 }));
    clearErased("b", 200);
    clearErased("a", 100);
    expect(wasErased("a")).toBe(true);
    clearErased("a", 101);
    expect(wasErased("a")).toBe(false);
  });
});
