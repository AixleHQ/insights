import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@testing-library/react";
import { BrowserRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { MemberRole } from "@/contexts/OrgContext";
import { DataRetentionSettings } from "./Settings";

const makeLogs = () => [
  {
    id: "1",
    jobRunAt: "2026-10-09T22:00:04Z",
    retentionPolicyType: "Org",
    retentionDaysApplied: 90,
    recordsDeleted: 8,
    status: "success",
  },
];

const makeOrgMock = (role: MemberRole) => ({
  currentOrg: { id: "org-1", name: "Acme", slug: "acme" },
  isLoading: false,
  hasRole: (r: string | string[]) => {
    const roles = Array.isArray(r) ? r : [r];
    return roles.includes(role);
  },
});

let orgMock = makeOrgMock("owner");
let logs = makeLogs();

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => orgMock,
}));

vi.mock("@/hooks/useApi", () => ({
  useRetentionPolicy: () => ({
    data: { toolEventsRetention: "90_days", rawEventTtl: "24_hours" },
    isLoading: false,
  }),
  useUpdateRetentionPolicy: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useRetentionPreview: () => ({
    data: { cutoffDate: "2026-07-16T00:00:00Z", estimatedRecords: 688 },
    isLoading: false,
  }),
  useRetentionLogs: () => ({
    data: { data: logs, meta: { total_pages: 1, current_page: 1, total_count: logs.length } },
    isLoading: false,
  }),
  useCurrentUser: () => ({ data: { globalAdmin: false, super_admin: false } }),
}));

function renderDataRetentionSettings() {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={queryClient}>
      <BrowserRouter>
        <DataRetentionSettings />
      </BrowserRouter>
    </QueryClientProvider>
  );
}

describe("DataRetentionSettings", () => {
  beforeEach(() => {
    orgMock = makeOrgMock("owner");
    logs = makeLogs();
  });

  it("shows retention editors on the page and no Edit Policy link", () => {
    renderDataRetentionSettings();
    expect(screen.getByText("Raw Event TTL")).toBeInTheDocument();
    expect(screen.queryByRole("link", { name: /edit policy/i })).not.toBeInTheDocument();
  });

  it("does not show Export CSV button in Active Policy card", () => {
    renderDataRetentionSettings();
    expect(screen.queryByRole("button", { name: /export csv/i })).not.toBeInTheDocument();
  });

  it("does not show Organization / Unified Timeline tabs (retention unified timeline is not implemented)", () => {
    renderDataRetentionSettings();
    expect(screen.queryByRole("tab", { name: /^organization$/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("tab", { name: /unified timeline/i })).not.toBeInTheDocument();
    expect(screen.queryByText(/cross-org retention timeline/i)).not.toBeInTheDocument();
  });

  it("shows access-restricted empty state for non-owners", () => {
    orgMock = makeOrgMock("member");
    renderDataRetentionSettings();
    expect(screen.getByText(/access restricted/i)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /export csv/i })).not.toBeInTheDocument();
  });
});
