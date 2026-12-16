import { describe, it, expect, vi, beforeAll } from "vitest";
import { render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { BrowserRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { ModelPricingSettings } from "./ModelPricingSettings";

beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

const mockModels = [{ name: "gpt-4o", input_per_mtok: 2.5, output_per_mtok: 10.0 }];
const mockTools = [{ name: "cursor", input_per_mtok: 2.0, output_per_mtok: 8.0 }];

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1" },
    hasRole: () => true,
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useModelPricing: () => ({
    data: { models: mockModels, tools: mockTools },
    isLoading: false,
  }),
  useModelPricingOverrides: () => ({ data: { data: [] }, isLoading: false }),
  useCreateModelPricingOverride: () => ({ mutate: vi.fn(), isPending: false }),
  useUpdateModelPricingOverride: () => ({ mutate: vi.fn(), isPending: false }),
  useDeleteModelPricingOverride: () => ({ mutate: vi.fn(), isPending: false }),
}));

function renderModelPricingSettings() {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <ModelPricingSettings />
      </BrowserRouter>
    </QueryClientProvider>
  );
}

describe("ModelPricingSettings", () => {
  it("renders Model and Tool tab triggers", () => {
    renderModelPricingSettings();
    expect(screen.getByRole("tab", { name: /^model$/i })).toBeInTheDocument();
    expect(screen.getByRole("tab", { name: /^tool$/i })).toBeInTheDocument();
  });

  it("shows model pricing data in the default Model tab", () => {
    renderModelPricingSettings();
    expect(screen.getByText("gpt-4o")).toBeInTheDocument();
  });

  it("shows tool pricing data after switching to Tool tab", async () => {
    const user = userEvent.setup();
    renderModelPricingSettings();
    await user.click(screen.getByRole("tab", { name: /^tool$/i }));
    expect(screen.getByText("cursor")).toBeInTheDocument();
  });

  it("keeps Pricing Overrides section below the tabs card", () => {
    renderModelPricingSettings();
    expect(screen.getByText("Pricing Overrides")).toBeInTheDocument();
  });
});
