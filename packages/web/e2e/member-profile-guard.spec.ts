import { test, expect, type Page } from "@playwright/test";

/**
 * FLOW-45: direct-URL access to /members/:id.
 *
 * - A project owner (PO) reaches the profile of a member of a project they own.
 * - A project member (PM) opening another member's profile sees the access-denied state,
 *   not an empty page.
 *
 * Fixtures come from packages/api/db/seeds.rb (development, or E2E_SEED=1) and the Keycloak
 * users created by keycloak/dev-e2e-users.sh (dev compose only): e2e.po owns a project containing e2e.target;
 * e2e.pm is a plain member of another project. Override with E2E_PO_* / E2E_PM_* /
 * E2E_TARGET_EMAIL. Nothing is skipped: missing fixtures fail the test.
 */

const KEYCLOAK_URL = "http://localhost:8080";
const KEYCLOAK_REALM = "db90";

// Role scenarios start unauthenticated; each logs in as its own user.
test.use({ storageState: { cookies: [], origins: [] } });

async function loginAs(page: Page, email: string, password: string) {
  await page.goto("/login");
  await page.getByRole("button", { name: /continue with email/i }).click();
  await page.waitForURL(`${KEYCLOAK_URL}/realms/${KEYCLOAK_REALM}/**`, { timeout: 30000 });
  await page.locator("#username").fill(email);
  await page.locator("#password").fill(password);
  await page.locator("#kc-login").click();
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 15000 });
}

const PO_EMAIL = process.env.E2E_PO_EMAIL ?? "e2e.po@example.com";
const PO_PASSWORD = process.env.E2E_PO_PASSWORD ?? "password123";
const PM_EMAIL = process.env.E2E_PM_EMAIL ?? "e2e.pm@example.com";
const PM_PASSWORD = process.env.E2E_PM_PASSWORD ?? "password123";
const TARGET_EMAIL = process.env.E2E_TARGET_EMAIL ?? "e2e.target@example.com";
const TARGET_NAME = "E2E Target Member";

async function accessToken(page: Page): Promise<string> {
  const token = await page.evaluate(() => {
    const key = Object.keys(sessionStorage).find((k) => k.includes("oidc"));
    return key ? (JSON.parse(sessionStorage.getItem(key) || "{}").access_token as string) : "";
  });
  expect(token).toBeTruthy();
  return token;
}

// Resolve the target's organization-membership id through the API as the given (logged-in) user.
async function resolveTargetMembership(page: Page): Promise<{ orgId: string; id: string }> {
  const headers = { Authorization: `Bearer ${await accessToken(page)}` };
  const orgs = await (await page.request.get("/api/v1/users/me/organizations", { headers })).json();
  const orgId = String(orgs.data[0].id);
  const members = await (await page.request.get(`/api/v1/organizations/${orgId}/members`, { headers })).json();
  const target = members.data.find((m: { user: { email: string } }) => m.user.email === TARGET_EMAIL);
  expect(target, `seeded target ${TARGET_EMAIL} must be visible in the member list`).toBeTruthy();
  return { orgId, id: String(target.id) };
}

test.describe("/members/:id route guard", () => {
  test("project owner reaches a member of an owned project by URL", async ({ page }) => {
    await loginAs(page, PO_EMAIL, PO_PASSWORD);
    const { orgId, id } = await resolveTargetMembership(page);

    const statsResponse = page.waitForResponse(
      (r) => r.url().includes(`/organizations/${orgId}/members/${id}/dashboard_stats`) && r.request().method() === "GET"
    );
    await page.goto(`/members/${id}`);

    expect((await statsResponse).status()).toBe(200);
    await expect(page.getByRole("heading", { name: TARGET_NAME })).toBeVisible({ timeout: 15000 });
    await expect(page.getByText("Access denied")).toHaveCount(0);
    await expect(page).toHaveURL(new RegExp(`/members/${id}`));
  });

  test("project member is blocked from another member's profile by URL", async ({ page }) => {
    // Plain members can list org members, so the PM resolves the target id the same way.
    await loginAs(page, PM_EMAIL, PM_PASSWORD);
    const { id } = await resolveTargetMembership(page);

    await page.goto(`/members/${id}`);

    await expect(page.getByText("Access denied")).toBeVisible({ timeout: 15000 });
    await expect(page.getByRole("link", { name: /back to team/i })).toBeVisible();
    await expect(page.getByRole("heading", { name: TARGET_NAME })).toHaveCount(0);
  });
});
