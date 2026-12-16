import { useState, useEffect } from "react";
import { useNavigate } from "react-router-dom";
import { Loader2 } from "lucide-react";
import { useAuth } from "@/contexts/AuthContext";
import { useOrg } from "@/contexts/OrgContext";
import {
  useCheckPendingInvitations,
  useAcceptInvitation,
} from "@/hooks/useApi";
import { AuthLayout } from "@/components/AuthLayout";
import { Button } from "@/components/ui/button";
import type { InvitationPublic } from "@/lib/types";
import { AppRoutes } from "@/lib/routes";

export function Onboarding() {
  const navigate = useNavigate();
  const { organizations, isInitialized, refreshOrganizations } = useOrg();
  const { logout } = useAuth();

  const { data: pendingInvitations, isLoading: isLoadingInvitations, refetch: refetchInvitations } =
    useCheckPendingInvitations();

  const acceptInvitation = useAcceptInvitation();

  const [acceptingId, setAcceptingId] = useState<string | null>(null);
  const [isSettingUp, setIsSettingUp] = useState(false);

  useEffect(() => {
    if (isInitialized && organizations.length > 0) {
      navigate(AppRoutes.dashboard, { replace: true });
    }
  }, [isInitialized, organizations, navigate]);

  // Loading state — shown during invitation acceptance
  if (isSettingUp) {
    return (
      <AuthLayout>
        <div className="flex flex-col items-center gap-5">
          <Loader2 className="size-8 animate-spin text-muted-foreground" />
          <p className="type-body text-center whitespace-nowrap text-muted-foreground">
            Setting up your workspace...
          </p>
        </div>
      </AuthLayout>
    );
  }

  // Initial load
  if (!isInitialized || isLoadingInvitations) {
    return (
      <AuthLayout>
        <Loader2 className="size-8 animate-spin text-muted-foreground" />
      </AuthLayout>
    );
  }

  const activeInvitations = pendingInvitations?.filter((inv) => !inv.expired) ?? [];

  const handleAcceptInvitation = async (invitation: InvitationPublic) => {
    setAcceptingId(invitation.id);
    setIsSettingUp(true);
    try {
      const result = await acceptInvitation.mutateAsync(invitation.token);
      await refreshOrganizations();
      if (result.data?.organization) {
        navigate(AppRoutes.dashboard);
      }
    } catch {
      setIsSettingUp(false);
    } finally {
      setAcceptingId(null);
      refetchInvitations();
    }
  };

  return (
    <AuthLayout>
      <div className="flex w-full max-w-[448px] flex-col gap-12 px-4">
        {/* Title */}
        <p className="type-h2 font-medium text-center tracking-tight text-muted-foreground">
          Join your organization
        </p>

        <p className="type-body text-center text-muted-foreground">
          Ask your admin for an invitation to join an organization.
        </p>

        {/* Pending invitations */}
        {activeInvitations.length > 0 && (
          <div className="flex flex-col gap-3">
            <p className="type-caption text-center text-muted-foreground">
              You have pending invitations
            </p>
            <div className="flex flex-col gap-2">
              {activeInvitations.map((invitation) => (
                <div
                  key={invitation.id}
                  className="flex items-center justify-between gap-4 rounded-lg border border-border bg-card/40 px-4 py-3"
                >
                  <div className="min-w-0">
                    <p className="type-body font-medium truncate text-foreground">
                      {invitation.organization.name}
                    </p>
                    <p className="type-caption text-muted-foreground">
                      Invited by {invitation.invitedByName}
                    </p>
                  </div>
                  <Button
                    size="sm"
                    variant="outline"
                    className="shrink-0 border-border"
                    onClick={() => handleAcceptInvitation(invitation)}
                    disabled={acceptingId === invitation.id}
                  >
                    {acceptingId === invitation.id ? (
                      <Loader2 className="size-4 animate-spin" />
                    ) : (
                      "Accept"
                    )}
                  </Button>
                </div>
              ))}
            </div>
          </div>
        )}

        <Button type="button" variant="ghost" className="w-full" onClick={logout}>
          Log out
        </Button>
      </div>
    </AuthLayout>
  );
}
