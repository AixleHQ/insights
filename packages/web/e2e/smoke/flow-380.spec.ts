import { expect, test, type Page } from "@playwright/test";

const orgName = "UAT Flow";

async function openOrgReport(page: Page) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 30_000 });

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(orgName, "i") }).click();
  await expect(page.getByText(`Tool usage and cost overview for ${orgName}`)).toBeVisible({ timeout: 30_000 });

  await page.goto("/dashboard/engineering-output?period=all_time");
}

test.describe("owner engineering output report", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("shows the commits, PRs and lines KPIs", async ({ page }) => {
    await openOrgReport(page);

    await expect(page.getByText("Commits", { exact: true }).first()).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("PRs", { exact: true }).first()).toBeVisible();
    await expect(page.getByText("Lines", { exact: true }).first()).toBeVisible();
  });
});

test.describe("member engineering output report", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("is denied access to the report", async ({ page }) => {
    await openOrgReport(page);

    await expect(page.getByText("Access Denied")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("You don't have permission to access this page.")).toBeVisible();
    await expect(page.getByRole("link", { name: /back to dashboard/i }).or(page.getByRole("button", { name: /back to dashboard/i }))).toBeVisible();
  });
});
