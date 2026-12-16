import { expect, test, type Page } from "@playwright/test";

const orgName = "UAT Flow";
const attributionProject = "UAT-106 Attribution";

async function selectOrganization(page: Page) {
  await page.goto("/");
  // A one-time "You're connected" welcome dialog can cover the page on a fresh session.
  const welcome = page.getByRole("button", { name: /continue to dashboard/i });
  const dashboard = page.getByRole("heading", { name: /dashboard/i });
  await expect(dashboard.or(welcome).first()).toBeVisible();
  if (await welcome.isVisible()) {
    await welcome.click();
  }
  await expect(dashboard).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(orgName, "i") }).click();
  await expect(
    page.getByText(`Tool usage and cost overview for ${orgName}`),
  ).toBeVisible();
}

async function openFeatures(page: Page, project: string) {
  await selectOrganization(page);
  await page
    .getByRole("link", { name: "Projects", exact: true })
    .first()
    .click();
  await page.getByRole("link", { name: `View ${project}` }).click();
  await expect(
    page.getByRole("heading", { name: project, exact: true }),
  ).toBeVisible({ timeout: 15_000 });
  await page.getByRole("tab", { name: "Features" }).click({ timeout: 15_000 });
  await expect(
    page.getByRole("heading", { name: "Features", exact: true }),
  ).toBeVisible();
}

async function openDrawer(page: Page, ref: string) {
  await page.getByText(ref, { exact: true }).click({ timeout: 15_000 });
  const drawer = page.getByRole("dialog");
  await expect(drawer).toBeVisible();
  await expect(drawer.getByText("Feature activity and AI usage")).toBeVisible();
  return drawer;
}

test.describe("owner features tab, per-ticket measured AI usage", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("step 1-2: rows per ticket and separate Measured and Estimate summary", async ({
    page,
  }) => {
    await openFeatures(page, attributionProject);

    for (const ref of ["UAT106-1", "UAT106-2", "UAT106-3", "UAT106-4"]) {
      await expect(page.getByText(ref, { exact: true })).toBeVisible({
        timeout: 15_000,
      });
    }
    await expect(
      page.getByText("measured", { exact: true }).first(),
    ).toBeVisible();
    await expect(
      page.getByText("estimate", { exact: true }).first(),
    ).toBeVisible();

    await expect(
      page.getByText("Tagged with a ticket", { exact: true }),
    ).toBeVisible();
    await expect(
      page.getByText("Not the project total", { exact: true }),
    ).toBeVisible();
  });

  test("step 4: drawer shows measured usage, contributor and the unlinked-usage note", async ({
    page,
  }) => {
    await openFeatures(page, attributionProject);
    const drawer = await openDrawer(page, "UAT106-1");

    await expect(drawer.getByText(/ai usage · measured/i)).toBeVisible({
      timeout: 15_000,
    });
    await expect(drawer.getByText("UAT Member", { exact: true })).toBeVisible();
    await expect(
      drawer.getByText("Includes usage not linked to a person."),
    ).toBeVisible();
  });
});

test.describe("member features tab, per-ticket measured AI usage", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("step 7: member drawer shows own contributor figures and hides the unlinked-usage note", async ({
    page,
  }) => {
    await openFeatures(page, attributionProject);
    const drawer = await openDrawer(page, "UAT106-1");

    await expect(drawer.getByText("UAT Member", { exact: true })).toBeVisible();
    await expect(
      drawer.getByText("You see AI usage for your own work only."),
    ).toBeVisible();
    await expect(
      drawer.getByText("Includes usage not linked to a person."),
    ).toHaveCount(0);
  });
});
