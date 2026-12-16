import { describe, it, expect } from "vitest";
import { render, screen } from "@/test/utils";
import { AixleFlowSkippedRecords } from "./AixleFlowSkippedRecords";

const at = new Date(Date.now() - 60_000).toISOString();

describe("AixleFlowSkippedRecords", () => {
  it("names the runtime Insights cannot read and the count", () => {
    render(<AixleFlowSkippedRecords skipped={{ lastSkippedAt: at, count: 12, reason: "unsupported_runtime: grok" }} />);

    const status = screen.getByRole("status");
    expect(status).toHaveTextContent("Records from a runtime Insights does not read yet");
    expect(status).toHaveTextContent("12 records not stored · grok");
  });

  it("uses the singular for one record and falls back to the raw reason", () => {
    render(<AixleFlowSkippedRecords skipped={{ lastSkippedAt: at, count: 1, reason: "something_new" }} />);

    expect(screen.getByRole("status")).toHaveTextContent("Records not stored: something_new");
    expect(screen.getByRole("status")).toHaveTextContent("1 record not stored");
  });

  it("renders nothing without skipped records", () => {
    const { container } = render(<AixleFlowSkippedRecords skipped={null} />);

    expect(container).toBeEmptyDOMElement();
  });
});
