import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

// A release names one version: the iPhone and Watch projects, the Android build and the
// changelog's newest section all carry it, so a tag never ships two numbers.
const root = join(dirname(fileURLToPath(import.meta.url)), "../../../..");

function read(path: string): string {
  return readFileSync(join(root, path), "utf8");
}

function versionHeadings(): string[] {
  return [...read("CHANGELOG.md").matchAll(/^## \[([^\]]+)\]/gm)].map((match) => match[1] ?? "");
}

describe("release versions", () => {
  it("the iPhone, Android and the CHANGELOG name one version", () => {
    const apple = [
      ...read("apps/apple/Belay.xcodeproj/project.pbxproj").matchAll(
        /MARKETING_VERSION = ([^;]+);/g,
      ),
    ].map((match) => match[1]);
    const android = /versionName "([^"]+)"/.exec(read("apps/mobile/android/app/build.gradle"))?.[1];
    const changelog = versionHeadings().find((heading) => /^\d+\.\d+\.\d+$/.test(heading));

    expect(apple.length).toBeGreaterThanOrEqual(5);
    expect(changelog).toBeDefined();
    expect(new Set(apple)).toEqual(new Set([changelog]));
    expect(android).toBe(changelog);
  });

  it("the CHANGELOG opens with Unreleased, then the newest version", () => {
    const [first, second] = versionHeadings();
    expect(first).toBe("Unreleased");
    expect(second).toMatch(/^\d+\.\d+\.\d+$/);
  });
});
