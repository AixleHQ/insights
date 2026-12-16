import { render, screen } from "@testing-library/react"
import { AvatarWithBadge } from "./avatar-with-badge"

describe("AvatarWithBadge", () => {
  it("renders the avatar root", () => {
    const { container } = render(<AvatarWithBadge name="Alice Johnson" />)
    expect(container.querySelector('[data-slot="avatar"]')).toBeTruthy()
  })

  it("renders without error when src is provided", () => {
    // Radix Avatar does not mount <img> in jsdom until load; smoke-test the tree.
    // Photo src wiring is covered in avatar-with-badge.photo.test.tsx
    const { container } = render(
      <AvatarWithBadge src="https://example.com/photo.jpg" name="Alice Johnson" />
    )
    expect(container.querySelector('[data-slot="avatar"]')).toBeTruthy()
  })

  it("renders name-based initials in the fallback", () => {
    const { container } = render(<AvatarWithBadge name="Alice Johnson" />)
    const fallback = container.querySelector('[data-slot="avatar-fallback"]')
    expect(fallback?.textContent).toBe("AJ")
  })

  it("applies a hashed chart-color circle to the initials fallback by default", () => {
    const { container } = render(<AvatarWithBadge name="Alice Johnson" />)
    const fallback = container.querySelector('[data-slot="avatar-fallback"]')
    expect(fallback?.className).toMatch(/bg-chart-\d/)
    expect(fallback?.className).toMatch(/text-white/)
  })

  it("can use a muted grey circle when fallbackTone is muted", () => {
    const { container } = render(
      <AvatarWithBadge name="Alice Johnson" fallbackTone="muted" />
    )
    const fallback = container.querySelector('[data-slot="avatar-fallback"]')
    expect(fallback?.className).toMatch(/bg-muted/)
    expect(fallback?.className).toMatch(/text-muted-foreground/)
    expect(fallback?.className).not.toMatch(/bg-chart-/)
  })

  it("falls back to email initials when name is absent", () => {
    const { container } = render(<AvatarWithBadge email="bob@example.com" />)
    const fallback = container.querySelector('[data-slot="avatar-fallback"]')
    expect(fallback?.textContent).toBe("BO")
  })

  it("ignores blank src and shows initials instead", () => {
    const { container } = render(<AvatarWithBadge src="   " name="Alice Johnson" />)
    const fallback = container.querySelector('[data-slot="avatar-fallback"]')
    expect(fallback?.textContent).toBe("AJ")
  })

  it("renders the role badge when badge prop is supplied", () => {
    render(<AvatarWithBadge name="Alice" badge="member" />)
    expect(screen.getByText("member")).toBeTruthy()
  })

  it("does not render a role badge when badge is omitted", () => {
    render(<AvatarWithBadge name="Alice" />)
    expect(screen.queryByText(/member|owner|viewer/i)).toBeNull()
  })

  it("renders without crashing for all size variants", () => {
    const sizes = ["sm", "md", "lg"] as const
    sizes.forEach((size) => {
      const { container } = render(<AvatarWithBadge name="Alice" size={size} />)
      expect(container.querySelector('[data-slot="avatar"]')).toBeTruthy()
    })
  })

  it("applies stacked layout by default", () => {
    const { container } = render(<AvatarWithBadge name="Alice" badge="owner" />)
    expect(container.firstChild).toHaveClass("flex-col")
  })

  it("applies inline layout when layout=inline", () => {
    const { container } = render(
      <AvatarWithBadge name="Alice" badge="owner" layout="inline" />
    )
    expect(container.firstChild).toHaveClass("flex-row")
  })
})
