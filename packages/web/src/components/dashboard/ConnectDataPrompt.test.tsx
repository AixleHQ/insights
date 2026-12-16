import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import { ConnectDataPrompt } from "./ConnectDataPrompt";

let mockConnectors: { data: unknown[] | undefined; isLoading: boolean } = {
  data: [],
  isLoading: false,
};
let mockHasRole = (_role: string | string[]) => true;

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ hasRole: mockHasRole }),
}));

const mockUseConnectors = vi.fn((..._args: unknown[]) => mockConnectors);
vi.mock("@/hooks/useApi", () => ({
  useConnectors: (...args: unknown[]) => mockUseConnectors(...args),
}));

describe("ConnectDataPrompt", () => {
  beforeEach(() => mockUseConnectors.mockClear());

  it("does not request the owner-only connector list for non-owners", () => {
    mockHasRole = () => false;
    mockConnectors = { data: undefined, isLoading: false };
    const { container } = render(<ConnectDataPrompt orgId="org-1" />);
    expect(container).toBeEmptyDOMElement();
    expect(mockUseConnectors).toHaveBeenCalledWith("org-1", { enabled: false });
  });

  it("requests the connector list for owners", () => {
    mockHasRole = () => true;
    mockConnectors = { data: [], isLoading: false };
    render(<ConnectDataPrompt orgId="org-1" />);
    expect(mockUseConnectors).toHaveBeenCalledWith("org-1", { enabled: true });
  });

  it("prompts an owner with no connectors to set up integrations", () => {
    mockHasRole = () => true;
    mockConnectors = { data: [], isLoading: false };
    render(<ConnectDataPrompt orgId="org-1" />);

    expect(screen.getByText(/Connect a data source/i)).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /set up integrations/i })).toHaveAttribute(
      "href",
      "/integrations/connected"
    );
  });

  it("stays hidden once at least one connector exists", () => {
    mockHasRole = () => true;
    mockConnectors = { data: [{ id: "conn-1" }], isLoading: false };
    const { container } = render(<ConnectDataPrompt orgId="org-1" />);
    expect(container).toBeEmptyDOMElement();
  });

  it("stays hidden for non-owners (they cannot add credentials)", () => {
    mockHasRole = () => false;
    mockConnectors = { data: [], isLoading: false };
    const { container } = render(<ConnectDataPrompt orgId="org-1" />);
    expect(container).toBeEmptyDOMElement();
  });

  it("stays hidden while connectors are still loading", () => {
    mockHasRole = () => true;
    mockConnectors = { data: undefined, isLoading: true };
    const { container } = render(<ConnectDataPrompt orgId="org-1" />);
    expect(container).toBeEmptyDOMElement();
  });
});
