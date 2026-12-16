import {
  createContext,
  useContext,
  useState,
  useEffect,
  useCallback,
  type ReactNode,
} from "react";
import { useAuth } from "./AuthContext";
import { useImpersonation } from "./ImpersonationContext";
import { setCurrentOrganizationId, getAuthToken, api } from "../lib/api";
import { DEFAULT_DASHBOARD_TIMEZONE, resolveDashboardTimezone, setDashboardTimezone } from "../lib/display-timezone";

export type MemberRole = "owner" | "member" | "viewer";

// Organization type matching the Rails API response
export interface Organization {
  id: string;
  name: string;
  slug: string;
  description?: string;
  is_active: boolean;
  user_role?: MemberRole;
  /** Null/undefined until the user has acknowledged the "You're connected" / Link AI tools screen for this membership. */
  welcomed_at?: string | null;
  timezone?: string;
}

// Organization membership derived from API response
export interface OrganizationMembership {
  organization: Organization;
  role: MemberRole;
}

interface OrgState {
  currentOrg: Organization | null;
  organizations: Organization[];
  memberships: OrganizationMembership[];
  hasInactiveOrganizations: boolean;
  isLoading: boolean;
  isInitialized: boolean;
  error: Error | null;
}

interface OrgContextValue extends OrgState {
  setCurrentOrg: (org: Organization | null) => void;
  refreshOrganizations: (orgId?: string) => Promise<void>;
  hasRole: (role: string | string[]) => boolean;
  currentMembership: OrganizationMembership | null;
  currentRole: MemberRole | null;
  /** First organization whose membership hasn't been welcomed yet, or null if none. Viewer memberships are skipped — viewers are never tracked, so the init step is irrelevant to them. */
  pendingWelcomeOrg: Organization | null;
  /** Ids of unwelcomed organizations where the user is a viewer; acknowledged silently, without a welcome screen. */
  pendingViewerWelcomeOrgIds: string[];
  /** Marks the given organization's membership as welcomed so it stops showing the welcome screen. */
  acknowledgeWelcome: (orgId: string) => Promise<void>;
  /**
   * Marks every currently-unwelcomed membership as welcomed in one action. A user can end up
   * with several unwelcomed memberships at once (e.g. domain auto-join matching more than one
   * organization, or a backlog of never-acknowledged memberships) — this collapses them into a
   * single "You're connected" screen instead of the welcome gate cascading once per org.
   */
  acknowledgeAllPendingWelcomes: () => Promise<void>;
}

const OrgContext = createContext<OrgContextValue | null>(null);

export const ORG_STORAGE_KEY = "db90_current_org_id";

interface OrgProviderProps {
  children: ReactNode;
  apiBaseUrl?: string;
}

