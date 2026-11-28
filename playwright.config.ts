import { defineConfig, devices } from "@playwright/test";

// The fixture exercises make-ci.yml's e2e stage: browser install, the HTML
// report, and the artifact upload and PR comment. Output directories are the
// ones make-ci.yml uploads.
export default defineConfig({
  testDir: "tests/e2e",
  outputDir: "test-results",
  forbidOnly: !!process.env.CI,
  retries: 0,
  reporter: [["list"], ["html", { outputFolder: "playwright-report", open: "never" }]],
  use: { trace: "retain-on-failure", screenshot: "only-on-failure" },
  projects: [{ name: "chromium", use: { ...devices["Desktop Chrome"] } }],
});
