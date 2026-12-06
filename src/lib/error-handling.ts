/**
 * Error handling utilities for database constraint violations and other errors
 */

import { Course } from "@/types";
import { PostgrestError } from "@supabase/supabase-js";
import * as Sentry from "@sentry/nextjs";

/**
 * Normalizes any caught error value into a standard Error instance.
 */
export function toError(err: unknown): Error {
  if (err instanceof Error) {
    return err;
  }
  if (typeof err === "string") {
    return new Error(err);
  }
  if (
    err &&
    typeof err === "object" &&
    "message" in err &&
    typeof (err as { message: unknown }).message === "string"
  ) {
    return new Error((err as { message: string }).message);
  }
  return new Error(String(err ?? "Unknown error"));
}

/**
 * Returns true when a Supabase/fetch failure was caused by an aborted request
 * (e.g., component unmount, route change, or browser tab backgrounding).
 */
export function isSupabaseAbortError(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;
  const raw = error as { name?: unknown; message?: unknown };
  const name = typeof raw.name === "string" ? raw.name : "";
  const message = typeof raw.message === "string" ? raw.message : "";
  const lower = message.toLowerCase();
  return (
    name === "AbortError" ||
    lower.includes("aborterror") ||
    lower.includes("fetch is aborted") ||
    lower.includes("the user aborted a request") ||
    lower.includes("signal is aborted")
  );
}

/**
 * Wraps plain PostgREST error objects into a real Error instance preserving
 * Supabase fields (`code`, `details`, `hint`) for clean Sentry serialization.
 */
export function toNormalizedPostgrestError(error: unknown): Error {
  const err = toError(error);
  if (error && typeof error === "object") {
    const pg = error as Partial<PostgrestError>;
    if (
      err.name === "Error" &&
      ("code" in pg || "details" in pg || "hint" in pg)
    ) {
      err.name = "PostgrestError";
    }
    Object.assign(err, error);
  }
  return err;
}

/**
 * Captures non-abort Supabase query/mutation errors to Sentry with normalized
 * Error objects so Sentry does not fall back to "<unknown>".
 */
export function captureSupabaseException(
  error: unknown,
  context?: Parameters<typeof Sentry.captureException>[1],
): Error {
  const normalized = toNormalizedPostgrestError(error);
  if (!isSupabaseAbortError(error)) {
    Sentry.captureException(normalized, context);
  }
  return normalized;
}

/**
 * Centrally managed database constraint hints.
 * These must match the error hints defined in the Supabase/PostgreSQL schema.
 */
export const DB_CONSTRAINTS = {
  DUTY_LEAVE_LIMIT: "Only 5 duty leaves allowed per semester per course",
  DUTY_LEAVE_CODE: "P0001",
} as const;

/**
 * Database error structure returned by Supabase/PostgreSQL
 */
export interface DatabaseError {
  code?: string;
  hint?: string;
  message?: string;
}

function normalizeError(error: unknown): {
  code: string;
  message: string;
  status?: number;
} {
  if (!error || typeof error !== "object") {
    return { code: "", message: "" };
  }

  const pg = error as PostgrestError;
  const raw = error as Record<string, unknown>;

  let code = "";
  if (typeof pg.code === "string") {
    code = pg.code;
  } else if (typeof raw.code === "string") {
    code = raw.code;
  }

  let message = "";
  if (typeof pg.message === "string") {
    message = pg.message;
  } else if (typeof raw.message === "string") {
    message = raw.message;
  }

  let status: number | undefined = undefined;
  if (typeof raw.status === "number") {
    status = raw.status;
  } else if (raw.response && typeof raw.response === "object") {
    const res = raw.response as Record<string, unknown>;
    if (typeof res.status === "number") {
      status = res.status;
    }
  }

  return { code, message, status };
}

