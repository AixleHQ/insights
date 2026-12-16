import { describe, it, expect, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import { OpenrouterWebhookSheet } from "./OpenrouterWebhookSheet";

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({
    currentOrg: { id: "test-org-id", name: "Test Org", slug: "test-org" },
    isLoading: false,
  }),
}));

vi.mock("@/hooks/useApi", () => ({
  useUpdateConnector: () => ({ mutateAsync: vi.fn() }),
}));

function renderSheet() {
  return render(
    <OpenrouterWebhookSheet
      open
      onOpenChange={vi.fn()}
      webhookActive
      webhookToken="tok123"
      connectorId="c1"
    />,
  );
}

describe("OpenrouterWebhookSheet", () => {
  it("documents the X-Openrouter-Signature header and the 401 rejection", () => {
    renderSheet();

    expect(screen.getByText("X-Openrouter-Signature")).toBeInTheDocument();
    expect(screen.getByText(/HMAC-SHA256 of the raw request body/)).toBeInTheDocument();
    expect(screen.getByText(/rejected with 401/)).toBeInTheDocument();
  });

  it("no longer tells users to send the secret in X-Webhook-Secret", () => {
    renderSheet();

    expect(screen.queryByText(/X-Webhook-Secret/)).not.toBeInTheDocument();
  });
});
