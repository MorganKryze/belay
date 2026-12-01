import { describe, expect, it } from "vitest";
import { versionGap } from "./contract";

// Literal versions, so the test fails if the contract is not raised.
describe("versionGap against this build's contract", () => {
  it("speaks contract version 2", () => {
    expect(versionGap(2)).toBeNull();
  });

  it("says an instance answering 1 is behind", () => {
    expect(versionGap(1)).toBe("instance-behind");
  });

  it("says an instance answering 3 is ahead", () => {
    expect(versionGap(3)).toBe("instance-ahead");
  });
});
