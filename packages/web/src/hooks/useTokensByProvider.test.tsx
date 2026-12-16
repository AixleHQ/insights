import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { api } from "@/lib/api";
import { queryKeys, useTokensByProvider } from "./useApi";

vi.mock("@/lib/api", () => ({
  api: { get: vi.fn(), put: vi.fn(), patch: vi.fn(), post: vi.fn(), delete: vi.fn() },
  downloadBlob: vi.fn(),
  ApiError: class ApiError extends Error {},
}));

const ORG = "org-1";
const PROJECT = "11111111-1111-4111-8111-111111111111";

function wrapper() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

async function requestedUrl(...args: Parameters<typeof useTokensByProvider> extends [string, ...infer R] ? R : never) {
  const { result } = renderHook(() => useTokensByProvider(ORG, ...args), { wrapper: wrapper() });
  await waitFor(() => expect(result.current.isSuccess).toBe(true));
  const calls = vi.mocked(api.get).mock.calls;
  return new URL(calls[calls.length - 1][0] as string, "http://x");
}

describe("useTokensByProvider", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.mocked(api.get).mockResolvedValue({ data: [], totals: {}, providers: [] });
  });

  it("calls the tokens_by_provider endpoint with dates, provider, project and tz", async () => {
    const url = await requestedUrl("2026-05-01", "2026-10-31", PROJECT, "cursor");

    expect(url.pathname).toBe(`/organizations/${ORG}/stats/tokens_by_provider`);
    expect(url.searchParams.get("start_date")).toBe("2026-05-01");
    expect(url.searchParams.get("end_date")).toBe("2026-10-31");
    expect(url.searchParams.get("provider")).toBe("cursor");
    expect(url.searchParams.get("project_id")).toBe(PROJECT);
    expect(url.searchParams.get("tz")).toBeTruthy();
  });

  it("sends the No project filter (__none__) as project_id=none", async () => {
    const url = await requestedUrl("2026-05-01", "2026-10-31", "__none__");

    expect(url.searchParams.get("project_id")).toBe("none");
  });

  it("omits unset filters but still sends tz", async () => {
    const url = await requestedUrl();

    expect(url.searchParams.has("start_date")).toBe(false);
    expect(url.searchParams.has("end_date")).toBe(false);
    expect(url.searchParams.has("project_id")).toBe(false);
    expect(url.searchParams.has("provider")).toBe(false);
    expect(url.searchParams.get("tz")).toBeTruthy();
  });

  it("changes the query key with each filter", () => {
    const base = queryKeys.stats.tokensByProvider(ORG, "2026-05-01", "2026-10-31", PROJECT, "cursor");
    const variants = [
      queryKeys.stats.tokensByProvider(ORG, "2026-06-01", "2026-10-31", PROJECT, "cursor"),
      queryKeys.stats.tokensByProvider(ORG, "2026-05-01", "2026-09-30", PROJECT, "cursor"),
      queryKeys.stats.tokensByProvider(ORG, "2026-05-01", "2026-10-31", "__none__", "cursor"),
      queryKeys.stats.tokensByProvider(ORG, "2026-05-01", "2026-10-31", PROJECT, "anthropic"),
    ];
    for (const v of variants) expect(JSON.stringify(v)).not.toBe(JSON.stringify(base));
  });
});
