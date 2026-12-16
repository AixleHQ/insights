import { expect, test, type Page } from "@playwright/test";

async function selectOrganization(page: Page, name: string) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(name, "i") }).click();
}

test.describe("owner sidebar favorites", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("step 1: Acme Corp lists its own favorite and other-org favorites in a separate group", async ({ page }) => {
    await selectOrganization(page, "Acme Corp");

    await expect(page.getByText("Favorites", { exact: true })).toBeVisible();
    await expect(page.getByText("Favorites · other orgs")).toBeVisible();
    await expect(page.getByRole("link", { name: /uat-326-home-project/ })).toBeVisible();
    await expect(page.getByRole("link", { name: /uat-326-personal/ })).toBeVisible();
  });

  test("step 2: switching to UAT Flow moves the Acme Corp favorite to the other-orgs group", async ({ page }) => {
    await selectOrganization(page, "UAT Flow");

    await expect(page.getByText("Favorites · other orgs")).toBeVisible();
    await expect(page.getByRole("link", { name: /uat-326-home-project/ })).toBeVisible();
    await expect(page.getByRole("link", { name: /uat-326-personal/ })).toBeVisible();
  });

  test("step 3: an other-org favorite opens its project page", async ({ page }) => {
    await selectOrganization(page, "UAT Flow");

    await page.getByRole("link", { name: /uat-326-home-project/ }).click();

    await expect(page).toHaveURL(/\/projects\/[0-9a-f-]+/);
    await expect(page.getByRole("heading", { name: "uat-326-home-project", level: 1 })).toBeVisible();
  });
});

test.describe("member organizations card", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  async function openOrganizationsCard(page: Page) {
    await selectOrganization(page, "UAT Flow");
    await page.getByRole("tab", { name: "Personal" }).click();
    await expect(page.getByRole("combobox", { name: "Organizations per page" })).toBeVisible();
  }

  async function setPageSize(page: Page, size: string) {
    await page.getByRole("combobox", { name: "Organizations per page" }).click();
    await page.getByRole("option", { name: size }).click();
  }

  test("steps 5 and 6: 10 per page shows page 1 with Previous disabled, then page 2 with Next disabled", async ({ page }) => {
    await openOrganizationsCard(page);
    await setPageSize(page, "10 / page");

    await expect(page.getByText(/^Showing 10 of \d+ organizations$/)).toBeVisible();
    await expect(page.getByText(/^Page 1 of \d+$/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Previous" })).toBeDisabled();
    await expect(page.getByRole("button", { name: "Next" })).toBeEnabled();

    await page.getByRole("button", { name: "Next" }).click();

    await expect(page.getByText(/^Page 2 of \d+$/)).toBeVisible();
    await expect(page.getByRole("button", { name: "Previous" })).toBeEnabled();
    await expect(page.getByRole("button", { name: "Next" })).toBeDisabled();
  });

  test("step 7: 25 per page hides the pager", async ({ page }) => {
    await openOrganizationsCard(page);
    await setPageSize(page, "10 / page");
    await page.getByRole("button", { name: "Next" }).click();
    await expect(page.getByText(/^Page 2 of \d+$/)).toBeVisible();

    await setPageSize(page, "25 / page");

    await expect(page.getByText(/^Page \d+ of \d+$/)).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Next" })).toHaveCount(0);
  });
});
