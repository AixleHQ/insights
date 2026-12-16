import { useMemo, useState } from "react";
import { ChevronDown, ChevronUp } from "lucide-react";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Table, TableBody, TableCell, TableHead, TableHeader, TableRow } from "@/components/ui/table";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Skeleton } from "@/components/ui/skeleton";
import { ErrorState } from "@/components/ui/error-state";
import { RangeSegmentedControl } from "@/components/dashboard/RangeSegmentedControl";
import { ChangedLinesCell } from "@/components/dashboard/ChangedLinesCell";
import { formatCost, formatCount, formatTokens } from "@/lib/formatters";
import { cn } from "@/lib/utils";
import type {
  BillingProjectSlice,
  BillingSummary,
  BillingUserSlice,
  CommitProjectSlice,
  CommitUserSlice,
  LineBucket,
  LineProjectSlice,
  LineUserSlice,
  PrProjectSlice,
  PrUserSlice,
} from "@/lib/types";

type View = "member" | "project";

type Row = {
  id: string;
  name: string;
  billed: number;
  usage: number;
  seat: number | null; // null = column not applicable (By project)
  tokens: number;
  commits: number;
  prs: number;
  changedLines: number;
  linesPartial: boolean;
  source: string | null;
};

// Activity that no member / no project could be resolved for (AIX-781): counts only, never
// money. linesPartial: some bucket commits have no line stats yet, so changedLines is a floor.
type ActivityBucket = { commits: number; prs: number; changedLines: number; linesPartial: boolean };

function hasActivity(a: ActivityBucket): boolean {
  return a.commits > 0 || a.prs > 0 || a.changedLines > 0 || a.linesPartial;
}

// Tie-break for rows with equal Billed (e.g. activity-only rows): most output first, then name.
function compareActivity(a: Row, b: Row): number {
  return b.commits - a.commits || b.prs - a.prs || b.changedLines - a.changedLines || a.name.localeCompare(b.name);
}

// Raw correlation_method / project signal → a short human label for the "Identity from" badge.
const SOURCE_LABELS: Record<string, string> = {
  direct_user_id: "User ID",
  email: "Email",
  tool_account: "Tool account",
  git_email: "Git email",
  machine_id: "Machine ID",
  ip_address: "IP address",
  manual: "Manual",
  claude_code: "Claude Code",
  cursor: "Cursor",
  windsurf: "Windsurf",
  github_copilot: "GitHub Copilot",
  anthropic_api: "Anthropic API",
  openai_api: "OpenAI API",
  openrouter_api: "OpenRouter API",
  gemini_api: "Gemini API",
  bedrock_api: "Bedrock API",
};

// Two confidence families, coloured like Figma "Identity from": a first-party account / API key
// link is "key" (blue); a correlation heuristic (git email, machine id, IP) is "inferred"
// (orange). The label text always carries the meaning, so colour is never the only cue.
const INFERRED_SOURCES = new Set(["git_email", "machine_id", "ip_address"]);

function SourceBadge({ source, fallback }: { source: string | null; fallback: string }) {
  if (!source) {
    return (
      <span className="inline-flex rounded-md bg-muted px-2 py-0.5 text-caption text-muted-foreground">{fallback}</span>
    );
  }
  const inferred = INFERRED_SOURCES.has(source);
  return (
    <span
      className={cn(
        "inline-flex items-center rounded-md px-2 py-0.5 text-caption font-medium",
        inferred
          ? "bg-chart-identity-inferred/15 text-chart-identity-inferred"
          : "bg-chart-identity-key/15 text-chart-identity-key"
      )}
    >
      {SOURCE_LABELS[source] ?? source}
    </span>
  );
}

const PAGE_SIZES = [5, 10, 25] as const;
const VIEW_OPTIONS = [
  { value: "member" as const, label: "By Member" },
  { value: "project" as const, label: "By Project" },
];

const dash = <span className="text-muted-foreground">—</span>;

type SpendBreakdownTableProps = {
  byUser: BillingUserSlice[];
  byProject: BillingProjectSlice[];
  commitsByUser: CommitUserSlice[];
  commitsByProject: CommitProjectSlice[];
  prsByUser?: PrUserSlice[];
  prsByProject?: PrProjectSlice[];
  linesByUser?: LineUserSlice[];
  linesByProject?: LineProjectSlice[];
  unattributedCommits?: number;
  unattributedPrs?: number;
  unattributedLines?: LineBucket;
  noProjectCommits?: number;
  noProjectPrs?: number;
  noProjectLines?: LineBucket;
  summary?: BillingSummary;
  isLoading?: boolean;
  isError?: boolean;
  onRetry?: () => void;
};

