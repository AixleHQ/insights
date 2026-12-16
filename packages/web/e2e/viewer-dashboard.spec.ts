import { test, expect } from "@playwright/test";

// FLOW-60 (US 6 / US 22): a viewer never lands on the Personal tab.
// Needs a viewer account; skipped when E2E_VIEWER_EMAIL / E2E_VIEWER_PASSWORD are unset.
const VIEWER_EMAIL = process.env.E2E_VIEWER_EMAIL;
const VIEWER_PASSWORD = process.env.E2E_VIEWER_PASSWORD;

test.describe("viewer dashboard", () => {
  test.skip(!VIEWER_EMAIL || !VIEWER_PASSWORD, "E2E_VIEWER_EMAIL / E2E_VIEWER_PASSWORD not set");

  // Do not reuse the owner storage state from the shared setup project.
  test.use({ storageState: { cookies: [], origins: [] } });

  test.beforeEach(async ({ page }) => {
    // Keycloak login via UI for the viewer account.
    await page.goto("/");
    await page.getByLabel(/email|username/i).fill(VIEWER_EMAIL!);
    await page.getByLabel(/password/i).fill(VIEWER_PASSWORD!);
    await page.getByRole("button", { name: /sign in|log in/i }).click();
    await page.waitForURL((url) => !url.hostname.includes("keycloak") && !url.pathname.includes("/realms/"));
  });

  for (const path of ["/", "/?tab=personal"]) {
    test(`${path} shows the viewer empty state and no Personal tab`, async ({ page }) => {
      await page.goto(path);
      await expect(page.getByText("Nothing to show for a viewer yet")).toBeVisible();
      await expect(page.getByRole("tab", { name: "Personal" })).toHaveCount(0);
    });
  }
});
