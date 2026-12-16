import { beforeEach, describe, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import React from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";

// --- Hoisted Mocks ---
const {
  mockUseUser,
  mockUseProfile,
  mockUseTrackingData,
  mockUseTrackingCount,
} = vi.hoisted(() => ({
  mockUseUser: vi.fn(() => ({ data: { id: "123" }, isLoading: false })),
  mockUseProfile: vi.fn(() => ({
    data: { id: "123", username: "test" },
    isLoading: false,
  })),
  mockUseTrackingData: vi.fn(() => ({
    data: [],
    isLoading: false,
    refetch: vi.fn(),
  })),
  mockUseTrackingCount: vi.fn(() => ({
    data: 0,
    isLoading: false,
    refetch: vi.fn(),
  })),
}));

vi.mock("@/hooks/users/user", () => ({ useUser: mockUseUser }));
vi.mock("@/hooks/users/profile", () => ({ useProfile: mockUseProfile }));
vi.mock("@/hooks/tracker/useTrackingData", () => ({
  useTrackingData: mockUseTrackingData,
}));
vi.mock("@/hooks/tracker/useTrackingCount", () => ({
  useTrackingCount: mockUseTrackingCount,
}));

vi.mock("@/hooks/users/settings", () => ({
  useFetchSemester: () => ({ data: "even", isLoading: false }),
  useFetchAcademicYear: () => ({ data: "2024", isLoading: false }),
}));
vi.mock("@/hooks/courses/courses", () => ({
  useFetchCourses: () => ({ data: [], isLoading: false }),
}));
vi.mock("@/hooks/courses/useDisabledCourses", () => ({
  useDisabledCourses: () => ({ isDisabled: () => false }),
}));

const mockEq = () => ({ delete: vi.fn() });
const mockMatch = () => ({ eq: mockEq });

vi.mock("@/lib/supabase/client", () => ({
  createClient: () => ({
    auth: {
      getSession: vi.fn().mockResolvedValue({ data: { session: null } }),
    },
    from: () => ({ match: mockMatch, insert: vi.fn() }),
  }),
}));

import { AttendanceCalendar } from "../attendance-calendar";

const createTestQueryClient = () =>
  new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });

describe("AttendanceCalendar", () => {
  let queryClient: QueryClient;

  beforeEach(() => {
    vi.clearAllMocks();
    queryClient = createTestQueryClient();

    mockUseTrackingData.mockReturnValue({
      data: [],
      isLoading: false,
      refetch: vi.fn().mockResolvedValue({ data: [] }),
    } as unknown as ReturnType<typeof mockUseTrackingData>);

    mockUseTrackingCount.mockReturnValue({
      data: 0,
      isLoading: false,
      refetch: vi.fn().mockResolvedValue({ data: 0 }),
    } as unknown as ReturnType<typeof mockUseTrackingCount>);
  });

  const renderWithProviders = (ui: React.ReactElement) => {
    return render(
      <QueryClientProvider client={queryClient}>{ui}</QueryClientProvider>,
    );
  };

  it("renders correctly", async () => {
    renderWithProviders(
      <AttendanceCalendar
        attendanceData={undefined}
        semester="even"
        year="2025-26"
      />,
    );
    expect(
      await screen.findByRole("heading", { level: 3 }),
    ).toBeInTheDocument();
  });

  it("renders custom DL remarks for an extra event", async () => {
    const eventDateStr = "2026-01-15";

    mockUseTrackingData.mockReturnValue({
      data: [
        {
          course: "42",
          session: "I",
          date: eventDateStr,
          attendance: 225,
          status: "extra",
          semester: "even",
          year: "2025-26",
          remarks: "NSS Camp 2026",
        },
      ],
      isLoading: false,
      refetch: vi.fn(),
    } as unknown as ReturnType<typeof mockUseTrackingData>);

    renderWithProviders(
      <AttendanceCalendar
        attendanceData={undefined}
        semester="even"
        year="2025-26"
      />,
    );
    expect(await screen.findByText("NSS Camp 2026")).toBeInTheDocument();
  });

  it("renders course code for extra attendance event", async () => {
    const eventDateStr = "2026-01-15";

    mockUseTrackingData.mockReturnValue({
      data: [
        {
          course: "GAMAT402",
          session: "I",
          date: eventDateStr,
          attendance: 110,
          status: "extra",
          semester: "even",
          year: "2025-26",
          remarks: "Extra lecture",
        },
      ],
      isLoading: false,
      refetch: vi.fn(),
    } as unknown as ReturnType<typeof mockUseTrackingData>);

    renderWithProviders(
      <AttendanceCalendar
        attendanceData={undefined}
        semester="even"
        year="2025-26"
        coursesData={{
          courses: {
            GAMAT402: {
              id: 999,
              code: "GAMAT402",
              name: "Advanced Applied Mathematics",
            } as any,
          },
        }}
      />,
    );

    expect(await screen.findByText("GAMAT402")).toBeInTheDocument();
  });

  it("renders course code for official attendance report event", async () => {
    const attendanceData = {
      courses: {
        "96661": {
          id: 96661,
          code: "GAMAT301",
          name: "Mathematics For Computer Science",
        },
      },
      sessions: {
        "1": { name: "1st Hour" },
      },
      attendanceTypes: {},
      studentAttendanceData: {
        "20260115": {
          "1": {
            course: "96661",
            session: "1",
            attendance: 110,
          },
        },
      },
      attendanceDatesArray: {},
    } as any;

    renderWithProviders(
      <AttendanceCalendar
        attendanceData={attendanceData}
        semester="even"
        year="2025-26"
      />,
    );

    expect(await screen.findByText("GAMAT301")).toBeInTheDocument();
  });

  it("allows December dates during Even semester", async () => {
    const attendanceData = {
      courses: {
        "96661": {
          id: 96661,
          code: "GAMAT401",
          name: "Discrete Mathematics",
        },
      },
      sessions: {
        "1": { name: "1st Hour" },
      },
      attendanceTypes: {},
      studentAttendanceData: {
        "20251216": {
          "1": {
            course: "96661",
            session: "1",
            attendance: 110,
          },
        },
      },
      attendanceDatesArray: {},
    } as any;

    renderWithProviders(
      <AttendanceCalendar
        attendanceData={attendanceData}
        semester="even"
        year="2025-26"
      />,
    );

    const decBtn = await screen.findByRole("button", {
      name: /December 16, 2025/i,
    });
    expect(decBtn).not.toBeDisabled();
    expect(await screen.findByText("GAMAT401")).toBeInTheDocument();
  });

  it("allows May dates during Odd semester", async () => {
    const attendanceData = {
      courses: {
        "96662": {
          id: 96662,
          code: "GAMAT302",
          name: "Early Odd Course",
        },
      },
      sessions: {
        "1": { name: "1st Hour" },
      },
      attendanceTypes: {},
      studentAttendanceData: {
        "20250515": {
          "1": {
            course: "96662",
            session: "1",
            attendance: 110,
          },
        },
      },
      attendanceDatesArray: {},
    } as any;

    renderWithProviders(
      <AttendanceCalendar
        attendanceData={attendanceData}
        semester="odd"
        year="2025-26"
      />,
    );

    const mayBtn = await screen.findByRole("button", {
      name: /May 15, 2025/i,
    });
    expect(mayBtn).not.toBeDisabled();
    expect(await screen.findByText("GAMAT302")).toBeInTheDocument();
  });
});
