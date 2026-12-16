import { test, expect } from "@playwright/test";
import * as fs from "fs";
import * as path from "path";

const authFile = "./e2e/.auth/user.json";

/**
 * AIX-636 — Profile → Tools tab as the seeded member:
 * five tools, an org-aware setup command, and no token anywhere in the page by default.
 */
async function restoreSessionStorage(page: import("@playwright/test").Page) {
  const authPath = path.resolve(authFile);
  if (!fs.existsSync(authPath)) {
    throw new Error("Auth file not found. Run npm run test:e2e:setup first.");
  }
  const authData = JSON.parse(fs.readFileSync(authPath, "utf-8"));
  await page.goto("/");
  const origin = authData.origins?.find((o: { origin: string }) => o.origin === "http://localhost:5173");
  if (origin?.sessionStorage) {
    for (const item of origin.sessionStorage) {
      await page.evaluate(
        ({ key, value }) => sessionStorage.setItem(key, value),
        { key: item.name, value: item.value },
      );
    }
    await page.reload();
  }
}

test.describe("Profile Tools tab", () => {
  test.beforeEach(async ({ page }) => {
    await restoreSessionStorage(page);
  });

  test("renders the setup commands without exposing a token by default", async ({ page }) => {
    await page.goto("/profile/tools");

    await expect(page.getByText("Connect your tools")).toBeVisible();
    for (const tool of ["Claude Code", "Cursor", "Codex", "Gemini CLI", "Kiro"]) {
      await expect(page.getByRole("heading", { name: tool })).toBeVisible();
    }
    await expect(page.getByLabel("Claude Code setup command")).toContainText("--organization-id");

    const html = await page.content();
    expect(html).not.toMatch(/aixle_[A-Za-z0-9_-]{8,}/);
    await expect(page.getByRole("button", { name: /reveal otlp token/i })).toHaveCount(0);
  });
});
