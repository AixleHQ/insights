import { expect, test, type Page } from "@playwright/test";

const orgName = "UAT Flow";
const poProject = "FLOW-57-uat PO-owned";
const memberOnlyProject = "FLOW-63-uat member-only";

async function selectOrganization(page: Page) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible();

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(orgName, "i") }).click();
}

async function openProject(page: Page, name: string) {
  await page
    .getByRole("link", { name: /projects/i })
    .first()
    .click();
  await page.getByRole("link", { name }).first().click();
}

async function openPoProject(page: Page) {
  await selectOrganization(page);
  await openProject(page, poProject);
  await expect(page.getByRole("button", { name: "Connect Repository" })).toBeVisible();
}

async function openFeaturesTab(page: Page) {
  await page.getByRole("tab", { name: /features/i }).click();
}

test.describe("member connector pickers", () => {
  test.use({ storageState: "./e2e/.auth/staging-member.json" });

  test("step 1: Connect Repository lists the organization source control accounts", async ({ page }) => {
    await openPoProject(page);
    await page.getByRole("button", { name: "Connect Repository" }).click();

    const dialog = page.getByRole("dialog");
    await expect(dialog.getByText("Select a source control account and choose a repository")).toBeVisible();
    await dialog.getByRole("combobox").click();

    await expect(page.getByRole("option", { name: /GitHub · / }).first()).toBeVisible();
    await expect(page.getByRole("option", { name: /GitLab · / }).first()).toBeVisible();
    await expect(page.getByRole("option", { name: /Bitbucket · / }).first()).toBeVisible();
    await expect(page.getByText(/forbidden|403/i)).toHaveCount(0);
  });

  test("step 2: a GitHub account lists repositories and marks linked ones", async ({ page }) => {
    await openPoProject(page);
    await page.getByRole("button", { name: "Connect Repository" }).click();

    const dialog = page.getByRole("dialog");
    await dialog.getByRole("combobox").click();
    await page.getByRole("option", { name: "GitHub · mobile-dualbootpartners" }).click();

    await expect(dialog.getByText("Linked", { exact: true }).first()).toBeVisible();
    await expect(page.getByText(/forbidden|403/i)).toHaveCount(0);
  });

  test("step 3: Connect Jira Project and Connect Linear Project open without a refusal", async ({ page }) => {
    await openPoProject(page);
    await openFeaturesTab(page);

    await page.getByRole("button", { name: "Connect Jira Project" }).click();
    const jiraDialog = page.getByRole("dialog");
    await expect(jiraDialog.getByText("Select a Jira account and choose a project")).toBeVisible();
    await expect(jiraDialog.getByText("Jira Account", { exact: true })).toBeVisible();
    await expect(page.getByText(/forbidden|403/i)).toHaveCount(0);
    await page.keyboard.press("Escape");
    await expect(jiraDialog).toBeHidden();

    await page.getByRole("button", { name: "Connect Linear Project" }).click();
    const linearDialog = page.getByRole("dialog");
    await expect(linearDialog.getByText("Select a Linear account and choose a project")).toBeVisible();
    await expect(
      linearDialog.getByText("No Linear accounts connected. Add one in Integrations first."),
    ).toBeVisible();
    await expect(page.getByText(/forbidden|403/i)).toHaveCount(0);
  });

  test("step 6: at 375x500 the Connect Repository dialog fits and closes", async ({ page }) => {
    await openPoProject(page);
    await page.setViewportSize({ width: 375, height: 500 });

    await page.getByRole("button", { name: "Connect Repository" }).click();
    const dialog = page.getByRole("dialog");
    await expect(dialog).toBeVisible();

    const box = await dialog.boundingBox();
    expect(box).not.toBeNull();
    expect(box!.y).toBeGreaterThanOrEqual(0);
    expect(box!.y + box!.height).toBeLessThanOrEqual(500);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(375);

    await dialog.getByRole("button", { name: "Close" }).first().click();
    await expect(dialog).toBeHidden();
  });

  test("edge 8: on a tall desktop viewport the dialog keeps Close and fits", async ({ page }) => {
    await openPoProject(page);
    await page.setViewportSize({ width: 1440, height: 1000 });

    await page.getByRole("button", { name: "Connect Repository" }).click();
    const dialog = page.getByRole("dialog");
    await expect(dialog.getByRole("button", { name: "Close" }).first()).toBeVisible();

    const box = await dialog.boundingBox();
    expect(box).not.toBeNull();
    expect(box!.y + box!.height).toBeLessThanOrEqual(1000);
    expect(await page.evaluate(() => document.documentElement.scrollWidth)).toBeLessThanOrEqual(1440);
  });

  test("edge 11: a project where the member has no owner role hides the connect buttons", async ({ page }) => {
    await selectOrganization(page);
    await openProject(page, memberOnlyProject);

    await expect(page.getByRole("heading", { name: memberOnlyProject }).first()).toBeVisible();
    await expect(page.getByRole("button", { name: "Connect Repository" })).toHaveCount(0);

    await openFeaturesTab(page);
    await expect(page.getByRole("button", { name: "Connect Jira Project" })).toHaveCount(0);
    await expect(page.getByRole("button", { name: "Connect Linear Project" })).toHaveCount(0);
  });
});
