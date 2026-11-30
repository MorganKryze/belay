import { defineConfig } from "@playwright/test";

// The README's pictures, kept out of the e2e suite: that one reads `e2e/` only. Run it with
// `pnpm demo:capture` from the repository root; it writes into docs/media/.
const port = Number(process.env.DEMO_PORT ?? 4183);

export default defineConfig({
  testDir: ".",
  testMatch: "capture.ts",
  // One browser at a time: the captures are slow on purpose and the machine stays usable.
  workers: 1,
  timeout: 180_000,
  reporter: [["list"]],
  outputDir: "../test-results/demo",
  use: { baseURL: `http://localhost:${port}` },
  webServer: {
    command: `pnpm build && pnpm preview --port ${port} --strictPort`,
    cwd: "..",
    url: `http://localhost:${port}`,
    reuseExistingServer: !process.env.CI,
    gracefulShutdown: { signal: "SIGTERM", timeout: 5000 },
  },
});
