import { describe, expect, it, vi } from "vitest";
import * as Sentry from "@sentry/nextjs";
import {
  captureSupabaseException,
  DB_CONSTRAINTS,
  getDutyLeaveErrorMessage,
  getHumanReadableError,
  isDutyLeaveConstraintError,
  isSupabaseAbortError,
  toNormalizedPostgrestError,
} from "../error-handling";

vi.mock("@sentry/nextjs", () => ({
  captureException: vi.fn(),
}));

describe("error-handling.ts", () => {
  describe("getHumanReadableError", () => {
    it("returns default message if error is null", () => {
      expect(getHumanReadableError(null, "action")).toBe(
        "Failed to complete action",
      );
      expect(getHumanReadableError(undefined)).toBe(
        "Failed to complete operation",
      );
    });

    it("handles RLS violations", () => {
      const error = {
        code: "42501",
        message: "new row violates row-level security policy",
      };
      expect(getHumanReadableError(error)).toBe(
        "You don't have permission to perform this action.",
      );
      expect(getHumanReadableError(error, "adding course")).toBe(
        "You don't have permission to add courses to this class. Ensure your profile sync is complete.",
      );
      expect(getHumanReadableError(error, "attendance")).toBe(
        "Permission denied. You can only modify your own attendance records.",
      );

      const errorNoCode = { message: "row-level security violation" };
      expect(getHumanReadableError(errorNoCode)).toBe(
        "You don't have permission to perform this action.",
      );
    });

    it("handles unique constraint violations", () => {
      const error = { code: "23505" };
      expect(getHumanReadableError(error)).toBe("This record already exists.");
      expect(getHumanReadableError(error, "adding course")).toBe(
        "This course already exists in your class lineup for this semester.",
      );
      expect(getHumanReadableError(error, "attendance")).toBe(
        "A record already exists for this date and session.",
      );
    });

    it("handles foreign key violations", () => {
      const error = { code: "23503" };
      expect(getHumanReadableError(error)).toBe(
        "The related record was not found or has been deleted.",
      );
    });

    it("handles data type mismatch", () => {
      const error = { code: "22P02" };
      expect(getHumanReadableError(error)).toBe(
        "Invalid data format. Please check your input and try again.",
      );
    });

    it("handles network errors", () => {
      expect(getHumanReadableError({ message: "failed to fetch" })).toBe(
        "Connection failed. Please check your internet and try again.",
      );
      expect(getHumanReadableError({ message: "Network Error" })).toBe(
        "Connection failed. Please check your internet and try again.",
      );
      expect(getHumanReadableError({ code: "ERR_NETWORK", message: "" })).toBe(
        "Connection failed. Please check your internet and try again.",
      );
    });

    it("handles circuit breaker/503 errors", () => {
      expect(getHumanReadableError({ status: 503, message: "" })).toBe(
        "Ezygo is down, connection failed",
      );
      expect(getHumanReadableError({ message: "technical issues" })).toBe(
        "Ezygo is down, connection failed",
      );
      expect(
        getHumanReadableError({ response: { status: 503 }, message: "" }),
      ).toBe("Ezygo is down, connection failed");
    });

    it("handles rate limiting", () => {
      expect(getHumanReadableError({ code: "429", message: "" })).toBe(
        "Too many requests. Please wait a few moments and try again.",
      );
      expect(getHumanReadableError({ status: 429, message: "" })).toBe(
        "Too many requests. Please wait a few moments and try again.",
      );
      expect(getHumanReadableError({ message: "too many requests" })).toBe(
        "Too many requests. Please wait a few moments and try again.",
      );
    });

    it("handles non-object errors", () => {
      expect(getHumanReadableError("some error")).toBe(
        "Failed to complete operation",
      );
    });

    it("returns message if no specific mapping found", () => {
      expect(getHumanReadableError({ message: "Something went wrong" })).toBe(
        "Something went wrong",
      );
    });
  });

  describe("isDutyLeaveConstraintError", () => {
    it("returns false for non-objects", () => {
      expect(isDutyLeaveConstraintError(null)).toBe(false);
      expect(isDutyLeaveConstraintError("error")).toBe(false);
    });

    it("detects direct match", () => {
      const error = {
        code: DB_CONSTRAINTS.DUTY_LEAVE_CODE,
        hint: DB_CONSTRAINTS.DUTY_LEAVE_LIMIT,
      };
      expect(isDutyLeaveConstraintError(error)).toBe(true);
    });

    it("detects nested match", () => {
      const error = {
        details: {
          code: DB_CONSTRAINTS.DUTY_LEAVE_CODE,
          hint: DB_CONSTRAINTS.DUTY_LEAVE_LIMIT,
        },
      };
      expect(isDutyLeaveConstraintError(error)).toBe(true);
    });

    it("detects fallback message match", () => {
      const error = {
        code: DB_CONSTRAINTS.DUTY_LEAVE_CODE,
        message: "Maximum Duty Leaves exceeded for this course",
      };
      expect(isDutyLeaveConstraintError(error)).toBe(true);
    });

    it("returns false for non-matching errors", () => {
      expect(isDutyLeaveConstraintError({ code: "OTHER" })).toBe(false);
      expect(
        isDutyLeaveConstraintError({
          code: DB_CONSTRAINTS.DUTY_LEAVE_CODE,
          message: "wrong message",
        }),
      ).toBe(false);
    });
  });

  describe("getDutyLeaveErrorMessage", () => {
    it("uses course name if available", () => {
      const coursesData = {
        courses: {
          "123": {
            id: "123",
            name: "CS101",
            code: "CS101",
            slug: "cs101",
          } as any,
        },
      };
      expect(getDutyLeaveErrorMessage("123", coursesData)).toContain(
        "exceeded for CS101",
      );
    });

    it("uses course id if name not available", () => {
      expect(getDutyLeaveErrorMessage("456")).toContain(
        "exceeded for course 456",
      );
    });
  });

  describe("Edge cases", () => {
    it("handles error objects with non-string code/message", () => {
      const error = { code: 123, message: true };
      const result = getHumanReadableError(error);
      expect(result).toBe("Failed to complete operation");
    });

    it("handles duty leave check with non-matching details", () => {
      const error = { details: { code: "OTHER" } };
      expect(isDutyLeaveConstraintError(error)).toBe(false);
    });

    it("handles duty leave check with non-matching message", () => {
      const error = {
        code: DB_CONSTRAINTS.DUTY_LEAVE_CODE,
        message: "some other message",
      };
      expect(isDutyLeaveConstraintError(error)).toBe(false);
    });
  });

  describe("Supabase Sentry helpers", () => {
    it("identifies AbortError payloads cleanly", () => {
      expect(
        isSupabaseAbortError({ name: "AbortError", message: "aborted" }),
      ).toBe(true);
      expect(
        isSupabaseAbortError({ message: "AbortError: Fetch is aborted" }),
      ).toBe(true);
      expect(
        isSupabaseAbortError({ code: "42501", message: "RLS violation" }),
      ).toBe(false);
    });

    it("normalizes plain PostgREST objects into Error instances with Sentry fields", () => {
      const normalized = toNormalizedPostgrestError({
        code: "42501",
        message: "permission denied",
        details: "row-level",
        hint: "sign in",
      });
      expect(normalized).toBeInstanceOf(Error);
      expect(normalized.name).toBe("PostgrestError");
      expect(normalized.message).toBe("permission denied");
      expect((normalized as unknown as { code?: string }).code).toBe("42501");
    });

    it("skips Sentry capture on AbortError but captures real errors", () => {
      vi.mocked(Sentry.captureException).mockClear();
      captureSupabaseException({ message: "AbortError: Fetch is aborted" });
      expect(Sentry.captureException).not.toHaveBeenCalled();

      captureSupabaseException({ code: "42501", message: "denied" });
      expect(Sentry.captureException).toHaveBeenCalledTimes(1);
      expect(
        vi.mocked(Sentry.captureException).mock.calls[0]?.[0],
      ).toBeInstanceOf(Error);
    });
  });
});
