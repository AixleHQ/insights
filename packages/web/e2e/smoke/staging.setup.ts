import { expect, test as setup, type Page } from "@playwright/test";

const roles = [
  {
    name: "owner",
    email: process.env.E2E_OWNER_EMAIL,
    password: process.env.E2E_OWNER_PASSWORD,
    storageState: "./e2e/.auth/staging-owner.json",
  },
  {
    name: "member",
    email: process.env.E2E_MEMBER_EMAIL,
    password: process.env.E2E_MEMBER_PASSWORD,
    storageState: "./e2e/.auth/staging-member.json",
  },
] as const;

async function login(page: Page, email: string, password: string) {
  await page.goto("/");

  await page.getByRole("button", { name: /continue with email/i }).click();

  await page.getByLabel(/email|username/i).fill(email);
  await page.getByLabel(/password/i).fill(password);
  await page.getByRole("button", { name: /sign in|log in/i }).click();

  await expect(page).toHaveURL(
    (url) => url.origin === new URL(process.env.E2E_BASE_URL!).origin,
    { timeout: 30_000 },
  );
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 30_000 });
}

for (const role of roles) {
  setup(`authenticate staging ${role.name}`, async ({ page }) => {
    setup.setTimeout(60_000);
    if (!role.email || !role.password) {
      throw new Error(`E2E_${role.name.toUpperCase()}_EMAIL and E2E_${role.name.toUpperCase()}_PASSWORD are required`);
    }

    await login(page, role.email, role.password);
    await page.context().storageState({ path: role.storageState });
  });
}
