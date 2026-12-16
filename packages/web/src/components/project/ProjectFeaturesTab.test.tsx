import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import { ProjectFeaturesTab } from "./ProjectFeaturesTab";
import { useFeaturesByProject } from "@/hooks/useApi";
import type { FeatureSlice } from "@/lib/types";

vi.mock("@/hooks/useApi", () => ({
  useFeaturesByProject: vi.fn(),
}));

const features: FeatureSlice[] = [
  {
    ref: "AIX-781",
    commits: 12,
    prs: 3,
    additions: 900,
    deletions: 120,
    changed_lines: 1020,
    lines_partial: false,
    participants: [
      { user_id: "u-1", name: "Ada Lovelace", commits: 10, prs: 2 },
      { user_id: "u-2", name: "Alan Turing", commits: 2, prs: 1 },
    ],
  },
  {
    ref: "AIX-640",
    commits: 4,
    prs: 1,
    additions: 50,
    deletions: 10,
    changed_lines: 60,
    lines_partial: true,
    participants: [],
  },
];

function mockHook(value: Partial<ReturnType<typeof useFeaturesByProject>>) {
  vi.mocked(useFeaturesByProject).mockReturnValue(value as ReturnType<typeof useFeaturesByProject>);
}

describe("ProjectFeaturesTab", () => {
  beforeEach(() => vi.clearAllMocks());

  it("renders per-ref activity and participants without any spend", () => {
    mockHook({ data: { data: features }, isLoading: false });
    render(<ProjectFeaturesTab projectId="p-1" orgId="o-1" />);

    expect(screen.getByText("AIX-781")).toBeInTheDocument();
    expect(screen.getByText("12")).toBeInTheDocument(); // commits
    expect(screen.getByText("1,020")).toBeInTheDocument(); // exact changed lines
    expect(screen.getByText(/Ada Lovelace, Alan Turing/)).toBeInTheDocument();
    expect(screen.queryByText(/spend/i)).not.toBeInTheDocument();
    expect(screen.queryByText("≈ est.")).not.toBeInTheDocument();
  });

  it("marks budget-exhausted lines as a lower bound", () => {
    mockHook({ data: { data: features }, isLoading: false });
    render(<ProjectFeaturesTab projectId="p-1" orgId="o-1" />);

    const partial = screen.getByText("~60");
    expect(partial.getAttribute("title")).toMatch(/lower bound/i);
  });

  it("shows an empty state when there are no features", () => {
    mockHook({ data: { data: [] }, isLoading: false });
    render(<ProjectFeaturesTab projectId="p-1" orgId="o-1" />);

    expect(screen.getByText(/no feature references found/i)).toBeInTheDocument();
  });

  it("never derives a $-per-commit or $-per-line value", () => {
    mockHook({ data: { data: features }, isLoading: false });
    const { container } = render(<ProjectFeaturesTab projectId="p-1" orgId="o-1" />);

    expect(container.textContent).not.toMatch(/\$12\b|\$1,020|\$60\b/);
  });
});
