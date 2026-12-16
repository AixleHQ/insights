import { afterEach, beforeEach, describe, expect, it, vi } from "vitest"
import { screen } from "@testing-library/react"
import { render } from "@/test/utils"
import { ActivityHeatmap } from "./ActivityHeatmap"
import { DEFAULT_DASHBOARD_TIMEZONE, setDashboardTimezone } from "@/lib/display-timezone"

const oneDay = { date: "2025-01-15", count: 10 }

describe("ActivityHeatmap", () => {
  it("renders the label when provided", () => {
    render(
      <ActivityHeatmap
        data={[oneDay]}
        label="24,134 events in the last year"
      />
    )
    expect(screen.getByText("24,134 events in the last year")).toBeInTheDocument()
  })

  it("renders without label gracefully", () => {
    render(<ActivityHeatmap data={[oneDay]} />)
    // Should not throw or crash; legend should still be present
    expect(screen.getByText("Less")).toBeInTheDocument()
    expect(screen.getByText("More")).toBeInTheDocument()
  })

  it("renders the Less/More legend", () => {
    render(<ActivityHeatmap data={[oneDay]} label="1 event in the last year" />)
    expect(screen.getByText("Less")).toBeInTheDocument()
    expect(screen.getByText("More")).toBeInTheDocument()
  })

  it("active cells use the chart heat ramp", () => {
    const { container } = render(
      <ActivityHeatmap data={[oneDay]} label="10 events in the last year" />
    )
    // At least one cell should use a non-empty heat level (Chart Color System token)
    const activeCells = container.querySelectorAll('[class*="bg-chart-heat-"]:not([class*="bg-chart-heat-0"])')
    expect(activeCells.length).toBeGreaterThan(0)
  })

  it("renders grid without errors when data has activity", () => {
    render(
      <ActivityHeatmap data={[oneDay]} label="10 events in the last year" />
    )
    expect(screen.getByText("Less")).toBeInTheDocument()
  })
})

describe("ActivityHeatmap timezone labels", () => {
  beforeEach(() => {
    vi.useFakeTimers()
    vi.setSystemTime(new Date("2026-08-25T18:00:00Z"))
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE)
  })

  afterEach(() => {
    setDashboardTimezone(DEFAULT_DASHBOARD_TIMEZONE)
    vi.useRealTimers()
  })

  it("labels 2026-08-25 as Aug 25 (not Aug 24)", () => {
    render(<ActivityHeatmap data={[{ date: "2026-08-25", count: 4 }]} />)

    expect(screen.getByLabelText(/Aug 25, 2026/)).toBeInTheDocument()
  })

  it("includes the org civil date that is still tomorrow in UTC (Tokyo evening UTC)", () => {
    setDashboardTimezone("Asia/Tokyo")
    vi.setSystemTime(new Date("2026-08-25T22:00:00Z"))
    render(<ActivityHeatmap data={[{ date: "2026-08-26", count: 7 }]} />)

    const cell = screen.getByLabelText(/Aug 26, 2026/)
    expect(cell.className).toMatch(/bg-chart-heat-[1-4]/)
  })

  it("stops the grid at org-today in America/New_York, not UTC toISOString", () => {
    setDashboardTimezone("America/New_York")
    vi.setSystemTime(new Date("2026-08-26T03:00:00Z")) // 23:00 EDT Aug 25
    render(<ActivityHeatmap data={[{ date: "2026-08-25", count: 7 }]} />)

    expect(screen.queryByLabelText(/Aug 26, 2026/)).not.toBeInTheDocument()
    expect(screen.getByLabelText(/Aug 25, 2026/).className).toMatch(/bg-chart-heat-[1-4]/)
  })
})
