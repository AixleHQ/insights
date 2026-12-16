import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import { BrowserRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { GeneralSettings } from "./Settings";

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Acme", slug: "acme" },
    isLoading: false,
    hasRole: () => false,
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useOrganization: () => ({ data: { name: "Acme", slug: "acme", description: "" }, isLoading: false }),
  useOrganizationSettings: () => ({ data: { data: [] }, isLoading: false }),
  useUpdateOrganization: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useUpdateOrganizationSetting: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useDeleteOrganizationSetting: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

function renderGeneralSettings() {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <GeneralSettings />
      </BrowserRouter>
    </QueryClientProvider>
  );
}

describe("GeneralSettings layout", () => {
  it("renders CardDescription inside Organization Details card", () => {
    renderGeneralSettings();
    expect(screen.getByText("Your organization's name and identity settings.")).toBeInTheDocument();
  });

  it("renders Save Changes buttons in both card headers", () => {
    renderGeneralSettings();
    expect(screen.getAllByRole("button", { name: /save changes/i })).toHaveLength(2);
  });
});