function handleSecurityOrUniqueViolation(
  code: string,
  lower: string,
  context: string,
): string | null {
  if (code === "42501" || lower.includes("row-level security")) {
    if (context === "adding course") {
      return "You don't have permission to add courses to this class. Ensure your profile sync is complete.";
    }
    if (context === "attendance") {
      return "Permission denied. You can only modify your own attendance records.";
    }
    return "You don't have permission to perform this action.";
  }

  if (code === "23505") {
    if (context === "adding course") {
      return "This course already exists in your class lineup for this semester.";
    }
    if (context === "attendance") {
      return "A record already exists for this date and session.";
    }
    return "This record already exists.";
  }

  return null;
}

/**
 * Maps Supabase/PostgreSQL errors to human-readable messages.
 * Keeps technical DB details out of user-facing UI.
 */
export function getHumanReadableError(
  error: unknown,
  context: string = "operation",
): string {
  if (!error) return `Failed to complete ${context}`;

  const { code, message, status } = normalizeError(error);
  const lower = message.toLowerCase();

  const violationMsg = handleSecurityOrUniqueViolation(code, lower, context);
  if (violationMsg) return violationMsg;

  // Foreign key violations
  if (code === "23503") {
    return "The related record was not found or has been deleted.";
  }

  // Data type / UUID mismatch
  if (code === "22P02") {
    return "Invalid data format. Please check your input and try again.";
  }

  // Network / timeout
  if (
    message.includes("fetch") ||
    lower.includes("network") ||
    code === "ERR_NETWORK"
  ) {
    return "Connection failed. Please check your internet and try again.";
  }

  // Circuit Breaker (503)
  if (status === 503 || lower.includes("technical issues")) {
    return "Ezygo is down, connection failed";
  }

  // Rate limiting
  if (code === "429" || lower.includes("too many requests") || status === 429) {
    return "Too many requests. Please wait a few moments and try again.";
  }

  return message || `Failed to complete ${context}`;
}

/**
 * Checks if an error is a duty leave constraint violation (P0001 error with specific hint)
 *
 * @param error - The error object to check
 * @returns true if the error is a duty leave constraint violation, false otherwise
 */
export function isDutyLeaveConstraintError(error: unknown): boolean {
  if (!error || typeof error !== "object") return false;

  const errorObj = error as Record<string, unknown>;

  // Check direct error properties
  const isDirectMatch =
    errorObj.code === DB_CONSTRAINTS.DUTY_LEAVE_CODE &&
    errorObj.hint === DB_CONSTRAINTS.DUTY_LEAVE_LIMIT;

  if (isDirectMatch) return true;

  // Check if error is wrapped in a details property or other nested structure
  if (errorObj.details && typeof errorObj.details === "object") {
    const details = errorObj.details as Record<string, unknown>;
    const isNestedMatch =
      details.code === DB_CONSTRAINTS.DUTY_LEAVE_CODE &&
      details.hint === DB_CONSTRAINTS.DUTY_LEAVE_LIMIT;

    if (isNestedMatch) {
      return true;
    }
  }

  // Check error message as fallback
  if (errorObj.message && typeof errorObj.message === "string") {
    return (
      errorObj.message.includes("Maximum") &&
      errorObj.message.includes("Duty Leaves exceeded") &&
      errorObj.code === DB_CONSTRAINTS.DUTY_LEAVE_CODE
    );
  }

  return false;
}

/**
 * Generates a user-friendly error message for duty leave constraint violations
 *
 * @param courseId - The course ID
 * @param coursesData - The courses data object containing course information
 * @returns A user-friendly error message
 */
export function getDutyLeaveErrorMessage(
  courseId: string,
  coursesData?: { courses: Record<string, Course> },
): string {
  const courses = coursesData?.courses;
  const course =
    courses && Object.prototype.hasOwnProperty.call(courses, courseId)
      ? (Reflect.get(courses, courseId) as Course)
      : undefined;
  const courseName = course?.name || `course ${courseId}`;
  return `Cannot add Duty Leave: Maximum of 5 duty leaves per semester exceeded for ${courseName}`;
}
