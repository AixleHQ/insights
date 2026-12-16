import { config } from "@/lib/config";

/**
 * Host origin for `@aixle/insights init --host`.
 * Matches the logic previously inlined in IngestTokenConnectSheet: shell tools
 * need a real API base when the web app is served from a different origin than the API.
 */
export function resolveAixleIngestHost(): string {
  const ingestBase = import.meta.env.VITE_INGEST_BASE_URL;
  if (ingestBase) return String(ingestBase);
  const apiBase = import.meta.env.VITE_API_URL ?? "/api/v1";
  if (apiBase.startsWith("http")) {
    return String(apiBase).replace(/\/api\/v1\/?$/, "");
  }
  return window.location.origin;
}

/** Keycloak issuer URL for `@aixle/insights init --keycloak-url`, mirrors auth.ts's OIDC authority. */
export function resolveAixleKeycloakIssuer(): string {
  return `${config.keycloakUrl}/realms/${config.keycloakRealm}`;
}

const OTEL_COLLECTOR_HOST_BY_ENV: Record<string, string> = {
  staging: "otel-staging.insights.example.com",
  production: "otel.insights.example.com",
};

export function resolveOtelCollectorUrl(protocol: "http" | "grpc" = "http"): string {
  const port = protocol === "grpc" ? 4317 : 4318;
  const host = OTEL_COLLECTOR_HOST_BY_ENV[config.appEnv];
  return host ? `https://${host}:${port}` : `http://localhost:${port}`;
}

/** Where `install.sh` is served: the web app's own origin (it ships in `public/`). */
export function resolveInstallScriptUrl(): string {
  return `${window.location.origin}/install.sh`;
}
