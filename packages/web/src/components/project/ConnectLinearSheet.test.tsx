import { describe, it, expect, vi, beforeEach, beforeAll } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { ConnectLinearSheet } from "./ConnectLinearSheet";

beforeAll(() => {
  window.Element.prototype.hasPointerCapture = vi.fn(() => false);
  window.Element.prototype.setPointerCapture = vi.fn();
  window.Element.prototype.releasePointerCapture = vi.fn();
  window.Element.prototype.scrollIntoView = vi.fn();
});

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "org-1", name: "Test Org", slug: "test-org" },
    isLoading: false,
  }),
}));

const mockLink = vi.fn();
const mockRefetch = vi.fn();
const mockConnectors = [
  { id: "c-a", connectorType: "linear", externalAccountName: "account-a", isActive: true, status: "connected" },
  { id: "c-b", connectorType: "linear", externalAccountName: "account-b", isActive: true, status: "connected" },
];
const mockProjects = [{ externalId: "lp-1", key: "ALP", name: "Alpha", state: "started" }];

type QueryState = { data?: unknown[]; isLoading: boolean; isError: boolean };
let queryByConnector: Record<string, QueryState> = {};

vi.mock("@/hooks/useApi", () => ({
  useConnectors: () => ({ data: mockConnectors }),
  useAvailableLinearProjects: (_orgId: string, connectorId: string) => ({
    ...(queryByConnector[connectorId] ?? { data: undefined, isLoading: false, isError: false }),
    refetch: mockRefetch,
  }),
  useLinkLinear: () => ({ mutateAsync: mockLink }),
  useSyncProjectIssues: () => ({ mutateAsync: vi.fn().mockResolvedValue({}), isPending: false }),
}));

const props = { projectId: "project-1", open: true, onOpenChange: vi.fn(), onSuccess: vi.fn() };

async function selectAccount(name: string) {
  const user = userEvent.setup();
  await user.click(screen.getByRole("combobox"));
  await user.click(await screen.findByRole("option", { name }));
  return user;
}

describe("ConnectLinearSheet available projects states", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    mockLink.mockResolvedValue({});
    queryByConnector = {
      "c-a": { data: undefined, isLoading: false, isError: true },
      "c-b": { data: mockProjects, isLoading: false, isError: false },
    };
  });

  it("shows an error, not the empty text, when the request fails", async () => {
    render(<ConnectLinearSheet {...props} />);
    await selectAccount("account-a");
    expect(screen.getByRole("alert")).toHaveTextContent("Failed to load Linear projects. Please try again.");
    expect(screen.queryByText("No Linear projects found.")).not.toBeInTheDocument();
  });

  it("shows the error instead of the no-match text while searching", async () => {
    render(<ConnectLinearSheet {...props} />);
    const user = await selectAccount("account-a");
    await user.type(screen.getByPlaceholderText("Search projects…"), "zzz");
    expect(screen.getByRole("alert")).toBeInTheDocument();
    expect(screen.queryByText("No projects match your search.")).not.toBeInTheDocument();
  });

  it("calls refetch when Retry is clicked", async () => {
    render(<ConnectLinearSheet {...props} />);
    const user = await selectAccount("account-a");
    await user.click(screen.getByRole("button", { name: "Retry" }));
    expect(mockRefetch).toHaveBeenCalledTimes(1);
  });

  it("replaces the error with the list once the query succeeds", async () => {
    const { rerender } = render(<ConnectLinearSheet {...props} />);
    await selectAccount("account-a");
    queryByConnector["c-a"] = { data: mockProjects, isLoading: false, isError: false };
    rerender(<ConnectLinearSheet {...props} />);
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect(screen.getByText("Alpha")).toBeInTheDocument();
  });

  it("shows the empty text only when the request succeeded with an empty list", async () => {
    queryByConnector["c-a"] = { data: [], isLoading: false, isError: false };
    render(<ConnectLinearSheet {...props} />);
    await selectAccount("account-a");
    expect(screen.getByText("No Linear projects found.")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("shows the no-match text for a non-matching search on a loaded list", async () => {
    render(<ConnectLinearSheet {...props} />);
    const user = await selectAccount("account-b");
    await user.type(screen.getByPlaceholderText("Search projects…"), "zzz");
    expect(screen.getByText("No projects match your search.")).toBeInTheDocument();
  });

  it("shows skeletons, not the error, while loading", async () => {
    queryByConnector["c-a"] = { data: undefined, isLoading: true, isError: false };
    render(<ConnectLinearSheet {...props} />);
    await selectAccount("account-a");
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect(screen.queryByText("No Linear projects found.")).not.toBeInTheDocument();
  });

  it("lets the user pick another account after one fails and back again", async () => {
    render(<ConnectLinearSheet {...props} />);
    const user = await selectAccount("account-a");
    expect(screen.getByRole("alert")).toBeInTheDocument();

    await user.click(screen.getByRole("combobox"));
    await user.click(await screen.findByRole("option", { name: "account-b" }));
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    await user.click(screen.getByText("Alpha"));
    await waitFor(() => expect(mockLink).toHaveBeenCalledWith({ connector_id: "c-b", linear_project_id: "lp-1", linear_project_name: "Alpha" }));

    await user.click(screen.getByRole("combobox"));
    await user.click(await screen.findByRole("option", { name: "account-a" }));
    expect(screen.getByRole("alert")).toBeInTheDocument();
  });
});
