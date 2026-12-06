import { createClient } from "@/lib/supabase/client";
import { useQuery } from "@tanstack/react-query";
import { UserProfile } from "@/types";
import { useFetchAcademicYear, useFetchSemester } from "../users/settings";
import { redact } from "@/lib/utils";
import { logger } from "@/lib/logger";
import {
  captureSupabaseException,
  isSupabaseAbortError,
} from "@/lib/error-handling";

export function useTrackingCount(
  user: Pick<UserProfile, "id" | "username"> | null | undefined,
) {
  const supabase = createClient();
  const { data: semesterData } = useFetchSemester();
  const { data: academicYearData } = useFetchAcademicYear();

  return useQuery<number>({
    queryKey: ["count", user?.username, semesterData, academicYearData],

    queryFn: async () => {
      // getSession() reads the JWT from local storage — no network call.
      // RLS on the tracker table validates the JWT server-side.
      const {
        data: { session },
      } = await supabase.auth.getSession();
      if (!session?.user) return 0;

      // Explicit null checks to prevent race conditions
      if (!semesterData || !academicYearData) {
        return 0;
      }

      const { count, error } = await supabase
        .from("tracker")
        .select("*", { count: "exact", head: true })
        .eq("semester", semesterData)
        .eq("year", academicYearData);

      if (error) {
        if (!isSupabaseAbortError(error)) {
          logger.error("Error fetching count:", error);
          captureSupabaseException(error, {
            tags: {
              type: "tracking_count_fetch_error",
              location: "useTrackingCount/queryFn",
            },
            extra: {
              userId: redact("id", String(user?.id)),
              semester: semesterData,
              year: academicYearData,
            },
          });
        } else {
          logger.dev("Tracking count fetch aborted");
        }

        return 0;
      }

      return count ?? 0;
    },
    enabled: !!user?.username && !!semesterData && !!academicYearData,
    staleTime: 30 * 1000,
    gcTime: 2 * 60 * 1000,
    refetchOnWindowFocus: true,
    refetchOnReconnect: true,
    refetchInterval: 60 * 1000,
  });
}
