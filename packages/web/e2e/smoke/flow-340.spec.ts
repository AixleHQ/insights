import { expect, test, type Page } from "@playwright/test";

const memberOrgName = "UAT Flow";

async function selectOrganization(page: Page, name: string) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(name, "i") }).click();
}

async function openEvents(page: Page) {
  await page.goto("/events");
  await expect(page.getByRole("button", { name: "Filter" })).toBeVisible();
}

test.describe("owner events toolbar", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("step 1: toolbar shows Filter, Refresh and Export, and no Download", async ({ page }) => {
    await openEvents(page);

    await expect(page.getByRole("button", { name: "Filter" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Refresh" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Export" })).toBeVisible();
    await expect(page.getByRole("button", { name: /download/i })).toHaveCount(0);
  });

  test("step 5: export limit caption is shown under the toolbar", async ({ page }) => {
    await openEvents(page);

    await expect(
      page.getByText("Exports are limited to 25,000 events. Apply filters or narrow the date range."),
    ).toBeVisible();
  });

  for (const width of [768, 375]) {
    test(`E3: events page has no horizontal scroll at ${width}px and keeps Export visible`, async ({ page }) => {
      await selectOrganization(page, "Acme Corp");
      await page.setViewportSize({ width, height: 900 });
      await openEvents(page);

      await expect(page.getByRole("button", { name: "Export" })).toBeVisible();
      const overflows = await page.evaluate(
        () => document.documentElement.scrollWidth > document.documentElement.clientWidth,
      );
      expect(overflows).toBe(false);
    });
  }
});

test.describe("member events toolbar", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("step 4: member in UAT Flow sees Filter and Refresh but no Export", async ({ page }) => {
    await selectOrganization(page, memberOrgName);
    await openEvents(page);

    await expect(page.getByRole("button", { name: "Filter" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Refresh" })).toBeVisible();
    await expect(page.getByRole("button", { name: "Export" })).toHaveCount(0);
  });
});
