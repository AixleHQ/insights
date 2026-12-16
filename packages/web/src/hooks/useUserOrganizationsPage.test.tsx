import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { createElement } from "react";
import { useUserOrganizationsPage } from "./useApi";

const mockApiGet = vi.fn();

vi.mock("@/lib/api", () => ({
  api: {
    get: (...args: unknown[]) => mockApiGet(...args),
    put: vi.fn(),
    patch: vi.fn(),
    post: vi.fn(),
    delete: vi.fn(),
  },
}));

let queryClient: QueryClient;

function wrapper({ children }: { children: React.ReactNode }) {
  return createElement(QueryClientProvider, { client: queryClient }, children);
}

const payload = (page: number) => ({
  data: [{ id: `o${page}`, name: `Org ${page}` }],
  meta: { current_page: page, total_pages: 3, total_count: 3, per_page: 1 },
});

describe("useUserOrganizationsPage", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  });

  it("requests the page and per_page params and returns data with meta", async () => {
    mockApiGet.mockResolvedValue(payload(2));

    const { result } = renderHook(() => useUserOrganizationsPage({ page: 2, perPage: 10 }), { wrapper });

    await waitFor(() => expect(result.current.isSuccess).toBe(true));
    expect(mockApiGet).toHaveBeenCalledWith("/users/me/organizations?page=2&per_page=10");
    expect(result.current.data?.meta.total_count).toBe(3);
    expect(result.current.data?.data[0].name).toBe("Org 2");
  });

  it("keeps the previous page's rows while the next page loads", async () => {
    mockApiGet.mockResolvedValueOnce(payload(1));
    const { result, rerender } = renderHook(
      ({ page }) => useUserOrganizationsPage({ page, perPage: 1 }),
      { wrapper, initialProps: { page: 1 } },
    );
    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    mockApiGet.mockReturnValueOnce(new Promise(() => {}));
    rerender({ page: 2 });

    expect(result.current.isPlaceholderData).toBe(true);
    expect(result.current.data?.data[0].name).toBe("Org 1");
  });
});
