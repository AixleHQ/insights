import { test as setup, expect } from "@playwright/test";
import * as fs from "fs";
import * as path from "path";

const authFile = "./e2e/.auth/user.json";

// Test credentials — override locally via E2E_TEST_EMAIL / E2E_TEST_PASSWORD env vars.
// Defaults to the canonical seeded user (ada.lovelace) used in CI and shared environments.
const TEST_EMAIL = process.env.E2E_TEST_EMAIL ?? "ada.lovelace@example.com";
const TEST_PASSWORD = process.env.E2E_TEST_PASSWORD ?? "password123";

// Keycloak configuration (must match frontend config)
const KEYCLOAK_URL = "http://localhost:8080";
const KEYCLOAK_REALM = "db90";

/**
 * Authentication setup for e2e tests.
 *
 * Logs in through the Keycloak-hosted login page (email + password form).
 */
setup("authenticate", async ({ page }) => {
  // Check if auth file already exists and was modified recently (within 30 mins)
  const authPath = path.resolve(authFile);
  if (fs.existsSync(authPath)) {
    try {
      const stats = fs.statSync(authPath);
      const ageMs = Date.now() - stats.mtimeMs;
      const thirtyMinsMs = 30 * 60 * 1000;

      if (ageMs < thirtyMinsMs) {
        const authData = JSON.parse(fs.readFileSync(authPath, "utf-8"));
        if (authData.cookies && authData.cookies.length > 0) {
          console.log(`Using existing auth state (${Math.round(ageMs / 60000)} minutes old)...`);
          return;
        }
      }
    } catch {
      console.log("Could not read existing auth file, will authenticate...");
    }
  }

  // Set timeout
  setup.setTimeout(60000);

  // Log in through the Keycloak-hosted login page (the password grant is disabled for
  // the SPA client). The SSO cookie lands in the browser context's cookies.
  console.log("Authenticating via the Keycloak login page...");

  await page.goto("/login");
  await page.getByRole("button", { name: /continue with email/i }).click();
  await page.waitForURL(`${KEYCLOAK_URL}/realms/${KEYCLOAK_REALM}/**`, { timeout: 30000 });
  await page.locator("#username").fill(TEST_EMAIL);
  await page.locator("#password").fill(TEST_PASSWORD);
  await page.locator("#kc-login").click();

  // Wait for dashboard to load
  await expect(page.getByRole("heading", { name: /dashboard/i })).toBeVisible({ timeout: 15000 });

  console.log("Login successful!");

  // Save the storage state (cookies + localStorage + we'll add sessionStorage manually)
  const storageState = await page.context().storageState();

  // Add sessionStorage to origins
  const sessionStorageData = await page.evaluate(() => {
    const data: { name: string; value: string }[] = [];
    for (let i = 0; i < sessionStorage.length; i++) {
      const key = sessionStorage.key(i);
      if (key) {
        data.push({ name: key, value: sessionStorage.getItem(key) || "" });
      }
    }
    return data;
  });

  // Find or create the origin entry for localhost:5173
  const originIndex = storageState.origins.findIndex(o => o.origin === "http://localhost:5173");
  if (originIndex >= 0) {
    // @ts-expect-error - adding sessionStorage which isn't in the type but we'll handle it
    storageState.origins[originIndex].sessionStorage = sessionStorageData;
  } else {
    storageState.origins.push({
      origin: "http://localhost:5173",
      localStorage: [],
      // @ts-expect-error - adding sessionStorage which isn't in the type but we'll handle it
      sessionStorage: sessionStorageData,
    });
  }

  // Save to file (ensure directory exists)
  fs.mkdirSync(path.dirname(authPath), { recursive: true });
  fs.writeFileSync(authPath, JSON.stringify(storageState, null, 2));
  console.log("Authentication state saved!");
});
