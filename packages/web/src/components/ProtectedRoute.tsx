import { type ReactNode } from "react";
import { Navigate, useLocation } from "react-router-dom";
import { useAuth } from "../contexts/AuthContext";
import { useOrg } from "../contexts/OrgContext";
import { AppRoutes } from "@/lib/routes";

/**
 * Builds a login redirect that survives the round-trip: Login.tsx only reads the `?redirect=`
 * query string (not router state), so an invite link opened while logged out must carry its
 * destination that way or it's lost after auth (AIX-616).
 */
function loginRedirectTo(location: { pathname: string; search: string }): string {
  return `${AppRoutes.login}?redirect=${encodeURIComponent(location.pathname + location.search)}`;
}

interface ProtectedRouteProps {
  children: ReactNode;
  requireOrg?: boolean;
  requireRoles?: string[];
  fallback?: ReactNode;
  /** If true, skip the org check and onboarding redirect */
  allowNoOrg?: boolean;
}

export function ProtectedRoute({
  children,
  requireOrg = false,
  requireRoles,
  fallback,
  allowNoOrg = false,
}: ProtectedRouteProps) {
  const location = useLocation();
  const { isAuthenticated, isLoading: authLoading } = useAuth();
  const { currentOrg, organizations, hasInactiveOrganizations, hasRole, isLoading: orgLoading, isInitialized: orgInitialized } = useOrg();

  // Show loading state - wait for auth AND org context to be initialized
  if (authLoading || (isAuthenticated && (!orgInitialized || orgLoading))) {
    if (fallback) {
      return <>{fallback}</>;
    }
    return (
      <div className="flex items-center justify-center min-h-screen">
        <div className="animate-spin rounded-full h-8 w-8 border-b-2 border-foreground" />
      </div>
    );
  }

  // Redirect to login if not authenticated
  if (!isAuthenticated) {
    return <Navigate to={loginRedirectTo(location)} replace />;
  }

  // Redirect inactive-only users to the dedicated page (before onboarding).
  // Escape hatch: invitation accept must stay reachable so they can join an active org.
  // Onboarding remains blocked — create-org lives on /no-active-organization.
  const isInvitationPath = location.pathname.startsWith("/invitations/");
  if (
    orgInitialized &&
    organizations.length === 0 &&
    hasInactiveOrganizations &&
    location.pathname !== AppRoutes.noActiveOrganization &&
    !isInvitationPath
  ) {
    return <Navigate to={AppRoutes.noActiveOrganization} replace />;
  }

  // Redirect truly new users (no memberships at all) when org is required.
  if (!allowNoOrg && orgInitialized && organizations.length === 0 &&
      location.pathname !== AppRoutes.onboarding) {
    return <Navigate to={AppRoutes.onboarding} state={{ from: location }} replace />;
  }

  // Check if organization is required
  if (requireOrg && !currentOrg) {
    return <Navigate to={AppRoutes.onboarding} state={{ from: location }} replace />;
  }

  // Check role requirements
  if (requireRoles && requireRoles.length > 0) {
    if (!hasRole(requireRoles)) {
      return (
        <div className="flex flex-col items-center justify-center min-h-screen">
          <h1 className="type-h2 text-foreground mb-2">Access Denied</h1>
          <p className="text-muted-foreground">
            You don't have permission to access this page.
          </p>
        </div>
      );
    }
  }

  return <>{children}</>;
}

// Convenience wrapper for routes that require organization context
export function OrgRoute({ children, ...props }: Omit<ProtectedRouteProps, "requireOrg">) {
  return (
    <ProtectedRoute requireOrg {...props}>
      {children}
    </ProtectedRoute>
  );
}

