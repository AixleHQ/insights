import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import userEvent from "@testing-library/user-event";
import { GeneralSettings } from "./Settings";

const mockMutateAsync = vi.fn();
const mockSetCurrentOrg = vi.fn();
const mockRefreshOrganizations = vi.fn().mockResolvedValue(undefined);
let mockHasRole = vi.fn().mockReturnValue(true);

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Org One", slug: "org-one", timezone: "UTC" },
    hasRole: mockHasRole,
    setCurrentOrg: mockSetCurrentOrg,
    refreshOrganizations: mockRefreshOrganizations,
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useOrganization: () => ({
    data: { id: "org-1", name: "Org One", slug: "org-one", timezone: "UTC" },
    isLoading: false,
  }),
  useOrganizationSettings: () => ({
    data: { data: [] },
    isLoading: false,
  }),
  useUpdateOrganization: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useUpdateOrganizationSetting: () => ({ mutateAsync: mockMutateAsync, isPending: false }),
  useDeleteOrganizationSetting: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

describe("GeneralSettings dashboard timezone", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockHasRole = vi.fn().mockReturnValue(true);
    mockMutateAsync.mockResolvedValue(undefined);
  });

  it("lets an owner save a curated timezone via PUT settings/timezone", async () => {
    const user = userEvent.setup();
    render(<GeneralSettings />);

    await user.click(screen.getByLabelText("Organization default timezone"));
    await user.click(screen.getByRole("option", { name: "America/New_York" }));

    await vi.waitFor(() => {
      expect(mockMutateAsync).toHaveBeenCalledWith({
        orgId: "org-1",
        key: "timezone",
        value: "America/New_York",
      });
    });
    expect(mockSetCurrentOrg).toHaveBeenCalled();
    expect(mockRefreshOrganizations).toHaveBeenCalled();
  });

  it("disables the timezone select for non-owners", () => {
    mockHasRole = vi.fn().mockReturnValue(false);
    render(<GeneralSettings />);

    expect(screen.getByLabelText("Organization default timezone")).toBeDisabled();
  });
});
