import { test, expect } from "@playwright/test";
import * as fs from "fs";
import * as path from "path";

const authFile = "./e2e/.auth/user.json";

/**
 * US 9: creating an organization is Super Admin only. A user without any
 * organization sees the invitation path only. The API is stubbed because the
 * seeded e2e user already belongs to organizations.
 */
test.describe("No-organization user", () => {
  test("sees the invitation screen and no create-organization control", async ({ page }) => {
    await page.route("**/api/v1/users/me/organizations*", (route) =>
      route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ data: [], meta: { has_inactive_organizations: false } }),
      })
    );
    await page.route("**/api/v1/invitations/check*", (route) =>
      route.fulfill({
        status: 200,
        contentType: "application/json",
        body: JSON.stringify({ data: [] }),
      })
    );

    const authPath = path.resolve(authFile);
    if (!fs.existsSync(authPath)) {
      throw new Error("Auth file not found. Run npm run test:e2e:setup first.");
    }
    const authData = JSON.parse(fs.readFileSync(authPath, "utf-8"));
    await page.goto("/");
    const origin = authData.origins?.find(
      (o: { origin: string }) => o.origin === "http://localhost:5173"
    );
    for (const item of origin?.sessionStorage ?? []) {
      await page.evaluate(
        ({ key, value }) => sessionStorage.setItem(key, value),
        { key: item.name, value: item.value }
      );
    }

    await page.goto("/onboarding");

    await expect(page.getByText(/ask your admin for an invitation/i)).toBeVisible();
    await expect(page.getByRole("button", { name: /create organization/i })).toHaveCount(0);
    await expect(page.getByRole("button", { name: /log out/i })).toBeVisible();
  });
});
