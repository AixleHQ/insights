import { cn } from "@/lib/utils";
import type { UnmatchedAuthor } from "@/lib/types";

interface UnattributedLabelProps {
  author?: UnmatchedAuthor | null;
  className?: string;
}

// One rendering of "no user" for every events view (table, drawer, detail page). The git author
// is only a hint: the event stays Unattributed until a member matches it.
export function UnattributedLabel({ author, className }: UnattributedLabelProps) {
  const hint = author?.name || author?.login;

  return (
    <span className="inline-flex flex-col">
      <span className={cn("text-muted-foreground italic", className)}>Unattributed</span>
      {hint && (
        <span className="type-caption text-muted-foreground" title="No matching organization member">
          git: {hint}
        </span>
      )}
    </span>
  );
}
