import { useEffect, useState } from "react";
import { Navigate, useSearchParams } from "react-router-dom";
import { Loader2, ShieldCheck } from "lucide-react";
import { useAuth } from "@/contexts/AuthContext";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { AppRoutes } from "@/lib/routes";
import { config } from "@/lib/config";
import { silentRenew } from "@/lib/auth";

const DOTS = Array.from({ length: 22 }, (_, i) => ({
  id: i,
  top: `${Math.floor((i * 37 + 11) % 95)}%`,
  left: `${Math.floor((i * 53 + 7) % 95)}%`,
  delay: `${((i * 0.47) % 4).toFixed(2)}s`,
  duration: `${(3 + (i * 0.31) % 4).toFixed(2)}s`,
  size: i % 3 === 0 ? 3 : 2,
}));

function deviceReturnPath(userCode: string): string {
  return `${AppRoutes.device}${userCode ? `?user_code=${encodeURIComponent(userCode)}` : ""}`;
}

export function DeviceActivation() {
  const { isAuthenticated, isLoading, loginWithEmail } = useAuth();
  const [searchParams] = useSearchParams();
  const userCodeFromUrl = searchParams.get("user_code") ?? "";
  const [userCode, setUserCode] = useState(userCodeFromUrl);
  const errorParam = searchParams.get("error");
  const [showError, setShowError] = useState(errorParam === "invalid_code");
  // Authorize Device needs a Keycloak browser SSO cookie. Prove it with silentRenew
  // before showing UI (email and Google logins both set one).
  const [ssoProven, setSsoProven] = useState(false);
  const keycloakSsoReady = isAuthenticated && ssoProven;

  const keycloakDeviceUrl = `${config.keycloakUrl}/realms/${config.keycloakRealm}/device`;

  useEffect(() => {
    if (isLoading || !isAuthenticated) {
      return;
    }

    let cancelled = false;
    const returnTo = deviceReturnPath(userCodeFromUrl);

    silentRenew()
      .then((user) => {
        if (cancelled) return;
        if (user?.access_token) {
          setSsoProven(true);
          return;
        }
        // Expired SSO — re-establish it on the Keycloak page (offers Google and email).
        return loginWithEmail(returnTo);
      })
      .catch(() => {
        if (cancelled) return;
        return loginWithEmail(returnTo);
      });

    return () => {
      cancelled = true;
    };
  }, [isLoading, isAuthenticated, loginWithEmail, userCodeFromUrl]);

  if (isLoading || (isAuthenticated && !keycloakSsoReady)) {
    return (
      <div className="dark flex min-h-svh items-center justify-center bg-background">
        <Loader2 className="size-8 animate-spin text-muted-foreground" />
      </div>
    );
  }

  // Send unauthenticated users to the app login page (not Keycloak's
  // login-actions UI). After sign-in, Login restores this /device URL via
  // ?redirect= so Authorize Device can complete with an SSO session.
  if (!isAuthenticated) {
    return (
      <Navigate
        to={`${AppRoutes.login}?redirect=${encodeURIComponent(deviceReturnPath(userCodeFromUrl))}`}
        replace
      />
    );
  }

  const handleAuthorize = () => {
    setShowError(false);
    const url = new URL(keycloakDeviceUrl);
    url.searchParams.set("user_code", userCode.trim());
    window.location.href = url.toString();
  };

  return (
    <div className="dark relative flex min-h-svh items-center justify-center overflow-hidden bg-background">
      <div className="pointer-events-none fixed inset-0" aria-hidden="true">
        {DOTS.map((dot) => (
          <span
            key={dot.id}
            className="absolute rounded-full bg-muted-foreground/30"
            style={{
              top: dot.top,
              left: dot.left,
              width: dot.size,
              height: dot.size,
              animation: `float-dot ${dot.duration} ${dot.delay} ease-in-out infinite`,
              opacity: 0,
            }}
          />
        ))}
      </div>

      <div className="relative z-10 w-full max-w-sm px-4">
        <div className="mb-8 flex flex-col items-center gap-4 text-center">
          <div className="flex size-14 items-center justify-center rounded-2xl bg-primary shadow-lg">
            <span className="font-mono-display type-h2 text-primary-foreground">AI</span>
          </div>
          <div>
            <h1 className="type-h2 text-foreground">Authorize CLI Access</h1>
            <p className="mt-1 type-body leading-snug text-muted-foreground">
              @aixle/insights is requesting<br />access to your account
            </p>
          </div>
        </div>

        <div className="space-y-4">
          {showError && (
            <div className="rounded-md border border-destructive/50 bg-destructive/10 px-4 py-3 text-sm text-destructive">
              Invalid code — please check the code and try again.
            </div>
          )}
          <div className="space-y-1.5">
            <Label htmlFor="user_code" className="text-foreground/70">
              Device Code
            </Label>
            <Input
              id="user_code"
              type="text"
              placeholder="XXXX-XXXX"
              value={userCode}
              onChange={(e) => { setUserCode(e.target.value.toUpperCase()); setShowError(false); }}
              className="border-border bg-input text-center font-mono text-foreground tracking-widest placeholder:text-muted-foreground"
              autoFocus={!userCodeFromUrl}
              autoComplete="off"
              spellCheck={false}
            />
          </div>

          <Button
            type="button"
            size="lg"
            className="w-full bg-primary text-primary-foreground hover:bg-primary/80"
            disabled={!userCode.trim()}
            onClick={handleAuthorize}
          >
            <ShieldCheck className="mr-2 size-5" />
            Authorize Device
          </Button>
        </div>

        <p className="mt-6 text-center type-caption text-muted-foreground">
          Only authorize devices you trust. This grants @aixle/insights CLI access to your account.
        </p>
      </div>
    </div>
  );
}
