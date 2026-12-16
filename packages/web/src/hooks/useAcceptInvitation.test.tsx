import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { createElement } from "react";
import { useAcceptInvitation } from "./useApi";

const mockApiPost = vi.fn();

vi.mock("@/lib/api", () => ({
  api: {
    get: vi.fn(),
    put: vi.fn(),
    patch: vi.fn(),
    post: (...args: unknown[]) => mockApiPost(...args),
    delete: vi.fn(),
  },
}));

let queryClient: QueryClient;

function wrapper({ children }: { children: React.ReactNode }) {
  return createElement(QueryClientProvider, { client: queryClient }, children);
}

describe("useAcceptInvitation", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    queryClient = new QueryClient({
      defaultOptions: { queries: { retry: false, gcTime: 0 } },
    });
  });

  it("invalidates the pending-invitations check and the token query on success (AIX-778)", async () => {
    mockApiPost.mockResolvedValue({ message: "ok", data: {} });
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");

    const { result } = renderHook(() => useAcceptInvitation(), { wrapper });
    result.current.mutate("tok123");

    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    const keys = invalidateSpy.mock.calls.map((call) => call[0]?.queryKey);
    expect(keys).toContainEqual(["invitations", "check"]);
    expect(keys).toContainEqual(["invitations", "tok123"]);
  });
});
