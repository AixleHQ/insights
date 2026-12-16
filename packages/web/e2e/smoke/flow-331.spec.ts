import { expect, test, type Page } from "@playwright/test";

const orgName = "UAT BM-11 Subscription";

async function openSubscription(page: Page, org = orgName) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 30_000 });

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(org, "i") }).click();
  await expect(page.getByText(`Tool usage and cost overview for ${org}`)).toBeVisible({
    timeout: 30_000,
  });

  await page.goto("/settings/subscription");
}

test.describe("owner subscription page", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("step 2: Manage subscription is a disabled button", async ({ page }) => {
    await openSubscription(page);

    await expect(page.getByRole("button", { name: "Manage subscription" })).toBeDisabled({
      timeout: 30_000,
    });
    await expect(page.getByText("Subscription management is not available yet")).toBeVisible();
  });
});

test.describe("member subscription page", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("step 4: member sees Access Denied", async ({ page }) => {
    await openSubscription(page);

    await expect(page.getByText("Access Denied")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByText("You don't have permission to access this page.")).toBeVisible();
  });
});
