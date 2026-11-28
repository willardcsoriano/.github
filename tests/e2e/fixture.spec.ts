import { pathToFileURL } from "node:url";
import { resolve } from "node:path";
import { expect, test } from "@playwright/test";

const page_url = pathToFileURL(resolve(__dirname, "fixture.html")).href;

test("the fixture page loads and reacts to a click", async ({ page }) => {
  await page.goto(page_url);
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("make-ci fixture");
  await expect(page.locator("#out")).toHaveText("idle");
  await page.getByRole("button", { name: "Click" }).click();
  await expect(page.locator("#out")).toHaveText("clicked");
});
