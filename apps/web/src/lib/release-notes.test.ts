import { describe, expect, it } from "vitest";
// @ts-expect-error: a plain Node script with no type declarations
import { sectionFor } from "../../../../scripts/release-notes.mjs";

const read = sectionFor as (changelog: string, version: string) => string | null;

const changelog = `# Changelog

Intro line.

## [Unreleased]

- Something not shipped yet.

## [1.0.0] - 2026-12-02

### Added
- The join page.

## [0.9.0] - 2026-11-01

- Older notes.
`;

describe("release notes", () => {
  it("a version gets its own section, without the heading", () => {
    const notes = read(changelog, "1.0.0");
    expect(notes).toBe("### Added\n- The join page.");
    expect(notes).not.toContain("## [1.0.0]");
    expect(notes).not.toContain("Older notes");
    expect(read(changelog, "0.9.0")).toBe("- Older notes.");
  });

  it("a pre-release takes its base version's notes", () => {
    expect(read(changelog, "1.0.0-rc.2")).toBe("### Added\n- The join page.");
  });

  it("a version with no section has no notes", () => {
    expect(read(changelog, "9.9.9")).toBeNull();
    expect(read(changelog, "1.0")).toBeNull();
  });

  it("Unreleased is never a release's notes", () => {
    expect(read(changelog, "Unreleased")).toBeNull();
    expect(read("## [Unreleased]\n\n- Next.\n", "1.0.0")).toBeNull();
  });
});
