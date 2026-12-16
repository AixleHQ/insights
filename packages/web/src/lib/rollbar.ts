import Rollbar from "rollbar";
import { ErrorResponse } from "oidc-client-ts";
import { config } from "./config";

export const rollbarConfig: Rollbar.Configuration = {
  accessToken: config.rollbarClientToken,
  enabled: !!config.rollbarClientToken,
  environment: config.appEnv,
  captureUncaught: true,
  captureUnhandledRejections: true,
  // Second line of defence: reportAuthError already routes benign renew failures to
  // `info`, but a stale bundle in a long-lived tab still reports them at `error`. Drop
  // those at send time by inspecting the payload, independent of the bundle (AIX-858).
  checkIgnore: (_isUncaught, _args, payload) => isBenignAuthPayload(payload),
};

/**
 * Shared Rollbar instance for imperative reporters (auth.ts, callbacks). main.tsx passes
 * this to <RollbarProvider instance={…}> when a token exists; with an empty token it must
 * use `config={rollbarConfig}` instead — @rollbar/react rejects `instance` otherwise.
 */
export const rollbar = new Rollbar(rollbarConfig);

export interface AuthErrorContext {
  /** Which auth surface reported this, e.g. "AuthCallback", "silentRenew". */
  surface: string;
  [key: string]: unknown;
}

/**
 * `prompt=none` outcomes that just mean "not signed in — fall back to interactive login",
 * which the app handles gracefully. Logged at `info` so they stay out of the error stream.
 */
const BENIGN_OIDC_ERRORS = new Set([
  "login_required",
  "interaction_required",
  "consent_required",
  "account_selection_required",
]);

/**
 * Silent-renew surfaces. An `invalid_grant` here is the normal end of an SSO session
 * (idle timeout) that the app recovers from, so it's benign/`info`. The same code on an
 * interactive callback (AuthCallback) IS an anomaly and stays `error` (AIX-858, AIX-459).
 */
const SILENT_RENEW_SURFACES = new Set(["silentRenew", "automaticSilentRenew", "getAccessToken"]);

/**
 * Single benign classifier shared by reportAuthError and the checkIgnore guard so the two
 * paths can't drift: a prompt=none code, or invalid_grant on a silent-renew surface.
 */
function isBenignOidcError(oidcError: string | null | undefined, surface: string | undefined): boolean {
  if (!oidcError) return false;
  if (BENIGN_OIDC_ERRORS.has(oidcError)) return true;
  return oidcError === "invalid_grant" && !!surface && SILENT_RENEW_SURFACES.has(surface);
}

/**
 * Transient network failures on a silent-renew surface (`TypeError: Failed to fetch`, an
 * oidc-client-ts `ErrorTimeout`) are not `ErrorResponse`s and the app recovers on the next
 * interactive request, but unlike a dead SSO session they can also signal a real Keycloak
 * outage/CORS misconfig. Routed to `warning` so trends stay visible without flooding `error`
 * on one-off hiccups (AIX-858).
 */
function isTransientNetworkRenewError(error: unknown, surface: string | undefined): boolean {
  if (!surface || !SILENT_RENEW_SURFACES.has(surface)) return false;
  if (error instanceof ErrorResponse) return false;
  const name = error instanceof Error ? error.name : undefined;
  const message = error instanceof Error ? error.message : "";
  return name === "ErrorTimeout" || /failed to fetch|networkerror|load failed/i.test(message);
}

/**
 * checkIgnore guard: drop an item only if it is benign AND arrived at `error` level (a stale
 * pre-fix bundle, or a path bypassing reportAuthError). Benign items already downgraded to
 * `info` are kept for correlation; any payload without the oidc fields falls through.
 */
function isBenignAuthPayload(payload: unknown): boolean {
  const p = payload as
    | {
        level?: string;
        body?: { message?: { extra?: Record<string, unknown> }; trace?: { extra?: Record<string, unknown> } };
        custom?: Record<string, unknown>;
      }
    | null
    | undefined;
  if (p?.level !== "error") return false;
  const extra = p.custom ?? p.body?.message?.extra ?? p.body?.trace?.extra ?? undefined;
  if (!extra) return false;
  const oidcError = typeof extra.oidcError === "string" ? extra.oidcError : null;
  const surface = typeof extra.surface === "string" ? extra.surface : undefined;
  return isBenignOidcError(oidcError, surface);
}

/**
 * Report an auth/OIDC failure to Rollbar with structured context. Auth failures are all
 * caught locally, so this is the only path that surfaces them; the OIDC code + description
 * are pulled out as custom fields for correlation with Keycloak's server-side Events log.
 */
export function reportAuthError(error: unknown, context: AuthErrorContext): void {
  const oidc = error instanceof ErrorResponse ? error : undefined;
  const custom = {
    ...context,
    oidcError: oidc?.error ?? null,
    oidcErrorDescription: oidc?.error_description ?? null,
    reportedAt: new Date().toISOString(),
  };
  const message = `[auth] ${context.surface}${oidc?.error ? `: ${oidc.error}` : ""}`;

  const isBenign = isBenignOidcError(oidc?.error, context.surface);
  const isTransient = isTransientNetworkRenewError(error, context.surface);
  const level: "info" | "warning" | "error" = isBenign ? "info" : isTransient ? "warning" : "error";

  if (error instanceof Error) {
    rollbar[level](message, error, custom);
  } else {
    rollbar[level](message, custom);
  }
}
