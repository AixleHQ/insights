import { describe, expect, it } from "vitest";
import { axisWidthForLabels, countTicks, dateTicks, niceTicks } from "./chartTicks";

describe("niceTicks", () => {
  it("returns 0, half and top", () => expect(niceTicks(2.05)).toEqual([0, 1.025, 2.05]));
  it("returns [0] for zero or invalid max", () => {
    expect(niceTicks(0)).toEqual([0]);
    expect(niceTicks(Number.NaN)).toEqual([0]);
  });
  it("rounds to integers when asked", () => expect(niceTicks(5, { integer: true })).toEqual([0, 3, 5]));
});

describe("countTicks", () => {
  it("keeps the domain floor at 1 for all-zero output", () => expect(countTicks(0)).toEqual([0, 1]));
  it("dedupes small tops", () => expect(countTicks(1)).toEqual([0, 1]));
  it("returns integers up to the top value", () => expect(countTicks(10)).toEqual([0, 5, 10]));
});

describe("dateTicks", () => {
  it("is empty for no data", () => expect(dateTicks([])).toEqual([]));
  it("returns one label for one point", () => expect(dateTicks(["Oct 1"])).toEqual(["Oct 1"]));
  it("returns both labels for two points", () => expect(dateTicks(["Oct 1", "Oct 2"])).toEqual(["Oct 1", "Oct 2"]));
  it("returns first, middle and last", () => expect(dateTicks(["a", "b", "c", "d", "e"])).toEqual(["a", "c", "e"]));
});

describe("axisWidthForLabels", () => {
  it("returns the minimum for short labels", () => expect(axisWidthForLabels(["$0.00"], { min: 60 })).toBe(60));
  it("grows for long sub-cent labels", () => {
    expect(axisWidthForLabels(["$0.000002", "$0.000004"], { min: 60 })).toBeGreaterThan(60);
  });
  it("is monotonic in label length", () => {
    const w = (l: string) => axisWidthForLabels([l], { min: 0 });
    expect(w("$0.0042")).toBeLessThan(w("$0.000004"));
  });
  it("falls back to the minimum for no labels or invalid font size", () => {
    expect(axisWidthForLabels([], { min: 64 })).toBe(64);
    expect(axisWidthForLabels(["$1"], { min: 64, fontSize: Number.NaN })).toBe(64);
  });
});
