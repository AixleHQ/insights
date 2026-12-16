import { describe, it, expect, vi, beforeEach } from "vitest";
import { ErrorResponse } from "oidc-client-ts";

const { errorSpy, infoSpy, warningSpy } = vi.hoisted(() => ({
  errorSpy: vi.fn(),
  infoSpy: vi.fn(),
  warningSpy: vi.fn(),
}));

// Stub the Rollbar client so reportAuthError's level routing is observable without a
// real network reporter. oidc-client-ts stays real so ErrorResponse is a genuine instance.
vi.mock("rollbar", () => ({
  default: vi.fn(function () {
    return { error: errorSpy, info: infoSpy, warning: warningSpy };
  }),
}));

import { reportAuthError, rollbarConfig } from "./rollbar";

describe("reportAuthError", () => {
  beforeEach(() => {
    errorSpy.mockClear();
    infoSpy.mockClear();
    warningSpy.mockClear();
  });

  it("logs benign prompt=none OIDC codes at info level, not error", () => {
    for (const code of [
      "login_required",
      "interaction_required",
      "consent_required",
      "account_selection_required",
    ]) {
      infoSpy.mockClear();
      errorSpy.mockClear();
      reportAuthError(new ErrorResponse({ error: code }), { surface: "silentRenew" });
      expect(infoSpy).toHaveBeenCalledTimes(1);
      expect(errorSpy).not.toHaveBeenCalled();
    }
  });

  it("logs real OIDC failures (e.g. invalid_grant) at error level on non-renew surfaces", () => {
    reportAuthError(new ErrorResponse({ error: "invalid_grant" }), { surface: "AuthCallback" });
    expect(errorSpy).toHaveBeenCalledTimes(1);
    expect(infoSpy).not.toHaveBeenCalled();
  });

  it("treats invalid_grant as benign (info) on silent-renew surfaces — expected SSO expiry", () => {
    for (const surface of ["silentRenew", "automaticSilentRenew", "getAccessToken"]) {
      infoSpy.mockClear();
      errorSpy.mockClear();
      reportAuthError(new ErrorResponse({ error: "invalid_grant" }), { surface });
      expect(infoSpy).toHaveBeenCalledTimes(1);
      expect(errorSpy).not.toHaveBeenCalled();
    }
  });

  it("routes transient network/timeout renew failures to warning, not error (AIX-858)", () => {
    for (const error of [new TypeError("Failed to fetch"), Object.assign(new Error("timed out"), { name: "ErrorTimeout" })]) {
      for (const surface of ["silentRenew", "automaticSilentRenew", "getAccessToken"]) {
        warningSpy.mockClear();
        errorSpy.mockClear();
        infoSpy.mockClear();
        reportAuthError(error, { surface });
        expect(warningSpy).toHaveBeenCalledTimes(1);
        expect(errorSpy).not.toHaveBeenCalled();
        expect(infoSpy).not.toHaveBeenCalled();
      }
    }
  });

  it("logs non-renew / non-network errors at error level", () => {
    reportAuthError(new TypeError("Failed to fetch"), { surface: "AuthCallback" });
    expect(errorSpy).toHaveBeenCalledTimes(1);
    expect(warningSpy).not.toHaveBeenCalled();
    expect(infoSpy).not.toHaveBeenCalled();
  });

  it("includes the OIDC error code in custom context", () => {
    reportAuthError(new ErrorResponse({ error: "login_required" }), { surface: "silentRenew" });
    const custom = infoSpy.mock.calls[0]?.[2] as { oidcError?: string };
    expect(custom.oidcError).toBe("login_required");
  });
});

describe("rollbarConfig.checkIgnore — send-time benign guard", () => {
  const checkIgnore = rollbarConfig.checkIgnore!;
  const payload = (level: string, extra: Record<string, unknown>) => ({ level, custom: extra });

  it("ignores benign invalid_grant renew errors that slip through at error level (stale bundle)", () => {
    expect(
      checkIgnore(true, [], payload("error", { oidcError: "invalid_grant", surface: "automaticSilentRenew" })),
    ).toBe(true);
  });

  it("ignores benign prompt=none codes reported at error level", () => {
    expect(
      checkIgnore(true, [], payload("error", { oidcError: "login_required", surface: "silentRenew" })),
    ).toBe(true);
  });

  it("keeps benign items already downgraded to info (preserves correlation)", () => {
    expect(
      checkIgnore(false, [], payload("info", { oidcError: "invalid_grant", surface: "automaticSilentRenew" })),
    ).toBe(false);
  });

  it("keeps real invalid_grant on interactive callback surfaces at error level", () => {
    expect(
      checkIgnore(true, [], payload("error", { oidcError: "invalid_grant", surface: "AuthCallback" })),
    ).toBe(false);
  });

  it("never ignores non-auth payloads (no oidc custom fields)", () => {
    expect(checkIgnore(true, [], payload("error", {}))).toBe(false);
    expect(checkIgnore(true, [], { level: "error", body: { trace: {} } })).toBe(false);
  });
});
