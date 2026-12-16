import { expect, test, type Page } from "@playwright/test";

const sandboxName = "UAT Smoke assist sandbox";

async function openSandbox(page: Page) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(sandboxName, "i") }).click();

  await expect(page.getByText(`Tool usage and cost overview for ${sandboxName}`)).toBeVisible();
}

async function openProjectFilter(page: Page) {
  await page.getByRole("combobox").first().click();
}

test.describe("owner sandbox dashboard", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("shows both seeded projects", async ({ page }) => {
    await openSandbox(page);
    await openProjectFilter(page);

    await expect(page.getByRole("option", { name: "UAT Assist Alpha" })).toBeVisible();
    await expect(page.getByRole("option", { name: "UAT Assist Beta" })).toBeVisible();
  });
});

test.describe("member sandbox dashboard", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("shows the assigned project and hides the unassigned project", async ({ page }) => {
    await openSandbox(page);
    await openProjectFilter(page);

    await expect(page.getByRole("option", { name: "UAT Assist Alpha" })).toBeVisible();
    await expect(page.getByRole("option", { name: "UAT Assist Beta" })).toHaveCount(0);
  });
});
