import { test, expect, type Page } from "@playwright/test";

// FLOW-227: email/password login runs on the Aixle Insights-branded Keycloak page and the
// password grant is off for the SPA client. Runs against the local compose Keycloak.
const KEYCLOAK_URL = "http://localhost:8080";
const TOKEN_URL = `${KEYCLOAK_URL}/realms/db90/protocol/openid-connect/token`;

// Every Keycloak page must use the Aixle template, not the stock Keycloak chrome.
async function expectThemed(page: Page) {
  await expect(page.locator(".aixle-card")).toBeVisible();
  await expect(page.locator(".aixle-wordmark")).toHaveText("Aixle Insights");
  await expect(page.locator("#kc-header, .pf-c-login, .login-pf")).toHaveCount(0);
}

test.describe("keycloak-hosted email login", () => {
  // Do not reuse the logged-in storage state from the shared setup project.
  test.use({ storageState: { cookies: [], origins: [] } });

  test("Continue with Email lands on the branded Keycloak login page", async ({ page }) => {
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);

    await expect(page.getByText("Aixle Insights", { exact: true }).first()).toBeVisible();
    await expect(page.getByText(/Aixle Insights © 2026/)).toBeVisible();
    await expect(page.locator("#kc-login")).toBeVisible();
    await expect(page.getByText(/dual boot partners/i)).toHaveCount(0);
  });

  test("wrong password shows the themed error with no account-state hint", async ({ page }) => {
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    await page.locator("#username").fill("nobody@example.com");
    await page.locator("#password").fill("not-the-password");
    await page.locator("#kc-login").click();

    await expect(page.locator(".aixle-alert-error")).toContainText("Invalid email or password.");
  });

  test("forgot-password page renders in the theme", async ({ page }) => {
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    await page.locator("#kc-forgot-password").click();

    await expect(page.locator(".aixle-card")).toBeVisible();
    await expect(page.locator(".aixle-wordmark")).toHaveText("Aixle Insights");
  });

  test("login page fits a phone viewport without horizontal overflow", async ({ browser }) => {
    const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
    const page = await context.newPage();
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    await expectThemed(page);
    const overflow = await page.evaluate(
      () => document.documentElement.scrollWidth - document.documentElement.clientWidth
    );
    expect(overflow).toBeLessThanOrEqual(0);
    await context.close();
  });

  test("reset submit renders a themed page (sent, or branded error without SMTP)", async ({ page }) => {
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    await page.locator("#kc-forgot-password").click();
    await page.locator("#username").fill("nobody@example.com");
    await page.locator("form").first().evaluate((f: HTMLFormElement) => f.requestSubmit());
    await page.waitForLoadState("load");
    await expectThemed(page);
  });

  test("page-expired page is themed", async ({ page }) => {
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    const staleUrl = await page.locator("form#kc-form-login").getAttribute("action");
    expect(staleUrl).toBeTruthy();
    // Restart the flow in the same context, then re-open the first (now stale) action URL.
    await page.goto("/login");
    await page.getByRole("button", { name: /continue with email/i }).click();
    await page.waitForURL(/\/realms\/db90\//);
    await page.goto(staleUrl!);
    await page.waitForLoadState("load");
    await expectThemed(page);
  });

  test("generic error page is themed (bad redirect_uri)", async ({ page }) => {
    await page.goto(
      `${KEYCLOAK_URL}/realms/db90/protocol/openid-connect/auth?client_id=db90-web&response_type=code&redirect_uri=${encodeURIComponent("https://evil.example/cb")}`
    );
    await expectThemed(page);
  });

  test("logout-confirm page is themed", async ({ page }) => {
    await page.goto(`${KEYCLOAK_URL}/realms/db90/protocol/openid-connect/logout`);
    await expectThemed(page);
  });

  test("old /login/email bookmark forwards to the Keycloak login", async ({ page }) => {
    await page.goto("/login/email?redirect=%2Fprojects");
    await page.waitForURL(/\/realms\/db90\//);
    await expect(page.locator("#kc-login")).toBeVisible();
  });

  test("password grant is rejected for the SPA client", async ({ request }) => {
    const response = await request.post(TOKEN_URL, {
      form: { grant_type: "password", client_id: "db90-web", username: "x@example.com", password: "x" },
    });
    expect(response.status()).toBe(400);
    expect((await response.json()).error).toBe("unauthorized_client");
  });
});
