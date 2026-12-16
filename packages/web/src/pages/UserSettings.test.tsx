import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent } from "@testing-library/react";
import { MemoryRouter, Routes, Route } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { UserSettings } from "./UserSettings";

const myToolAccountsState = vi.hoisted<{ value: unknown[] }>(() => ({ value: [] }));

vi.mock("@/contexts/AuthContext", () => ({
  useAuth: () => ({
    profile: { name: "Test User", email: "test@example.com" },
  }),
}));

vi.mock("@/contexts/ImpersonationContext", () => ({
  useImpersonation: () => ({ isImpersonating: false }),
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "test-org-id", name: "Test Org", slug: "test-org" },
    memberships: [
      { organization: { id: "test-org-id", name: "Test Org", slug: "test-org" }, role: "owner" },
    ],
    currentRole: "owner",
    hasRole: (role: string | string[]) => {
      const roles = Array.isArray(role) ? role : [role];
      return roles.includes("owner");
    },
    isLoading: false,
  }),
}));

vi.mock("@/contexts/ThemeContext", () => ({
  useTheme: () => ({
    theme: "system",
    resolvedTheme: "dark",
    setTheme: vi.fn(),
  }),
}));

vi.mock("@/hooks/useApi", () => {
  const mockUser = {
    id: "u1",
    email: "test@example.com",
    name: "Test User",
    avatarUrl: null as string | null,
    role: "member" as const,
    super_admin: false,
    settings: {} as Record<string, string>,
    created_at: "2024-01-01T00:00:00Z",
    updated_at: "2024-01-01T00:00:00Z",
    lastSignInAt: "2024-06-01T10:00:00Z",
  };

  const mockOrgs = [
    {
      id: "test-org-id",
      name: "Test Org",
      slug: "test-org",
      logo_url: null,
      is_active: true,
      created_at: "2024-01-01T00:00:00Z",
      updated_at: "2024-01-01T00:00:00Z",
    },
  ];

  return {
  useMyToolAccounts: () => ({
    data: myToolAccountsState.value,
    isLoading: false,
    isError: false,
  }),
  useMyToolStatus: () => ({ data: [], isPending: false, isError: false }),
  useProjects: () => ({ data: [] }),
  useRevealProjectOtelToken: () => ({
    mutateAsync: vi.fn(),
    reset: vi.fn(),
    isPending: false,
  }),
  useMcpIngestExchange: () => ({
    mutateAsync: vi.fn(),
    isPending: false,
    isError: false,
    error: null,
  }),
  useToolAccounts: () => ({ data: [], isLoading: false }),
  useCreateToolAccount: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useDeleteToolAccount: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useUpdateToolAccount: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useRegenerateIngestToken: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useOrganizationMembers: () => ({
    data: [
      {
        id: "member-m1",
        user_id: "u1",
        organization_id: "test-org-id",
        role: "member" as const,
        user: mockUser,
        created_at: "2024-01-01T00:00:00Z",
        updated_at: "2024-01-01T00:00:00Z",
      },
    ],
  }),
  useMember: () => ({
    data: {
      id: "member-m1",
      user_id: "u1",
      organization_id: "test-org-id",
      role: "member" as const,
      user: mockUser,
      created_at: "2024-01-01T00:00:00Z",
      updated_at: "2024-01-01T00:00:00Z",
    },
    isLoading: false,
  }),
  useMemberStats: () => ({
    data: {
      total_events: 0,
      total_cost: 0,
      events_today: 0,
      events_this_week: 0,
      events_this_month: 0,
      most_used_tool: null,
      tokens: { total_in: 0, total_out: 0, total: 0 },
      tool_breakdown: [],
      model_breakdown: [],
      daily_activity: [],
      projects: [],
      organizations: [],
      tool_accounts: [],
    },
  }),
  useMemberHeatmap: () => ({ data: [] }),
  useMemberEvents: () => ({
    data: { data: [] },
    isLoading: false,
  }),
  useProject: () => ({ data: null, isLoading: false }),
  useEvents: () => ({
    data: { data: [], meta: { current_page: 1, total_pages: 0, total_count: 0, per_page: 10 } },
    isLoading: false,
  }),
  useEvent: () => ({ data: null, isLoading: false }),
  usePromptInsights: () => ({
    data: { score: 0, dimensions: { structure: 0, context: 0, specificity: 0 }, callouts: [] },
    isLoading: false,
    isError: false,
  }),
  useCurrentUser: () => ({ data: { ...mockUser, settings: {} } }),
  useUpdateCurrentUser: () => ({ mutate: vi.fn(), isPending: false }),
  useUploadAvatar: () => ({ mutate: vi.fn(), isPending: false }),
  useDeleteAvatar: () => ({ mutate: vi.fn(), isPending: false }),
  useUserOrganizations: () => ({ data: mockOrgs, isLoading: false }),
  useUpdateUserSetting: () => ({ mutate: vi.fn(), isPending: false }),
  useRetentionPolicy: () => ({
    data: {
      toolEventsRetention: "90_days",
      costThresholdCents: 10000,
      tokenThreshold: 500000,
    },
    isLoading: false,
  }),
  useDownloadPersonalExport: () => ({
    download: vi.fn(),
    isDownloading: false,
    error: null,
  }),
  };
});

