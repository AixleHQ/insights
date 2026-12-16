import { useEffect, useRef } from "react";
import { useNavigate, useSearchParams } from "react-router-dom";
import { Loader2 } from "lucide-react";
import { AppRoutes, isAdminPath, isSafeRedirectPath } from "@/lib/routes";
import { useAuth } from "@/contexts/AuthContext";
import { AuthLayout } from "@/components/AuthLayout";

/**
 * Legacy `/login/email` entry (old bookmarks and links). Email/password now lives on the
 * Keycloak-hosted login page, so this forwards there, keeping a safe `?redirect=` target.
 */
export function LoginEmail() {
  const navigate = useNavigate();
  const [searchParams] = useSearchParams();
  const rawRedirectTarget = searchParams.get("redirect");
  const redirectTarget = isSafeRedirectPath(rawRedirectTarget) ? rawRedirectTarget : null;
  const { isAuthenticated, isLoading, error, loginWithEmail } = useAuth();
  // Guard against StrictMode double-invoking the effect (two redirects).
  const startedRef = useRef(false);

  useEffect(() => {
    if (isLoading) return;
    // The redirect failed to start (e.g. OIDC metadata fetch): do not spin forever.
    if (error && startedRef.current) {
      navigate(AppRoutes.login, { replace: true });
      return;
    }
    if (isAuthenticated) {
      if (redirectTarget && isAdminPath(redirectTarget)) {
        window.location.assign(redirectTarget);
        return;
      }
      navigate(redirectTarget || AppRoutes.dashboard, { replace: true });
      return;
    }
    if (startedRef.current) return;
    startedRef.current = true;
    void loginWithEmail(redirectTarget ?? undefined);
  }, [isLoading, isAuthenticated, error, loginWithEmail, navigate, redirectTarget]);

  return (
    <AuthLayout>
      <Loader2 className="size-8 animate-spin text-muted-foreground" />
    </AuthLayout>
  );
}
