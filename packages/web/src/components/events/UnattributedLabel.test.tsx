import { describe, it, expect } from "vitest";
import { render, screen } from "@testing-library/react";
import { UnattributedLabel } from "./UnattributedLabel";

describe("UnattributedLabel", () => {
  it("renders only Unattributed when the git author is unknown", () => {
    render(<UnattributedLabel author={null} />);

    expect(screen.getByText("Unattributed")).toBeInTheDocument();
    expect(screen.queryByText(/^git:/)).not.toBeInTheDocument();
  });

  it("adds the git author name as a secondary hint", () => {
    render(<UnattributedLabel author={{ name: "Line Valds", login: "linu-valds" }} />);

    expect(screen.getByText("Unattributed")).toBeInTheDocument();
    const hint = screen.getByText("git: Line Valds");
    expect(hint).toHaveAttribute("title", "No matching organization member");
  });

  it("falls back to the login when the author has no name", () => {
    render(<UnattributedLabel author={{ name: null, login: "linu-valds" }} />);

    expect(screen.getByText("git: linu-valds")).toBeInTheDocument();
  });
});
