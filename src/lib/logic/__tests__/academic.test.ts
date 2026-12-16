import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  calculateCurrentAcademicInfo,
  getAcademicDateRange,
} from "../academic";

describe("calculateCurrentAcademicInfo", () => {
  beforeEach(() => {
    vi.useFakeTimers();
  });

  afterEach(() => {
    vi.useRealTimers();
  });

  it("returns provided metadata if valid", () => {
    const metadata = { year: "2023-24", semester: "Odd" };
    expect(calculateCurrentAcademicInfo(metadata)).toEqual({
      current_semester: "odd",
      current_year: "2023-24",
    });

    const metadata2 = { year: "2023-24", semester: "2" };
    expect(calculateCurrentAcademicInfo(metadata2)).toEqual({
      current_semester: "even",
      current_year: "2023-24",
    });
  });

  it("falls back to current date if metadata is missing or invalid", () => {
    // Mock July 2024 (Odd semester start)
    vi.setSystemTime(new Date(2024, 6, 15)); // July is month 6
    expect(calculateCurrentAcademicInfo()).toEqual({
      current_semester: "odd",
      current_year: "2024-25",
    });

    // Mock March 2025 (Even semester)
    vi.setSystemTime(new Date(2025, 2, 15)); // March is month 2
    expect(calculateCurrentAcademicInfo({})).toEqual({
      current_semester: "even",
      current_year: "2024-25",
    });
  });

  it("should handle numeric semester strings", () => {
    expect(
      calculateCurrentAcademicInfo({ year: "2023-24", semester: "1" }),
    ).toEqual({
      current_year: "2023-24",
      current_semester: "odd",
    });
    expect(
      calculateCurrentAcademicInfo({ year: "2023-24", semester: "2" }),
    ).toEqual({
      current_year: "2023-24",
      current_semester: "even",
    });
  });

  it("should detect semester based on date when metadata is partial or invalid", () => {
    // Test July (Odd)
    vi.setSystemTime(new Date(2023, 6, 1)); // July 1st
    expect(calculateCurrentAcademicInfo()).toEqual({
      current_year: "2023-24",
      current_semester: "odd",
    });

    // Test January (Even)
    vi.setSystemTime(new Date(2024, 0, 1)); // Jan 1st
    expect(calculateCurrentAcademicInfo()).toEqual({
      current_year: "2023-24",
      current_semester: "even",
    });
  });

  it("should fallback to date when metadata semester is invalid", () => {
    vi.setSystemTime(new Date(2023, 6, 1));
    expect(
      calculateCurrentAcademicInfo({ year: "2023-24", semester: "invalid" }),
    ).toEqual({
      current_year: "2023-24",
      current_semester: "odd",
    });
  });

  it("handles normalized semester cases", () => {
    expect(
      calculateCurrentAcademicInfo({ year: "2024-25", semester: "1" })
        .current_semester,
    ).toBe("odd");
    expect(
      calculateCurrentAcademicInfo({ year: "2024-25", semester: "2" })
        .current_semester,
    ).toBe("even");
    expect(
      calculateCurrentAcademicInfo({ year: "2024-25", semester: "random" })
        .current_semester,
    ).toBeDefined(); // Fallback
  });
});

describe("getAcademicDateRange", () => {
  it("allows May through December for Odd semester", () => {
    const range = getAcademicDateRange("odd", "2025-26");
    expect(range).not.toBeNull();
    expect(range!.min).toEqual(new Date(2025, 4, 1));
    expect(range!.max).toEqual(new Date(2025, 11, 31, 23, 59, 59, 999));

    const mayDate = new Date(2025, 4, 15);
    const decDate = new Date(2025, 11, 16);
    expect(mayDate >= range!.min && mayDate <= range!.max).toBe(true);
    expect(decDate >= range!.min && decDate <= range!.max).toBe(true);
  });

  it("allows December through June for Even semester", () => {
    const range = getAcademicDateRange("even", "2025-26");
    expect(range).not.toBeNull();
    expect(range!.min).toEqual(new Date(2025, 11, 1));
    expect(range!.max).toEqual(new Date(2026, 5, 30, 23, 59, 59, 999));

    const decDate = new Date(2025, 11, 16);
    const mayDate = new Date(2026, 4, 15);
    expect(decDate >= range!.min && decDate <= range!.max).toBe(true);
    expect(mayDate >= range!.min && mayDate <= range!.max).toBe(true);
  });

  it("supports numeric semesters, full years, and short years", () => {
    const odd = getAcademicDateRange("1", "2025-2026");
    expect(odd?.min).toEqual(new Date(2025, 4, 1));
    expect(odd?.max).toEqual(new Date(2025, 11, 31, 23, 59, 59, 999));

    const even = getAcademicDateRange("2", "25-26");
    expect(even?.min).toEqual(new Date(2025, 11, 1));
    expect(even?.max).toEqual(new Date(2026, 5, 30, 23, 59, 59, 999));
  });

  it("returns null for missing or invalid inputs", () => {
    expect(getAcademicDateRange(null, "2025-26")).toBeNull();
    expect(getAcademicDateRange("odd", null)).toBeNull();
    expect(getAcademicDateRange("odd", "invalid")).toBeNull();
    expect(getAcademicDateRange("unknown", "2025-26")).toBeNull();
  });
});
