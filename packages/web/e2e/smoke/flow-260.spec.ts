import { expect, test, type Page } from "@playwright/test";

const orgName = "UAT Flow";

async function selectOrg(page: Page) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(orgName, "i") }).click();

  await expect(page.getByText(`Tool usage and cost overview for ${orgName}`)).toBeVisible();
}

async function openCostTrend(page: Page, period: string) {
  await page.goto(`/dashboard/cost-trend?period=${period}`);
  await expect(page.getByRole("heading", { name: "Cost Trend" })).toBeVisible();
  // The legend only renders once the trend has loaded.
  await expect(page.getByText("Billed", { exact: true }).first()).toBeVisible();
}

test.describe("owner cost trend", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("closed cycle period 2026-10 shows no spread-evenly caption", async ({ page }) => {
    await selectOrg(page);
    await openCostTrend(page, "2026-10");

    await expect(page.getByText(/spread evenly/i)).toHaveCount(0);
  });

  test("period 2026-11 shows no spread-evenly caption", async ({ page }) => {
    await selectOrg(page);
    await openCostTrend(page, "2026-11");

    await expect(page.getByText(/spread evenly/i)).toHaveCount(0);
  });
});
