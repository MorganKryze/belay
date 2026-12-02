#!/usr/bin/env node
// Prints a version's section of the changelog, for the release workflow's notes.
// Usage: node scripts/release-notes.mjs <version> [changelog path]
// Exits 1 when the changelog has no section for that version.
import { readFileSync } from "node:fs";
import process from "node:process";
import { fileURLToPath } from "node:url";

// The section under `## [<version>]`, without its heading, up to the next `## [`. A pre-release
// (1.0.0-rc.2) reads its base version's section. Unreleased is never a release's notes.
export function sectionFor(changelog, version) {
  const base = /^\d+\.\d+\.\d+/.exec(version)?.[0];
  if (base === undefined) return null;
  const lines = changelog.split(/\r?\n/);
  const start = lines.findIndex((line) => line.startsWith(`## [${base}]`));
  if (start === -1) return null;
  const rest = lines.slice(start + 1);
  const end = rest.findIndex((line) => line.startsWith("## ["));
  const notes = (end === -1 ? rest : rest.slice(0, end)).join("\n").trim();
  return notes === "" ? null : notes;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [version, path = "CHANGELOG.md"] = process.argv.slice(2);
  let changelog = "";
  try {
    changelog = readFileSync(path, "utf8");
  } catch {
    // A missing changelog has no section either.
  }
  const notes = version === undefined ? null : sectionFor(changelog, version);
  if (notes === null) {
    process.stderr.write(`no CHANGELOG section for ${version ?? "(no version given)"}\n`);
    process.exit(1);
  }
  process.stdout.write(`${notes}\n`);
}
