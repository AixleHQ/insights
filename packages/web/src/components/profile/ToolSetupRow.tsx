import { Copy } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import type { ToolStatusView } from "@/lib/tool-status";

const STATUS_STYLE: Record<ToolStatusView["kind"], string> = {
  not_set_up: "text-warning",
  waiting: "text-muted-foreground",
  sending: "text-success",
  last_event: "text-muted-foreground",
};

interface ToolSetupRowProps {
  name: string;
  command: string;
  helper: string;
  /** null while the status query loads for the first time, `"unavailable"` when it failed. */
  status: ToolStatusView | null | "unavailable";
  copied: boolean;
  copyFailed: boolean;
  onCopy: () => void;
}

export function ToolSetupRow({
  name,
  command,
  helper,
  status,
  copied,
  copyFailed,
  onCopy,
}: ToolSetupRowProps) {
  return (
    <div className="space-y-3 rounded-lg border p-4" data-testid={`tool-row-${name}`}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-sm font-medium">{name}</h3>
        {status === null ? (
          <Skeleton className="h-5 w-24 rounded-full" data-testid="status-skeleton" />
        ) : status === "unavailable" ? (
          <Badge variant="outline" className="text-muted-foreground">
            Status unavailable
          </Badge>
        ) : (
          <Badge variant="outline" className={STATUS_STYLE[status.kind]}>
            {status.label}
          </Badge>
        )}
      </div>
      <pre
        aria-label={`${name} setup command`}
        className="overflow-x-auto rounded-md bg-muted p-3 text-xs whitespace-pre-wrap break-all"
      >
        {command}
      </pre>
      <p className="text-xs text-muted-foreground">{helper}</p>
      <div className="space-y-1">
        <Button
          type="button"
          variant="outline"
          size="sm"
          className="w-full sm:w-auto"
          aria-label={`Copy ${name} command`}
          onClick={onCopy}
        >
          <Copy className="mr-2 size-4" />
          {copied ? "Copied" : "Copy command"}
        </Button>
        {copyFailed && (
          <p role="status" className="text-xs text-destructive">
            Couldn't copy — select the command and copy it manually.
          </p>
        )}
      </div>
    </div>
  );
}