export function OrgProvider({ children, apiBaseUrl = "/api/v1" }: OrgProviderProps) {
  const { isAuthenticated, isLoading: authLoading } = useAuth();
  const { isImpersonating } = useImpersonation();

  const [state, setState] = useState<OrgState>({
    currentOrg: null,
    organizations: [],
    memberships: [],
    hasInactiveOrganizations: false,
    isLoading: false,
    isInitialized: false,
    error: null,
  });

  // Fetch organizations when authenticated
  const refreshOrganizations = useCallback(async (orgId?: string) => {
    if (!isAuthenticated) {
      setState((prev) => ({
        ...prev,
        currentOrg: null,
        organizations: [],
        memberships: [],
        hasInactiveOrganizations: false,
      }));
      return;
    }

    setState((prev) => ({ ...prev, isLoading: true, isInitialized: false, error: null }));

    try {
      const token = await getAuthToken();
      const headers = {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      };

      // Fetch orgs and user settings in parallel
      const [response, userResponse] = await Promise.all([
        fetch(`${apiBaseUrl}/users/me/organizations`, { headers }),
        fetch(`${apiBaseUrl}/users/me`, { headers }).catch(() => null),
      ]);

      if (!response.ok) {
        throw new Error(`Failed to fetch organizations: ${response.status}`);
      }

      const data = await response.json();
      // API returns { data: Organization[], meta: { ..., has_inactive_organizations: boolean } }
      // Each organization includes userRole and isActive fields (camelCase from Alba serializer)
      const rawOrgs: Record<string, unknown>[] = data.data ?? [];
      const hasInactiveOrganizations: boolean =
        (data.meta?.has_inactive_organizations as boolean) ?? false;
      const organizations: Organization[] = rawOrgs
        .filter((org) => org.isActive !== false)
        .map((org) => ({
          id: org.id as string,
          name: org.name as string,
          slug: org.slug as string,
          description: org.description as string | undefined,
          is_active: org.isActive as boolean,
          user_role: (org.userRole as MemberRole) || "member",
          welcomed_at: (org.welcomedAt as string | null | undefined) ?? null,
          timezone: resolveDashboardTimezone(
            typeof org.timezone === "string" ? org.timezone : undefined,
          ),
        }));
      const memberships: OrganizationMembership[] = organizations.map((org) => ({
        organization: org,
        role: org.user_role || "member",
      }));

      // Read default_org_id from user settings (non-fatal if unavailable)
      let defaultOrgId: string | null = null;
      if (userResponse?.ok) {
        const userData = await userResponse.json();
        defaultOrgId = (userData.data?.settings?.default_org_id as string) ?? null;
      }

      // Select org: last used (localStorage) > default_org_id preference > first org
      // localStorage represents the user's explicit selection and takes highest priority.
      // default_org_id is only used as a fallback when the user has never switched orgs.
      if (orgId) {
        localStorage.setItem(ORG_STORAGE_KEY, orgId);
      }
      const storedOrgId = localStorage.getItem(ORG_STORAGE_KEY);

      let currentOrg: Organization | null = null;

      if (storedOrgId) {
        currentOrg = organizations.find((o) => o.id === storedOrgId) || null;
      }

      if (!currentOrg && defaultOrgId) {
        currentOrg = organizations.find((o) => o.id === defaultOrgId) || null;
      }

      if (!currentOrg && organizations.length > 0) {
        if (storedOrgId) {
          // Avoid leaking org UUIDs in production logs
          if (import.meta.env.DEV) {
            console.warn(`[OrgContext] Stored org ${storedOrgId} not found in membership list, switching to first org`);
          } else {
            console.warn("[OrgContext] Stored org not found in membership list, switching to first org");
          }
        }
        currentOrg = organizations[0];
      }

      // Keep localStorage in sync; clear stale ids when no active org remains
      // (e.g. sole org deactivated, or stored id was inactive and filtered out).
      if (currentOrg) {
        if (currentOrg.id !== storedOrgId) {
          localStorage.setItem(ORG_STORAGE_KEY, currentOrg.id);
        }
      } else if (storedOrgId) {
        localStorage.removeItem(ORG_STORAGE_KEY);
      }

      // Update the global API client state for X-Organization-ID header
      setCurrentOrganizationId(currentOrg?.id || null);
      setDashboardTimezone(resolveDashboardTimezone(currentOrg?.timezone));

      setState({
        currentOrg,
        organizations,
        memberships,
        hasInactiveOrganizations,
        isLoading: false,
        isInitialized: true,
        error: null,
      });
    } catch (error) {
      setState((prev) => ({
        ...prev,
        isLoading: false,
        isInitialized: true,
        error: error instanceof Error ? error : new Error("Failed to fetch organizations"),
      }));
    }
  }, [isAuthenticated, apiBaseUrl]);

  // Fetch organizations when auth state changes or impersonation toggles
  useEffect(() => {
    if (authLoading) {
      return;
    }

    if (isAuthenticated) {
      refreshOrganizations();
    } else {
      setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE);
      setState({
        currentOrg: null,
        organizations: [],
        memberships: [],
        hasInactiveOrganizations: false,
        isLoading: false,
        isInitialized: true,
        error: null,
      });
    }
    // isImpersonating toggles when impersonation starts/stops — re-fetch orgs as the right user
  }, [authLoading, isAuthenticated, isImpersonating, refreshOrganizations]);

  // Set current organization
  const setCurrentOrg = useCallback((org: Organization | null) => {
    setState((prev) => ({ ...prev, currentOrg: org }));
    // Update the global API client state for X-Organization-ID header
    setCurrentOrganizationId(org?.id || null);
    setDashboardTimezone(resolveDashboardTimezone(org?.timezone));
    if (org) {
      localStorage.setItem(ORG_STORAGE_KEY, org.id);
    } else {
      localStorage.removeItem(ORG_STORAGE_KEY);
    }
  }, []);

  // Mark a membership as welcomed so the welcome screen stops showing for it
  const acknowledgeWelcome = useCallback(async (orgId: string) => {
    const response = await api.patch<{ data: { welcomedAt?: string | null } } | undefined>(
      `/users/me/organizations/${orgId}/welcome`
    );
    const welcomedAt = response?.data?.welcomedAt ?? new Date().toISOString();
    setState((prev) => ({
      ...prev,
      organizations: prev.organizations.map((org) =>
        org.id === orgId ? { ...org, welcomed_at: welcomedAt } : org
      ),
    }));
  }, []);

  const acknowledgeAllPendingWelcomes = useCallback(async () => {
    const response = await api.patch<{ data: { welcomedAt?: string | null } } | undefined>(
      "/users/me/organizations/welcome"
    );
    const welcomedAt = response?.data?.welcomedAt ?? new Date().toISOString();
    setState((prev) => {
      const memberOrgIds = new Set(prev.memberships.map((m) => m.organization.id));
      return {
        ...prev,
        organizations: prev.organizations.map((org) =>
          !org.welcomed_at && memberOrgIds.has(org.id) ? { ...org, welcomed_at: welcomedAt } : org
        ),
      };
    });
  }, []);

  const memberOrgIds = new Set(state.memberships.map((m) => m.organization.id));
  // Role of each membership in its own org (not currentRole: the pending org can differ from the current one)
  const viewerOrgIds = new Set(
    state.memberships.filter((m) => m.role === "viewer").map((m) => m.organization.id)
  );
  const pendingWelcomeOrg =
    state.organizations.find(
      (org) => memberOrgIds.has(org.id) && !org.welcomed_at && !viewerOrgIds.has(org.id)
    ) || null;
  const pendingViewerWelcomeOrgIds = state.organizations
    .filter((org) => viewerOrgIds.has(org.id) && !org.welcomed_at)
    .map((org) => org.id);

  // Get current membership
  const currentMembership = state.currentOrg
    ? state.memberships.find((m) => m.organization.id === state.currentOrg?.id) || null
    : null;

  // Check if user has required role(s) in current org
  const hasRole = useCallback(
    (role: string | string[]): boolean => {
      if (!currentMembership) return false;
      const roles = Array.isArray(role) ? role : [role];
      return roles.includes(currentMembership.role);
    },
    [currentMembership]
  );

  // Get current role directly
  const currentRole = currentMembership?.role || null;

  const value: OrgContextValue = {
    ...state,
    setCurrentOrg,
    refreshOrganizations,
    hasRole,
    currentMembership,
    currentRole,
    pendingWelcomeOrg,
    pendingViewerWelcomeOrgIds,
    acknowledgeWelcome,
    acknowledgeAllPendingWelcomes,
  };

  return <OrgContext.Provider value={value}>{children}</OrgContext.Provider>;
}

// eslint-disable-next-line react-refresh/only-export-components
export function useOrg(): OrgContextValue {
  const context = useContext(OrgContext);
  if (!context) {
    throw new Error("useOrg must be used within an OrgProvider");
  }
  return context;
}

// Hook for requiring an organization to be selected
// eslint-disable-next-line react-refresh/only-export-components
export function useRequireOrg(): OrgContextValue & { isReady: boolean } {
  const org = useOrg();
  return {
    ...org,
    isReady: !org.isLoading && org.currentOrg !== null,
  };
}

// Hook for requiring specific roles
// eslint-disable-next-line react-refresh/only-export-components
export function useRequireRole(
  requiredRoles: string | string[]
): OrgContextValue & { hasAccess: boolean } {
  const org = useOrg();
  return {
    ...org,
    hasAccess: org.hasRole(requiredRoles),
  };
}