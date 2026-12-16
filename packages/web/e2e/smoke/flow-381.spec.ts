import { expect, test, type Page } from "@playwright/test";

const organizationName = "Acme Corp";
const projectName = "uat-326-home-project";

async function openProjectIntegrations(page: Page) {
  await page.goto("/");
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 30_000 });

  await page
    .getByRole("button")
    .filter({ has: page.getByText("Organization", { exact: true }) })
    .click();
  await page.getByRole("menuitem", { name: new RegExp(organizationName, "i") }).click();
  await expect(page.getByText(`Tool usage and cost overview for ${organizationName}`)).toBeVisible();

  await page.getByRole("link", { name: "Projects", exact: true }).first().click();
  await page.getByRole("link", { name: new RegExp(projectName, "i") }).first().click();
  await page.getByRole("tab", { name: "Integrations" }).click();
}

async function openProjectIntegrationsAtWidth(page: Page, width: number) {
  await openProjectIntegrations(page);
  await page.setViewportSize({ width, height: 900 });
}

test.describe("owner project integrations tab", () => {
  test.use({ storageState: "./e2e/.auth/staging-owner.json" });

  test("lists the OpenTelemetry card and the connector providers", async ({ page }) => {
    await openProjectIntegrations(page);

    await expect(page.getByText("OpenTelemetry (OTLP)")).toBeVisible({ timeout: 30_000 });
    await expect(page.getByRole("button", { name: "Connect" }).first()).toBeVisible();
  });

  for (const width of [768, 375]) {
    test(`keeps the integrations tab usable at ${width}px`, async ({ page }) => {
      await openProjectIntegrationsAtWidth(page, width);

      await expect(page.getByText("OpenTelemetry (OTLP)")).toBeVisible({ timeout: 30_000 });
      await expect(page.getByRole("button", { name: "Connect" }).first()).toBeVisible();
    });
  }
});
