import { Link } from "react-router-dom";
import { PlugZap, ArrowRight } from "lucide-react";
import { useOrg } from "@/contexts/OrgContext";
import { useConnectors } from "@/hooks/useApi";
import { Button } from "@/components/ui/button";
import { AppRoutes } from "@/lib/routes";

// Shown on the Dashboard when an org has no connectors yet: without an admin API key
// wired to a vendor there is nothing to collect, so the dashboard renders empty. Only
// owners can add credentials (Integrations is owner-gated), so the CTA is owner-only.
export function ConnectDataPrompt({ orgId }: { orgId: string }) {
  const { hasRole } = useOrg();
  const isOwner = hasRole("owner");
  // The connector list is owner-only on the API: don't request it for anyone else.
  const { data: connectors, isLoading } = useConnectors(orgId, { enabled: isOwner });

  if (!orgId || isLoading || !isOwner) return null;
  if (connectors && connectors.length > 0) return null;

  return (
    <div
      role="status"
      className="flex flex-col gap-3 rounded-xl border border-dashed border-border bg-muted/30 p-5 sm:flex-row sm:items-center sm:justify-between"
    >
      <div className="flex items-start gap-3">
        <span className="mt-0.5 flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
          <PlugZap className="size-5" aria-hidden="true" />
        </span>
        <div>
          <p className="type-h4">Connect a data source to start collecting</p>
          <p className="text-sm text-muted-foreground">
            Add an admin API key for Anthropic, OpenAI, or another vendor. Usage and cost
            data flows in automatically once a connector is set up.
          </p>
        </div>
      </div>
      <Button asChild size="sm" className="shrink-0">
        <Link to={AppRoutes.integrations.connected}>
          Set up integrations
          <ArrowRight className="size-4" />
        </Link>
      </Button>
    </div>
  );
}
