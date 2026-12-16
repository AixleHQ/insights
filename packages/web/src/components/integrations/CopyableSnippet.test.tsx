import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import { CopyableSnippet } from "./CopyableSnippet";

describe("CopyableSnippet", () => {
  it("keeps the row layout and break-all wrapping by default", () => {
    render(<CopyableSnippet label="API key" value={"sk_live_" + "averylongvalue"} />);
    const value = screen.getByLabelText("API key");
    expect(value).toHaveClass("break-all", "flex-1");
    expect(value.parentElement).not.toHaveClass("flex-col");
    expect(screen.getByRole("button", { name: "Copy API key" })).toHaveClass("shrink-0");
  });

  it("stacks the Copy button below the value when stacked", () => {
    render(<CopyableSnippet label="Code" value="AAAA-1111" stacked />);
    const value = screen.getByLabelText("Code");
    expect(value.parentElement).toHaveClass("flex-col");
    expect(screen.getByRole("button", { name: "Copy Code" })).toHaveClass("w-full");
  });
});
