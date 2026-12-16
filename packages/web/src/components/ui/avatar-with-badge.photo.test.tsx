import type { ComponentProps } from "react"
import { render, screen } from "@testing-library/react"
import { vi } from "vitest"
import { AvatarWithBadge } from "./avatar-with-badge"

// Radix Avatar.Image only mounts <img> after an offscreen preload reports
// "loaded", which never happens in jsdom — render a plain <img> synchronously.
vi.mock("@radix-ui/react-avatar", async () => {
  const actual = await vi.importActual<typeof import("@radix-ui/react-avatar")>(
    "@radix-ui/react-avatar",
  )
  return {
    ...actual,
    Image: (props: ComponentProps<"img">) => <img {...props} />,
  }
})

describe("AvatarWithBadge photo", () => {
  it("displays the photo when src is provided", () => {
    render(
      <AvatarWithBadge src="https://example.com/photo.jpg" name="Alice Johnson" />
    )
    expect(screen.getByRole("img", { name: /Alice Johnson/i })).toHaveAttribute(
      "src",
      "https://example.com/photo.jpg",
    )
  })
})
