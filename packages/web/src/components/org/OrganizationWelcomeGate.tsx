import { useEffect, useRef, useState } from "react";
import { useLocation } from "react-router-dom";
import { useOrg } from "@/contexts/OrgContext";
import { AixleLinkToolsCard } from "@/components/org/AixleLinkToolsCard";

/**
 * Route-agnostic overlay that shows the "You're connected" / Link AI tools screen the first
 * time a membership is unwelcomed — covering invite-accept-via-onboarding and domain-based
 * auto-join, neither of which has a dedicated page of their own (AIX-616).
 *
 * A user can pick up several unwelcomed memberships at once (e.g. domain auto-join matching
 * more than one organization, or a backlog of never-acknowledged memberships) — continuing
 * acknowledges all of them in one shot so the gate shows once, not once per pending org. A
 * later, genuinely new unwelcomed membership still surfaces its own gate on a future visit.
 *
 * Viewers never see the card (they are never tracked, so the init step is irrelevant); their
 * pending welcomes are acknowledged silently, once per org id per session.
 *
 * /invitations/:token is excluded because InvitationAccept renders the same card inline and
 * acknowledges the welcome itself right after a successful accept.
 */
export function OrganizationWelcomeGate() {
  const {
    pendingWelcomeOrg,
    pendingViewerWelcomeOrgIds,
    isInitialized,
    isLoading,
    acknowledgeWelcome,
    acknowledgeAllPendingWelcomes,
  } = useOrg();
  const location = useLocation();
  const [dismissedOrgIds, setDismissedOrgIds] = useState<Set<string>>(new Set());
  const attemptedViewerAcks = useRef<Set<string>>(new Set());

  useEffect(() => {
    if (!isInitialized || isLoading) return;
    for (const orgId of pendingViewerWelcomeOrgIds) {
      if (attemptedViewerAcks.current.has(orgId)) continue;
      attemptedViewerAcks.current.add(orgId);
      acknowledgeWelcome(orgId).catch((error) => {
        console.error("Failed to acknowledge viewer organization welcome:", error);
      });
    }
  }, [isInitialized, isLoading, pendingViewerWelcomeOrgIds, acknowledgeWelcome]);

  const isInvitationPath = location.pathname.startsWith("/invitations/");

  if (
    !isInitialized ||
    isLoading ||
    isInvitationPath ||
    !pendingWelcomeOrg ||
    dismissedOrgIds.has(pendingWelcomeOrg.id)
  ) {
    return null;
  }

  const handleContinue = () => {
    const orgId = pendingWelcomeOrg.id;
    void acknowledgeAllPendingWelcomes().catch((error) => {
      console.error("Failed to acknowledge organization welcome:", error);
      setDismissedOrgIds((prev) => new Set(prev).add(orgId));
    });
  };

  return (
    <div className="fixed inset-0 z-[60] flex items-center justify-center bg-background/80 backdrop-blur-sm px-6 py-12">
      <div className="w-full max-w-lg">
        <AixleLinkToolsCard
          organizationId={pendingWelcomeOrg.id}
          organizationName={pendingWelcomeOrg.name}
          onContinue={handleContinue}
        />
      </div>
    </div>
  );
}
