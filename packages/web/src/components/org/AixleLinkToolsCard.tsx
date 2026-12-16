import { useMemo, useState } from "react";
import { ArrowRight, CheckCircle2, Copy } from "lucide-react";
import { buildAixleInsightsInitCommand } from "@/lib/aixle-cli";
import { Button } from "@/components/ui/button";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";

interface AixleLinkToolsCardProps {
  organizationId: string;
  organizationName: string;
  onContinue: () => void;
  continueLabel?: string;
}

/**
 * The "You're connected" success card shown the first time a user's membership in an
 * organization is welcomed — whether that membership came from accepting an invitation,
 * domain-based auto-join, or creating the organization themselves.
 */
export function AixleLinkToolsCard({
  organizationId,
  organizationName,
  onContinue,
  continueLabel = "Continue to dashboard",
}: AixleLinkToolsCardProps) {
  const [copiedInitCommand, setCopiedInitCommand] = useState(false);
  const initCommand = useMemo(() => buildAixleInsightsInitCommand(organizationId), [organizationId]);

  return (
    <Card className="border-2 border-success/30">
      <CardHeader className="items-center pb-2">
        <div className="flex size-16 items-center justify-center rounded-2xl bg-success/10">
          <CheckCircle2 className="size-8 text-success animate-in zoom-in-50 duration-300" />
        </div>
      </CardHeader>
      <CardContent className="space-y-6 text-center">
        <div className="space-y-2">
          <CardTitle className="text-xl">You&apos;re connected</CardTitle>
          <CardDescription className="text-base">
            Your account is linked to{" "}
            <span className="font-medium text-foreground">{organizationName}</span>
            . Link your AI tools next so Aixle Insights can receive telemetry.
          </CardDescription>
        </div>
        <div className="rounded-lg border bg-muted/40 p-4 text-left space-y-3">
          <p className="type-label text-foreground">Link your AI tools</p>
          <p className="text-sm text-muted-foreground">
            Run this on the machine where you use Claude Code or Cursor — a one-time
            Keycloak device login connects both, no ingest token needed:
          </p>
          <div className="space-y-1.5">
            <pre className="overflow-x-auto rounded-md bg-background border p-3 text-xs font-mono whitespace-pre-wrap break-all">
              {initCommand}
            </pre>
            <Button
              type="button"
              variant="outline"
              size="sm"
              className="w-full sm:w-auto"
              onClick={async () => {
                try {
                  await navigator.clipboard.writeText(initCommand);
                  setCopiedInitCommand(true);
                  window.setTimeout(() => setCopiedInitCommand(false), 2000);
                } catch {
                  setCopiedInitCommand(false);
                }
              }}
            >
              <Copy className="mr-2 size-4" />
              {copiedInitCommand ? "Copied" : "Copy command"}
            </Button>
          </div>
        </div>
        <Button size="lg" className="w-full" onClick={onContinue}>
          {continueLabel}
          <ArrowRight className="ml-2 size-4" />
        </Button>
      </CardContent>
    </Card>
  );
}
