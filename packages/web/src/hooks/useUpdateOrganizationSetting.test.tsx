import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { createElement } from "react";
import { useUpdateOrganizationSetting } from "./useApi";
import { getDashboardTimezone, setDashboardTimezone, DEFAULT_DASHBOARD_TIMEZONE } from "@/lib/display-timezone";

const mockApiPut = vi.fn();

vi.mock("@/lib/api", () => ({
  api: {
    get: vi.fn(),
    put: (...args: unknown[]) => mockApiPut(...args),
    patch: vi.fn(),
    post: vi.fn(),
    delete: vi.fn(),
  },
}));

let queryClient: QueryClient;

function wrapper({ children }: { children: React.ReactNode }) {
  return createElement(QueryClientProvider, { client: queryClient }, children);
}

describe("useUpdateOrganizationSetting timezone (AIX-750)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
    queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false, gcTime: 0 } },
    });
  });

  it("PUTs timezone and invalidates stats, projects, and org queries", async () => {
    mockApiPut.mockResolvedValue(undefined);
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");

    const { result } = renderHook(() => useUpdateOrganizationSetting(), { wrapper });

    result.current.mutate({
      orgId: "org-1",
      key: "timezone",
      value: "America/New_York",
    });

    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    expect(mockApiPut).toHaveBeenCalledWith("/organizations/org-1/settings/timezone", {
      value: "America/New_York",
    });
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["organizations", "org-1", "stats"] });
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["projects"] });
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["user", "organizations"] });
    expect(getDashboardTimezone()).toBe("America/New_York");
  });
});