// Figma Cost vs Output › "Spend Breakdown": where the money went and which signal identified it.
// Metered spend is allocated by token share; commits, PRs and changed lines come from linked repos
// (AIX-781). Those are activity, never money: no $-per-line, $-per-PR or per-1k-line ratio is
// derived here. Rows are the union of spend and activity, so a member or project with output but
// no spend this period still gets a row. Pooled / Unattributed / No project rows tie the Billed
// column to the invoice and surface unresolved commits, PRs and lines the same way.
const EMPTY_PRS: PrUserSlice[] = [];
const EMPTY_PROJECT_PRS: PrProjectSlice[] = [];
const EMPTY_LINES: LineUserSlice[] = [];
const EMPTY_PROJECT_LINES: LineProjectSlice[] = [];

export function SpendBreakdownTable({
  byUser,
  byProject,
  commitsByUser,
  commitsByProject,
  prsByUser = EMPTY_PRS,
  prsByProject = EMPTY_PROJECT_PRS,
  linesByUser = EMPTY_LINES,
  linesByProject = EMPTY_PROJECT_LINES,
  unattributedCommits = 0,
  unattributedPrs = 0,
  unattributedLines,
  noProjectCommits = 0,
  noProjectPrs = 0,
  noProjectLines,
  summary,
  isLoading,
  isError,
  onRetry,
}: SpendBreakdownTableProps) {
  const [view, setView] = useState<View>("member");
  const [desc, setDesc] = useState(true);
  const [pageSize, setPageSize] = useState<number>(5);

  const rows = useMemo<Row[]>(() => {
    const base: Row[] =
      view === "member"
        ? (() => {
            const spend = new Map(byUser.map((u) => [u.user_id, u]));
            const commits = new Map(commitsByUser.map((c) => [c.user_id, c.commit_count]));
            const prs = new Map(prsByUser.map((p) => [p.user_id, p.pr_count]));
            const lines = new Map(linesByUser.map((l) => [l.user_id, l]));
            const names = new Map<string, string>();
            for (const x of [...byUser, ...commitsByUser, ...prsByUser, ...linesByUser]) {
              if (!names.has(x.user_id)) names.set(x.user_id, x.name);
            }
            return [...names].map(([id, name]) => {
              const u = spend.get(id);
              return {
                id,
                name,
                billed: u?.billed_cost_usd ?? 0,
                usage: u?.usage_cost_usd ?? 0,
                seat: u?.seat_cost_usd ?? 0,
                tokens: (u?.tokens_in ?? 0) + (u?.tokens_out ?? 0),
                commits: commits.get(id) ?? 0,
                prs: prs.get(id) ?? 0,
                changedLines: lines.get(id)?.changed_lines ?? 0,
                linesPartial: lines.get(id)?.partial ?? false,
                source: u?.identity_source ?? null,
              };
            });
          })()
        : (() => {
            const spend = new Map(byProject.map((p) => [p.project_id, p]));
            const commits = new Map(commitsByProject.map((c) => [c.project_id, c.commit_count]));
            const prs = new Map(prsByProject.map((p) => [p.project_id, p.pr_count]));
            const lines = new Map(linesByProject.map((l) => [l.project_id, l]));
            const names = new Map<string, string>();
            for (const x of [...byProject, ...commitsByProject, ...prsByProject, ...linesByProject]) {
              if (!names.has(x.project_id)) names.set(x.project_id, x.name);
            }
            return [...names].map(([id, name]) => {
              const p = spend.get(id);
              return {
                id,
                name,
                billed: p?.billed_cost_usd ?? 0,
                usage: p?.usage_cost_usd ?? 0,
                seat: null,
                tokens: (p?.tokens_in ?? 0) + (p?.tokens_out ?? 0),
                commits: commits.get(id) ?? 0,
                prs: prs.get(id) ?? 0,
                changedLines: lines.get(id)?.changed_lines ?? 0,
                linesPartial: lines.get(id)?.partial ?? false,
                source: p?.project_source ?? null,
              };
            });
          })();
    return base.sort((a, b) => (desc ? b.billed - a.billed : a.billed - b.billed) || compareActivity(a, b));
  }, [view, desc, byUser, byProject, commitsByUser, commitsByProject, prsByUser, prsByProject, linesByUser, linesByProject]);

  // Reconciliation rows (spec §2.6): Pooled = vendor gave no per-person split; Unattributed =
  // data present, link missing; No project = spend with no project signal.
  const buckets = summary?.unattributed_by_bucket;
  const pooled = buckets?.__Pooled__ ?? 0;
  const unattributed = (buckets?.__Untracked__ ?? 0) + (buckets?.__Deleted__ ?? 0);
  const noProject = summary?.no_project_cost_usd ?? 0;
  const noActivity: ActivityBucket = { commits: 0, prs: 0, changedLines: 0, linesPartial: false };
  const unattributedActivity: ActivityBucket = {
    commits: unattributedCommits,
    prs: unattributedPrs,
    changedLines: unattributedLines?.changed_lines ?? 0,
    linesPartial: unattributedLines?.partial ?? false,
  };
  const noProjectActivity: ActivityBucket = {
    commits: noProjectCommits,
    prs: noProjectPrs,
    changedLines: noProjectLines?.changed_lines ?? 0,
    linesPartial: noProjectLines?.partial ?? false,
  };
  const serviceRows =
    view === "member"
      ? [
          { label: "Pooled", billed: pooled, activity: noActivity },
          { label: "Unattributed", billed: unattributed, activity: unattributedActivity },
        ]
      : [
          { label: "No project", billed: noProject, activity: noProjectActivity },
          { label: "Pooled", billed: pooled, activity: noActivity },
        ];

  const SortIcon = desc ? ChevronDown : ChevronUp;
  const colSpan = 9;
  const fallback = view === "member" ? "No identity signal" : "No project signal";

  return (
    <Card>
      <CardHeader className="flex flex-row items-start justify-between gap-4 pb-2">
        <div className="space-y-1">
          <CardTitle className="type-h4">Spend Breakdown</CardTitle>
          <CardDescription className="type-caption">Where the money went, and which signal identified it</CardDescription>
        </div>
        <RangeSegmentedControl value={view} options={VIEW_OPTIONS} onChange={setView} aria-label="Breakdown view" />
      </CardHeader>
      <CardContent>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{view === "member" ? "Member" : "Project"}</TableHead>
              <TableHead aria-sort={desc ? "descending" : "ascending"}>
                <button
                  type="button"
                  onClick={() => setDesc((d) => !d)}
                  className="inline-flex items-center gap-1 rounded hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
                >
                  Billed
                  <SortIcon className="size-3" aria-hidden />
                </button>
              </TableHead>
              <TableHead>AI usage</TableHead>
              <TableHead>Seat</TableHead>
              <TableHead>Tokens</TableHead>
              <TableHead>Commits</TableHead>
              <TableHead>PRs</TableHead>
              <TableHead>Lines</TableHead>
              <TableHead>{view === "member" ? "Identity from" : "Project from"}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isError ? (
              <TableRow>
                <TableCell colSpan={colSpan}>
                  <ErrorState compact title="Could not load spend" description="Something went wrong fetching attribution." onRetry={onRetry} />
                </TableCell>
              </TableRow>
            ) : isLoading ? (
              Array.from({ length: 3 }).map((_, i) => (
                <TableRow key={i}>
                  <TableCell colSpan={colSpan}>
                    <Skeleton className="h-5 w-full" />
                  </TableCell>
                </TableRow>
              ))
            ) : rows.length === 0 ? (
              <TableRow>
                <TableCell colSpan={colSpan} className="text-center text-muted-foreground">
                  Nothing attributed this period
                </TableCell>
              </TableRow>
            ) : (
              <>
                {rows.slice(0, pageSize).map((r) => (
                  <TableRow key={r.id}>
                    <TableCell className="font-medium">{r.name}</TableCell>
                    <TableCell className="tabular-nums font-medium">{r.billed > 0 ? formatCost(r.billed) : dash}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">{r.usage > 0 ? formatCost(r.usage) : dash}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      {r.seat != null && r.seat > 0 ? formatCost(r.seat) : dash}
                    </TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">{r.tokens > 0 ? formatTokens(r.tokens) : dash}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">{r.commits > 0 ? formatCount(r.commits) : dash}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">{r.prs > 0 ? formatCount(r.prs) : dash}</TableCell>
                    <TableCell className="tabular-nums text-muted-foreground">
                      <ChangedLinesCell value={r.changedLines} partial={r.linesPartial} />
                    </TableCell>
                    <TableCell>
                      <SourceBadge source={r.source} fallback={fallback} />
                    </TableCell>
                  </TableRow>
                ))}
                {serviceRows
                  .filter((s) => s.billed > 0 || hasActivity(s.activity))
                  .map((s) => (
                    <TableRow key={s.label} className="text-muted-foreground">
                      <TableCell>{s.label}</TableCell>
                      <TableCell className="tabular-nums font-medium text-foreground">
                        {s.billed > 0 ? formatCost(s.billed) : dash}
                      </TableCell>
                      {Array.from({ length: 3 }).map((_, i) => (
                        <TableCell key={i}>{dash}</TableCell>
                      ))}
                      <TableCell className="tabular-nums">{s.activity.commits > 0 ? formatCount(s.activity.commits) : dash}</TableCell>
                      <TableCell className="tabular-nums">{s.activity.prs > 0 ? formatCount(s.activity.prs) : dash}</TableCell>
                      <TableCell className="tabular-nums">
                        <ChangedLinesCell value={s.activity.changedLines} partial={s.activity.linesPartial} />
                      </TableCell>
                      <TableCell>
                        <SourceBadge source={null} fallback={fallback} />
                      </TableCell>
                    </TableRow>
                  ))}
              </>
            )}
          </TableBody>
        </Table>
      </CardContent>
      {!isLoading && !isError && rows.length > 0 && (
        <div className="flex justify-end border-t px-6 pt-4">
          <Select value={String(pageSize)} onValueChange={(v) => setPageSize(Number(v))}>
            <SelectTrigger className="h-8 w-28 text-xs" aria-label="Rows to show">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {PAGE_SIZES.map((n) => (
                <SelectItem key={n} value={String(n)}>
                  Show {n}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      )}
    </Card>
  );
}