function renderAtPath(path: string) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return render(
    <QueryClientProvider client={queryClient}>
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route path="/profile/*" element={<UserSettings />} />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>
  );
}

describe("UserSettings", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    myToolAccountsState.value = [];
  });

  describe("Header", () => {
    it("renders the page heading", () => {
      renderAtPath("/profile");
      expect(screen.getByRole("heading", { name: "My Profile" })).toBeInTheDocument();
    });
  });

  describe("Personal export (FLOW-60)", () => {
    it.each(["/profile", "/profile/preferences", "/profile/security", "/profile/tools"])(
      "renders no export control at %s",
      (path) => {
        renderAtPath(path);
        expect(screen.queryByText(/export my data|export/i)).not.toBeInTheDocument();
      }
    );
  });

  describe("Sidebar navigation", () => {
    it("renders all 4 nav links", () => {
      renderAtPath("/profile");

      expect(screen.getByRole("link", { name: /profile/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /preferences/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /security/i })).toBeInTheDocument();
      expect(screen.getByRole("link", { name: /tools/i })).toBeInTheDocument();
    });

    it("marks Profile as active on the index route", () => {
      renderAtPath("/profile");

      expect(screen.getByRole("link", { name: /profile/i }).className).toMatch(/text-primary/);
    });

    it("marks Preferences as active on /profile/settings", () => {
      renderAtPath("/profile/settings");

      expect(screen.getByRole("link", { name: /preferences/i }).className).toMatch(/text-primary/);
    });

    it("marks Security as active on /profile/settings/security", () => {
      renderAtPath("/profile/settings/security");

      expect(screen.getByRole("link", { name: /security/i }).className).toMatch(/text-primary/);
    });

    it("marks Tools as active on /profile/tools", () => {
      renderAtPath("/profile/tools");

      expect(screen.getByRole("link", { name: /tools/i }).className).toMatch(/text-primary/);
    });
  });

  describe("Section content", () => {
    it("renders profile info on the index route", () => {
      renderAtPath("/profile");

      expect(screen.getByText("Test User")).toBeInTheDocument();
      expect(screen.getByText("test@example.com")).toBeInTheDocument();
    });

    it("renders Preferences section at /profile/settings", () => {
      renderAtPath("/profile/settings");

      expect(screen.getByText("Customize your experience in Aixle Insights.")).toBeInTheDocument();
      expect(screen.getByLabelText("Theme")).toBeInTheDocument();
      expect(screen.getByLabelText("Default Organization")).toBeInTheDocument();
    });

    describe("SecuritySection", () => {
      it("renders the email address", () => {
        renderAtPath("/profile/settings/security");

        expect(screen.getByText("test@example.com")).toBeInTheDocument();
      });

      it("renders the last sign-in timestamp", () => {
        renderAtPath("/profile/settings/security");

        expect(screen.queryByText("No sign-in recorded")).not.toBeInTheDocument();
        expect(screen.getByText("Last sign-in").closest("div")).not.toBeEmptyDOMElement();
      });

      it("renders the identity provider informational text", () => {
        renderAtPath("/profile/settings/security");

        expect(screen.getByText(/identity provider/i)).toBeInTheDocument();
      });
    });

    it("renders Tools section at /profile/tools", () => {
      renderAtPath("/profile/tools");

      expect(screen.getByText(/connect your tools/i)).toBeInTheDocument();
      expect(screen.getAllByText(/npx -y @aixle\/insights init .*--host .* --keycloak-url .*\/realms\//).length).toBeGreaterThanOrEqual(1);
      expect(screen.getByRole("tab", { name: /available/i })).toBeInTheDocument();
    });

    it("lists ingest token rows under Advanced when my tool accounts are present", async () => {
      myToolAccountsState.value = [
        {
          id: "acc-1",
          toolName: "claude_code",
          displayName: "Claude Code",
          isActive: true,
          createdAt: "2025-01-01T00:00:00.000Z",
          updatedAt: "2025-01-02T00:00:00.000Z",
          lastUsedAt: "2025-01-10T12:00:00.000Z",
        },
      ];

      renderAtPath("/profile/tools");
      fireEvent.click(screen.getByText(/advanced: ingest tokens/i));

      expect(await screen.findByRole("table")).toHaveTextContent("Claude Code");
      expect(screen.getByRole("button", { name: /rotate/i })).toBeInTheDocument();
    });

    it("does not render ToolAccounts back button when embedded", () => {
      renderAtPath("/profile/tools");

      expect(screen.queryByRole("link", { name: /back to settings/i })).not.toBeInTheDocument();
    });
  });
});
