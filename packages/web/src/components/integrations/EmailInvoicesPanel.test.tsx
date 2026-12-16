import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen, fireEvent } from "@/test/utils";
import { EmailInvoicesPanel } from "./EmailInvoicesPanel";
import type { ProviderInvoice } from "@/lib/types";

const invoice: ProviderInvoice = {
  id: "inv-1",
  organizationId: "org-1",
  provider: "anthropic",
  messageId: "<abc@x>",
  fromAddress: "billing@anthropic.com",
  subject: "Your receipt",
  receivedAt: "2026-01-10T00:00:00Z",
  trust: "verified",
  parseStatus: "parsed",
  invoiceNumber: "INV-100",
  currency: "usd",
  total: 250,
  amountPaid: 250,
  parsedLines: [{ kind: "subscription", qty: 10, amount: 250 }],
  hasOriginal: true,
  attachments: [{ index: 0, filename: "invoice.pdf", contentType: "application/pdf" }],
  trustedForBilling: true,
};

const useProviderInvoices = vi.fn();
const useProviderInvoice = vi.fn();
const useSeatTimeline = vi.fn();
const useInvoiceSummary = vi.fn();
const mutate = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useProviderInvoices: (...args: unknown[]) => useProviderInvoices(...args),
  useProviderInvoice: (...args: unknown[]) => useProviderInvoice(...args),
  useSeatTimeline: (...args: unknown[]) => useSeatTimeline(...args),
  useInvoiceSummary: (...args: unknown[]) => useInvoiceSummary(...args),
  useDownloadInvoiceOriginal: () => ({ mutate, isPending: false }),
  useDownloadInvoiceAttachment: () => ({ mutate, isPending: false }),
  useVerifyInvoice: () => ({ mutate, isPending: false }),
}));

describe("EmailInvoicesPanel", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    useProviderInvoices.mockReturnValue({ data: [invoice], isLoading: false });
    useProviderInvoice.mockReturnValue({ data: invoice, isLoading: false });
    useInvoiceSummary.mockReturnValue({
      data: {
        month: "2026-01-01",
        billedTotal: 250,
        billedSeatTotal: 250,
        billedExtraTotal: 0,
        heldTotal: 950,
        invoiceCount: 2,
        currency: "usd",
      },
      isLoading: false,
    });
    useSeatTimeline.mockReturnValue({
      data: {
        finalSeats: 10,
        consistent: true,
        entries: [
          {
            invoiceId: "inv-1",
            receivedAt: "2026-01-10T00:00:00Z",
            kind: "subscription",
            seatsBefore: 0,
            delta: 10,
            seatsAfter: 10,
            consistent: true,
          },
        ],
      },
      isLoading: false,
    });
  });

  it("lists invoices with the trust badge and total", () => {
    render(<EmailInvoicesPanel orgId="org-1" />);

    expect(screen.getByText("INV-100")).toBeInTheDocument();
    expect(screen.getAllByText("Verified").length).toBeGreaterThanOrEqual(1);
    expect(screen.getAllByText("$250.00").length).toBeGreaterThanOrEqual(1);
  });

  it("shows the monthly billed vs held split", () => {
    render(<EmailInvoicesPanel orgId="org-1" />);

    expect(screen.getByText("Billed")).toBeInTheDocument();
    expect(screen.getByText("Held for review")).toBeInTheDocument();
    expect(screen.getByText("$950.00")).toBeInTheDocument();
  });

  it("always shows the seats/extra breakdown, even with zero overage", () => {
    // Default mock has billedExtraTotal: 0 — the split must still render.
    render(<EmailInvoicesPanel orgId="org-1" />);

    expect(
      screen.getByText(/Seats \$250\.00 · Extra usage \$0\.00/),
    ).toBeInTheDocument();
  });

  it("breaks the billed total into seats vs extra usage when there is overage", () => {
    useInvoiceSummary.mockReturnValue({
      data: {
        month: "2026-01-01",
        billedTotal: 350,
        billedSeatTotal: 250,
        billedExtraTotal: 100,
        heldTotal: 0,
        invoiceCount: 1,
        currency: "usd",
      },
      isLoading: false,
    });

    render(<EmailInvoicesPanel orgId="org-1" />);

    expect(
      screen.getByText(/Seats \$250\.00 · Extra usage \$100\.00/),
    ).toBeInTheDocument();
  });

  it("navigates to the previous month when the back arrow is clicked", () => {
    render(<EmailInvoicesPanel orgId="org-1" />);

    const now = new Date();
    now.setDate(1);
    now.setMonth(now.getMonth() - 1);
    const expectedMonth = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, "0")}-01`;

    fireEvent.click(screen.getByRole("button", { name: /previous month/i }));

    expect(useInvoiceSummary).toHaveBeenCalledWith("org-1", expectedMonth);
  });

  it("disables the next-month arrow on the current month", () => {
    render(<EmailInvoicesPanel orgId="org-1" />);

    expect(screen.getByRole("button", { name: /next month/i })).toBeDisabled();
  });

  it("offers a verify action on a held invoice", () => {
    const held = { ...invoice, trust: "forwarded" as const, trustedForBilling: false };
    useProviderInvoices.mockReturnValue({ data: [held], isLoading: false });
    useProviderInvoice.mockReturnValue({ data: held, isLoading: false });

    render(<EmailInvoicesPanel orgId="org-1" />);
    fireEvent.click(screen.getByText("INV-100"));

    const verifyBtn = screen.getByRole("button", { name: /mark as verified/i });
    expect(verifyBtn).toBeInTheDocument();
    fireEvent.click(verifyBtn);
    expect(mutate).toHaveBeenCalledWith({ orgId: "org-1", invoiceId: "inv-1" });
  });

  it("expands a row into the traceable detail with a download button", () => {
    render(<EmailInvoicesPanel orgId="org-1" />);

    fireEvent.click(screen.getByText("INV-100"));

    expect(screen.getByText("Original email")).toBeInTheDocument();
    expect(screen.getByText("invoice.pdf")).toBeInTheDocument();
  });

  it("renders the seat tier badge on subscription/proration lines", () => {
    const tiered = {
      ...invoice,
      parsedLines: [
        { kind: "subscription" as const, qty: 2, amount: 250, tier: "premium" as const },
        { kind: "subscription" as const, qty: 5, amount: 125, tier: "standard" as const },
      ],
    };
    useProviderInvoices.mockReturnValue({ data: [tiered], isLoading: false });
    useProviderInvoice.mockReturnValue({ data: tiered, isLoading: false });

    render(<EmailInvoicesPanel orgId="org-1" />);
    fireEvent.click(screen.getByText("INV-100"));

    expect(screen.getByText("Premium")).toBeInTheDocument();
    expect(screen.getByText("Standard")).toBeInTheDocument();
  });
});
