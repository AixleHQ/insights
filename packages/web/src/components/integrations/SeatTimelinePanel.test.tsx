import { describe, it, expect, vi, beforeEach } from "vitest";
import { render, screen } from "@/test/utils";
import { SeatTimelinePanel } from "./SeatTimelinePanel";

const useSeatTimeline = vi.fn();

vi.mock("@/hooks/useApi", () => ({
  useSeatTimeline: (...args: unknown[]) => useSeatTimeline(...args),
}));

describe("SeatTimelinePanel", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("renders the reconstructed seats and per-event rows", () => {
    useSeatTimeline.mockReturnValue({
      data: {
        finalSeats: 12,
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
          {
            invoiceId: "inv-2",
            receivedAt: "2026-02-10T00:00:00Z",
            kind: "seat_proration",
            seatsBefore: 10,
            delta: 2,
            seatsAfter: 12,
            consistent: true,
          },
        ],
      },
      isLoading: false,
    });

    render(<SeatTimelinePanel orgId="org-1" />);

    expect(screen.getByText(/Current seats: 12/)).toBeInTheDocument();
    expect(screen.getByText("+2")).toBeInTheDocument();
  });

  it("renders the tier breakdown for total and per-event seats", () => {
    useSeatTimeline.mockReturnValue({
      data: {
        finalSeats: 145,
        finalSeatsByTier: { premium: 28, standard: 117 },
        consistent: true,
        entries: [
          {
            invoiceId: "inv-1",
            receivedAt: "2026-01-10T00:00:00Z",
            kind: "subscription",
            seatsBefore: 0,
            delta: 143,
            seatsAfter: 143,
            seatsAfterByTier: { premium: 28, standard: 115 },
            consistent: true,
          },
          {
            invoiceId: "inv-2",
            receivedAt: "2026-02-10T00:00:00Z",
            kind: "seat_proration",
            seatsBefore: 143,
            delta: 2,
            seatsAfter: 145,
            seatsAfterByTier: { premium: 28, standard: 117 },
            consistent: true,
          },
        ],
      },
      isLoading: false,
    });

    render(<SeatTimelinePanel orgId="org-1" />);

    expect(screen.getByText(/Current seats: 145/)).toBeInTheDocument();
    // Total (145) and the last event both read "28 Premium · 117 Standard".
    expect(screen.getAllByText(/28 Premium · 117 Standard/)).toHaveLength(2);
    expect(screen.getByText(/28 Premium · 115 Standard/)).toBeInTheDocument();
  });

  it("flags an inconsistent history", () => {
    useSeatTimeline.mockReturnValue({
      data: {
        finalSeats: 5,
        consistent: false,
        entries: [
          {
            invoiceId: "inv-1",
            receivedAt: "2026-01-10T00:00:00Z",
            kind: "seat_proration",
            seatsBefore: 0,
            delta: -3,
            seatsAfter: 5,
            consistent: false,
          },
        ],
      },
      isLoading: false,
    });

    render(<SeatTimelinePanel orgId="org-1" />);

    expect(screen.getByText(/History gap detected/)).toBeInTheDocument();
  });

  it("shows an empty state with no history", () => {
    useSeatTimeline.mockReturnValue({
      data: { finalSeats: 0, consistent: true, entries: [] },
      isLoading: false,
    });

    render(<SeatTimelinePanel orgId="org-1" />);

    expect(screen.getByText(/No seat history yet/)).toBeInTheDocument();
  });
});
