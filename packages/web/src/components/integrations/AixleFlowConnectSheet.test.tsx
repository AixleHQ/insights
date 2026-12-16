import { StrictMode } from "react";
import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { render, screen, act, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { AixleFlowConnectSheet } from "./AixleFlowConnectSheet";
import { ApiError } from "@/lib/api";

const apiGet = vi.hoisted(() => vi.fn());
const apiPost = vi.hoisted(() => vi.fn());

vi.mock("@/lib/api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/api")>()),
  api: { get: apiGet, post: apiPost, delete: vi.fn() },
}));

vi.mock("@/contexts/OrgContext", () => ({
  useOrg: () => ({ currentOrg: { id: "org-1", name: "Org", slug: "org" } }),
}));

const NOW = new Date("2026-11-13T10:00:00Z");

function codeResponse(code: string, minutesFromNow = 15) {
  return {
    data: { code, expiresAt: new Date(NOW.getTime() + minutesFromNow * 60_000).toISOString() },
  };
}

function renderSheet(open = true, strict = false) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const tree = (isOpen: boolean) => {
    const el = (
      <QueryClientProvider client={client}>
        <AixleFlowConnectSheet open={isOpen} onOpenChange={vi.fn()} />
      </QueryClientProvider>
    );
    return strict ? <StrictMode>{el}</StrictMode> : el;
  };
  const utils = render(tree(open));
  return { ...utils, setOpen: (o: boolean) => utils.rerender(tree(o)) };
}

describe("AixleFlowConnectSheet", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.useFakeTimers({ toFake: ["setInterval", "clearInterval", "Date"], now: NOW });
    apiGet.mockResolvedValue({ data: [] });
    apiPost.mockResolvedValue(codeResponse("ABCD-2345"));
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  const tick = (ms: number) => act(async () => { await vi.advanceTimersByTimeAsync(ms); });

  it("issues a code on open and shows it with a countdown and the Flow instruction", async () => {
    renderSheet();
    expect(await screen.findByLabelText("Pairing code")).toHaveTextContent("ABCD-2345");
    // The large variant must win over the snippet's base text-xs (class merge), not just be present.
    const codeBlock = screen.getByLabelText("Pairing code");
    expect(codeBlock).toHaveClass("text-2xl");
    expect(codeBlock).not.toHaveClass("text-xs");
    // One line at 375 px: no mid-code wrapping, Copy stacked below the code.
    expect(codeBlock).toHaveClass("whitespace-nowrap", "break-normal", "overflow-x-auto");
    expect(codeBlock).not.toHaveClass("break-all");
    const copy = screen.getByRole("button", { name: "Copy Pairing code" });
    expect(codeBlock.parentElement).toHaveClass("flex-col");
    expect(copy.parentElement).toBe(codeBlock.parentElement);
    expect(codeBlock.compareDocumentPosition(copy) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(apiPost).toHaveBeenCalledWith("/aixle_flow/pairing_codes", {});
    expect(screen.getByText("Expires in 15:00")).toBeInTheDocument();
    expect(screen.getByText(/open Integrations → Insights and enter this code/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Copy Pairing code" })).toBeEnabled();
  });

  it("issues exactly one code per open, even under StrictMode double effects", async () => {
    renderSheet(true, true);
    await screen.findByLabelText("Pairing code");
    await tick(3_000);
    expect(apiPost).toHaveBeenCalledTimes(1);
  });

  it("issues a new code when the sheet is closed and reopened", async () => {
    apiPost
      .mockResolvedValueOnce(codeResponse("AAAA-1111"))
      .mockResolvedValueOnce(codeResponse("BBBB-2222"));
    const { setOpen } = renderSheet();
    expect(await screen.findByLabelText("Pairing code")).toHaveTextContent("AAAA-1111");
    setOpen(false);
    setOpen(true);
    await waitFor(() => expect(screen.getByLabelText("Pairing code")).toHaveTextContent("BBBB-2222"));
    expect(apiPost).toHaveBeenCalledTimes(2);
  });

  it("counts down from the server expiresAt and marks the code expired at zero", async () => {
    apiPost.mockResolvedValue(codeResponse("ABCD-2345", 1));
    renderSheet();
    await screen.findByLabelText("Pairing code");
    await tick(30_000);
    expect(screen.getByText("Expires in 0:30")).toBeInTheDocument();
    // A throttled tab: one late tick must still show the true remaining time.
    vi.setSystemTime(new Date(NOW.getTime() + 45_000));
    await tick(1_000);
    expect(screen.getByText("Expires in 0:14")).toBeInTheDocument();
    await tick(15_000);
    expect(screen.getByText("This code has expired.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Copy Pairing code" })).toBeDisabled();
    expect(screen.getByRole("button", { name: "Generate new code" })).toBeInTheDocument();
    // Expired state keeps the no-wrap stacked layout.
    expect(screen.getByLabelText("Pairing code")).toHaveClass("whitespace-nowrap", "line-through");
  });

  it("copies the pairing code to the clipboard", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    renderSheet();
    await screen.findByLabelText("Pairing code");
    await act(async () => {
      screen.getByRole("button", { name: "Copy Pairing code" }).click();
    });
    expect(writeText).toHaveBeenCalledWith("ABCD-2345");
    expect(screen.getByRole("button", { name: "Copied Pairing code" })).toBeInTheDocument();
  });

  it("Generate new code after expiry issues a second code", async () => {
    apiPost
      .mockResolvedValueOnce(codeResponse("AAAA-1111", 1))
      .mockResolvedValueOnce(codeResponse("BBBB-2222"));
    renderSheet();
    await screen.findByLabelText("Pairing code");
    await tick(61_000);
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    await user.click(screen.getByRole("button", { name: "Generate new code" }));
    await waitFor(() => expect(screen.getByLabelText("Pairing code")).toHaveTextContent("BBBB-2222"));
    expect(apiPost).toHaveBeenCalledTimes(2);
    expect(screen.queryByText("This code has expired.")).not.toBeInTheDocument();
  });

  it.each([
    ["403", new ApiError("Forbidden", 403)],
    ["422", new ApiError("Unprocessable", 422)],
    ["network", new TypeError("Failed to fetch")],
  ])("shows an error with retry and no code when the POST fails (%s)", async (_label, error) => {
    apiPost.mockRejectedValueOnce(error).mockResolvedValueOnce(codeResponse("CCCC-3333"));
    renderSheet();
    expect(await screen.findByRole("alert")).toHaveTextContent("Couldn't generate a pairing code");
    expect(screen.queryByLabelText("Pairing code")).not.toBeInTheDocument();
    const user = userEvent.setup({ advanceTimers: vi.advanceTimersByTime });
    await user.click(screen.getByRole("button", { name: "Try again" }));
    expect(await screen.findByLabelText("Pairing code")).toHaveTextContent("CCCC-3333");
  });

  it("polls the connections list every 5 s only while open", async () => {
    const { setOpen } = renderSheet();
    await screen.findByLabelText("Pairing code");
    const base = apiGet.mock.calls.length;
    await tick(5_000);
    expect(apiGet.mock.calls.length).toBe(base + 1);
    await tick(5_000);
    expect(apiGet.mock.calls.length).toBe(base + 2);
    setOpen(false);
    const afterClose = apiGet.mock.calls.length;
    await tick(20_000);
    expect(apiGet.mock.calls.length).toBe(afterClose);
  });
});
