import { useState } from "react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import {
  useAssignUnattributedAuthor,
  type UnattributedAuthor,
} from "@/hooks/useApi";
import { formatCost, formatCount } from "@/lib/formatters";
import { ApiError } from "@/lib/api";

interface UnattributedAssignDialogProps {
  projectId: string;
  orgId: string;
  authors: UnattributedAuthor[];
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

// AIX-861: lists the authors folded into the Unattributed row and assigns
// their project events to them by adding them as a project member. The role is
// always Member — a viewer is not a contributor and would stay Unattributed.
export function UnattributedAssignDialog({
  projectId,
  orgId,
  authors,
  open,
  onOpenChange,
}: UnattributedAssignDialogProps) {
  const assign = useAssignUnattributedAuthor(projectId, orgId);
  const [error, setError] = useState<string | null>(null);

  const handleAssign = (author: UnattributedAuthor) => {
    setError(null);
    assign.mutate(author, {
      onError: (err) => {
        if (err instanceof ApiError && err.status === 422 && err.data) {
          const data = err.data as { errors?: Record<string, string[]>; message?: string };
          const messages = data.errors
            ? Object.values(data.errors).flat()
            : data.message
              ? [data.message]
              : [];
          setError(messages.join(" ") || "Could not assign events.");
        } else {
          setError(err instanceof Error ? err.message : "Could not assign events.");
        }
      },
    });
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>Assign unattributed events</DialogTitle>
          <DialogDescription>
            These people worked in this project without being project members. Assigning adds
            them to the project as a Member, and their past events in this project show under
            their name.
          </DialogDescription>
        </DialogHeader>

        <ul className="divide-y divide-border/50">
          {authors.map((author) => (
            <li key={author.userId} className="flex items-center justify-between gap-3 py-2.5">
              <div className="min-w-0">
                <p className="type-label truncate font-medium text-foreground">
                  {author.name || author.email}
                </p>
                <p className="type-caption truncate text-muted-foreground">
                  {author.email}
                  {author.role === "viewer" && " · Viewer"}
                </p>
                <p className="type-caption text-muted-foreground">
                  {formatCount(author.eventCount)} events · {formatCost(author.costUsd)}
                </p>
              </div>
              {author.assignable ? (
                <Button
                  size="sm"
                  disabled={assign.isPending}
                  onClick={() => handleAssign(author)}
                >
                  Add as member
                </Button>
              ) : (
                <span className="type-caption shrink-0 text-muted-foreground">
                  Not in organization
                </span>
              )}
            </li>
          ))}
        </ul>

        {error && (
          <p className="text-sm text-destructive" role="alert">
            {error}
          </p>
        )}
      </DialogContent>
    </Dialog>
  );
}
