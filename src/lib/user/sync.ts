import { logger } from "@/lib/logger";
import { getAdminClient } from "@/lib/supabase/admin";
import { egressFetch, redact } from "@/lib/utils.server";
import { normalizeCourseCode } from "@/lib/utils";
import { decrypt, encrypt } from "@/lib/crypto";
import * as Sentry from "@sentry/nextjs";
import { toError } from "@/lib/error-handling";
import { safeResponseJson } from "@/lib/json";
import { calculateCurrentAcademicInfo } from "@/lib/logic/academic";
import { ezygoProfileSchema, shortTextSchema } from "@/lib/validation/text";

function safeGet(obj: unknown, prop: string): unknown {
  return obj && typeof obj === "object" ? Reflect.get(obj, prop) : undefined;
}

/**
 * Thrown when EzyGo rejects profile sync because the stored EzyGo access token
 * has expired (HTTP 401). Expected user auth state, not an application defect.
 */
export class EzyGoSyncAuthError extends Error {
  constructor(message = "EzyGo token expired (401)") {
    super(message);
    this.name = "EzyGoSyncAuthError";
  }
}

/**
 * Thrown when EzyGo upstream returns a non-OK status (e.g. 5xx, 429, or missing response).
 */
export class EzyGoSyncUpstreamError extends Error {
  constructor(
    message: string,
    public readonly status?: number,
  ) {
    super(message);
    this.name = "EzyGoSyncUpstreamError";
  }
}

const TRANSIENT_UPSTREAM_CODES = new Set([
  "UND_ERR_CONNECT_TIMEOUT",
  "UND_ERR_HEADERS_TIMEOUT",
  "UND_ERR_BODY_TIMEOUT",
  "ETIMEDOUT",
  "ECONNREFUSED",
  "ECONNRESET",
  "ENOTFOUND",
  "EAI_AGAIN",
]);

function isTransientUpstreamNetworkError(err: unknown): boolean {
  const queue: unknown[] = [err];
  const visited = new Set<unknown>();
  while (queue.length > 0) {
    const current = queue.shift();
    if (!current || typeof current !== "object" || visited.has(current)) {
      continue;
    }
    visited.add(current);
    const obj = current as {
      name?: unknown;
      code?: unknown;
      message?: unknown;
      cause?: unknown;
    };
    const name = typeof obj.name === "string" ? obj.name : "";
    const code = typeof obj.code === "string" ? obj.code : "";
    const msg = typeof obj.message === "string" ? obj.message : "";
    if (
      name === "ConnectTimeoutError" ||
      name === "AbortError" ||
      TRANSIENT_UPSTREAM_CODES.has(code) ||
      msg.includes("Connect Timeout Error") ||
      msg.includes("fetch failed")
    ) {
      return true;
    }
    if (obj.cause) {
      queue.push(obj.cause);
    }
  }
  return false;
}

interface EzygoProfileResponse {
  user_id?: string | number;
  username?: string | null;
  email?: string | null;
  mobile?: string | null;
  first_name?: string | null;
  last_name?: string | null;
  full_name?: string | null;
  gender?: string | null;
  sex?: string | null;
  birth_date?: string | null;
  dob?: string | null;
  user?: {
    username?: string | null;
    email?: string | null;
    mobile?: string | null;
    id?: string | number;
  };
}

interface CourseItem {
  id?: string | number;
  code?: string;
  name?: string;
  usersubgroup?: {
    id?: string | number;
    name?: string;
    code?: string;
    academic_semester?: string;
    academic_year?: string;
    /** Stable section-level ID — confirmed constant across semester transitions.
     *  Preferred over usersubgroup.id (semester-scoped) for classes.external_group_id. */
    programme_config_group_id?: string | number;
    usergroup?: {
      id?: string | number;
      /** Programme display name (e.g. "Computer Science and Business Systems") */
      name?: string;
    };
  };
}

/**
 * Helper to safely parse EzyGo responses which may be naked strings or JSON objects.
 */
async function safeEzygoJson<T>(res: Response): Promise<T | null> {
  if (!res.ok) return null;
  try {
    const text = await res.text();
    if (!text || text.trim() === "") return null;
    try {
      return JSON.parse(text);
    } catch {
      // Fallback for naked strings (e.g. "Odd", "2024-25")
      return text as unknown as T;
    }
  } catch (err) {
    logger.warn("safeEzygoJson: failed to read response body:", err);
    return null;
  }
}

async function processCoursesData(coursesRes: Response): Promise<{
  coursesMap: Record<string, CourseItem>;
  coursesList: CourseItem[];
}> {
  let coursesList: CourseItem[] = [];
  const entries: [string, CourseItem][] = [];
  try {
    const parsed = await safeResponseJson<
      { data?: CourseItem[] } | CourseItem[]
    >(coursesRes);
    if (!parsed) return { coursesMap: {}, coursesList: [] };
    coursesList = Array.isArray(parsed)
      ? parsed
      : ((safeGet(parsed, "data") as CourseItem[] | undefined) ?? []);

    if (Array.isArray(coursesList)) {
      for (const c of coursesList) {
        if (c.id) {
          entries.push([String(c.id), c]);
        }
        if (c.code) {
          const normalized = normalizeCourseCode(String(c.code));
          entries.push([normalized, c]);
        }
      }
    }
  } catch (err) {
    logger.error(
      "Sync: Failed to parse courses JSON",
      err instanceof Error ? err : new Error(String(err)),
    );
  }
  return { coursesMap: Object.fromEntries(entries), coursesList };
}

function extractAcademicSettingValue(
  raw: unknown,
  primaryKey: string,
  fallbackKeys: string[] = [],
): string | null {
  if (!raw) return null;
  if (typeof raw !== "object") return String(raw);

  const keysToTry = [primaryKey, "data", "value", ...fallbackKeys];
  for (const k of keysToTry) {
    const val = safeGet(raw, k);
    if (val === undefined || val === null) continue;

    if (typeof val !== "object") return String(val);

    const innerVal = safeGet(val, primaryKey);
    if (innerVal !== undefined && innerVal !== null) return String(innerVal);
  }
  return null;
}

type SemesterType = "even" | "odd";

function normalizeSemester(semVal: unknown): SemesterType | null {
  if (!semVal) return null;
  const semStr = String(semVal).toLowerCase();
  if (semStr.includes("odd") || semStr === "1") {
    return "odd";
  }
  if (semStr.includes("even") || semStr === "2") {
    return "even";
  }
  return null;
}

function resolveAcademicContext(semRaw: unknown, yearRaw: unknown) {
  const semVal = extractAcademicSettingValue(semRaw, "default_semester", [
    "current_semester",
    "current_term",
    "semester",
  ]);
  const yearVal = extractAcademicSettingValue(
    yearRaw,
    "default_academic_year",
    ["current_year", "academic_year", "year"],
  );

  const ezygoAcademicSemester = normalizeSemester(semVal);

  const currentAcademic = calculateCurrentAcademicInfo({
    year: yearVal,
    semester: ezygoAcademicSemester,
  });

  return {
    ezygoAcademicSemester,
    ezygoAcademicYear: yearVal,
    currentAcademic,
  };
}

async function triggerAcademicSelfHeal(
  token: string,
  authId: string,
  ezygoAcademicSemester: string | null,
  ezygoAcademicYear: string | null,
  currentAcademic: { current_semester: string; current_year: string },
): Promise<void> {
  const needsSemesterUpdate =
    !ezygoAcademicSemester ||
    ezygoAcademicSemester !== currentAcademic.current_semester;
  const needsYearUpdate =
    !ezygoAcademicYear || ezygoAcademicYear !== currentAcademic.current_year;

  if (!needsSemesterUpdate && !needsYearUpdate) return;

  logger.info(
    `[sync] Self-healing academic context for ${redact(
      "id",
      authId,
    )}: Setting EzyGo to ${currentAcademic.current_semester} ${currentAcademic.current_year} (current EzyGo: ${ezygoAcademicSemester} ${ezygoAcademicYear})`,
  );

  try {
    if (needsYearUpdate) {
      await egressFetch("user/setting/default_academic_year", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          default_academic_year: currentAcademic.current_year,
        }),
      });
    }
    if (needsSemesterUpdate) {
      await egressFetch("user/setting/default_semester", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          default_semester: currentAcademic.current_semester,
        }),
      });
    }
  } catch (err) {
    logger.warn("[sync] Academic self-heal push failed", err);
  }
}

function cleanClassName(input: string): string {
  return (
    input
      // Remove odd/even
      .replace(/\b(odd|even)\b/gi, "")
      // Remove S1-S8 / s1-s8
      .replace(/\bs[1-8]\b/gi, "")
      // Remove academic year formats:
      // 2025-26
      // 2025-2026
      // 25-26
      .replace(/\b(?:\d{4}-\d{2}|\d{4}-\d{4}|\d{2}-\d{2})\b/g, "")
      // Remove extra spaces
      .replace(/\s+/g, " ")
      .trim()
  );
}

async function upsertManualClass(
  pcg: number | null,
  sem: SemesterType,
  year: string,
  formattedName: string,
): Promise<{ id: string; name: string } | null> {
  const supabaseAdmin = getAdminClient();
  try {
    const upsertPayload: Record<string, unknown> = {
      programme_config_group_id: pcg != null ? Number(pcg) : null,
      sem,
      year,
      name: shortTextSchema.parse(formattedName),
    };

    const { data: newClass, error: upsertErr } = await supabaseAdmin
      .from("classes")
      .upsert(upsertPayload, {
        onConflict: "programme_config_group_id, sem, year, name",
      })
      .select("id, name")
      .single();

    if (upsertErr || !newClass) {
      logger.error(
        "[sync] detectAndSyncClass: Failed to clone/manual-upsert class",
        upsertErr,
      );
      Sentry.captureException(
        toError(upsertErr || "Failed to clone/manual-upsert class"),
        {
          tags: { location: "sync/upsertManualClass" },
        },
      );
      return null;
    }
    return newClass;
  } catch (err) {
    logger.error(
      "[sync] detectAndSyncClass: Exception cloning manual class",
      toError(err),
    );
    Sentry.captureException(toError(err), {
      tags: { location: "sync/upsertManualClassException" },
    });
    return null;
  }
}

async function detectClassWithoutCourses(
  existingUserClassId: string | null | undefined,
  currentAcademic: { current_semester: string; current_year: string },
): Promise<{
  classId: string | null;
  classInfo: { id: string; name: string } | null;
}> {
  if (!existingUserClassId) {
    return { classId: null, classInfo: null };
  }

  const supabaseAdmin = getAdminClient();
  const { data: currentClass, error } = await supabaseAdmin
    .from("classes")
    .select("*")
    .eq("id", existingUserClassId)
    .maybeSingle();

  if (error) {
    logger.error(
      "[sync] detectAndSyncClass: Failed to fetch existing user class",
      error,
    );
    Sentry.captureException(toError(error), {
      tags: { location: "sync/detectClassWithoutCourses" },
    });
  }

  if (!currentClass) {
    return { classId: null, classInfo: null };
  }

  const currentClassId =
    currentClass.id ?? currentClass.class_id ?? existingUserClassId ?? null;
  const currentClassName =
    typeof currentClass.name === "string" && currentClass.name.trim() !== ""
      ? currentClass.name
      : "Class";

  const isCurrentAcademic =
    currentClass.sem === currentAcademic.current_semester &&
    currentClass.year === currentAcademic.current_year;
  if (isCurrentAcademic) {
    return {
      classId: currentClassId,
      classInfo: { id: currentClassId, name: currentClassName },
    };
  }

  const hasNoName =
    typeof currentClass.name !== "string" || currentClass.name.trim() === "";
  if (hasNoName) {
    logger.warn(
      "[sync] detectAndSyncClass: Existing class has no name; keeping current class without cloning",
      {
        classId: currentClassId,
      },
    );
    return {
      classId: currentClassId,
      classInfo: { id: currentClassId, name: currentClassName },
    };
  }

  const pcg = currentClass.programme_config_group_id;
  const sem = normalizeSemester(currentAcademic.current_semester) || "even";
  const year = currentAcademic.current_year;
  const name = cleanClassName(currentClass.name);
  const formattedName = `${name} ${sem} ${year}`.trim().replace(/\s+/g, " ");

  let query = supabaseAdmin
    .from("classes")
    .select("id, name")
    .eq("sem", sem)
    .eq("year", year)
    .eq("name", shortTextSchema.parse(formattedName));

  if (pcg != null) {
    query = query.eq("programme_config_group_id", Number(pcg));
  } else {
    query = query.is("programme_config_group_id", null);
  }

  const { data: matchClasses } = await query;
  const found = matchClasses?.[0];

  if (found) {
    return { classId: found.id, classInfo: { id: found.id, name: found.name } };
  }

  const newClass = await upsertManualClass(pcg, sem, year, formattedName);
  if (newClass) {
    return { classId: newClass.id, classInfo: newClass };
  }

  return { classId: null, classInfo: null };
}

function findCourseWithGroup(
  coursesList: CourseItem[],
): CourseItem | undefined {
  const primary = coursesList.find(
    (c) =>
      (c.usersubgroup?.programme_config_group_id != null ||
        c.usersubgroup?.usergroup?.id != null) &&
      c.usersubgroup?.usergroup?.name != null,
  );
  if (primary) return primary;

  return coursesList.find(
    (c) =>
      c.usersubgroup?.programme_config_group_id != null ||
      c.usersubgroup?.usergroup?.id != null,
  );
}

async function tryUpdateExistingUserClass(
  existingUserClassId: string | null | undefined,
  pcg: number,
  sem: SemesterType,
  year: string,
  externalId: number | null,
  name: string,
): Promise<{ id: string; name: string } | null> {
  if (!existingUserClassId) {
    return null;
  }

  const supabaseAdmin = getAdminClient();
  const { data: userClass, error: fetchUserClassErr } = await supabaseAdmin
    .from("classes")
    .select("*")
    .eq("id", existingUserClassId)
    .maybeSingle();

  if (fetchUserClassErr || !userClass) {
    return null;
  }

  const matchPcg = userClass.programme_config_group_id === pcg;
  const matchTerm = userClass.sem === sem && userClass.year === year;

  if (matchPcg && matchTerm) {
    const updatePayload: Record<string, unknown> = {};
    if (externalId != null) {
      updatePayload.external_group_id = externalId;
    }
    updatePayload.name = name;

    const { error: updateErr } = await supabaseAdmin
      .from("classes")
      .update(updatePayload)
      .eq("id", userClass.id);

    if (updateErr) {
      logger.error(
        "[sync] detectAndSyncClass: Failed to update user's existing class with official EzyGo metadata",
        updateErr,
      );
    }
    return { id: userClass.id, name };
  }

  return null;
}

async function findOrCreateCohortClass(
  pcg: number,
  sem: SemesterType,
  year: string,
  externalId: number | null,
  name: string,
): Promise<{ id: string; name: string } | null> {
  const supabaseAdmin = getAdminClient();

  const { data: existingClasses, error: fetchErr } = await supabaseAdmin
    .from("classes")
    .select("id, name")
    .eq("programme_config_group_id", pcg)
    .eq("sem", sem)
    .eq("year", year)
    .eq("name", name);

  if (fetchErr) {
    logger.error(
      "[sync] detectAndSyncClass: Failed to fetch class by cohort",
      fetchErr,
    );
  }

  const matchedClass = existingClasses?.[0];

  if (matchedClass) {
    if (externalId != null) {
      const { error: updateErr } = await supabaseAdmin
        .from("classes")
        .update({ external_group_id: externalId })
        .eq("id", matchedClass.id);
      if (updateErr) {
        logger.error(
          "[sync] detectAndSyncClass: Failed to update class metadata",
          updateErr,
        );
      }
    }
    return { id: matchedClass.id, name };
  }

  try {
    const upsertPayload: Record<string, unknown> = {
      programme_config_group_id: pcg,
      sem,
      year,
      name,
    };
    if (externalId != null) {
      upsertPayload.external_group_id = externalId;
    }

    const { data: newClass, error: upsertErr } = await supabaseAdmin
      .from("classes")
      .upsert(upsertPayload, {
        onConflict: "programme_config_group_id, sem, year, name",
      })
      .select("id, name")
      .single();

    if (upsertErr || !newClass) {
      logger.error(
        "[sync] detectAndSyncClass: Failed to upsert new class",
        upsertErr,
      );
      return null;
    }
    return newClass;
  } catch (err) {
    logger.error(
      "[sync] detectAndSyncClass: Exception upserting new class",
      err instanceof Error ? err : new Error(String(err)),
    );
    return null;
  }
}

async function syncCohortClass(
  pcg: number,
  sem: SemesterType,
  year: string,
  externalId: number | null,
  name: string,
  existingUserClassId: string | null | undefined,
): Promise<{
  classId: string | null;
  classInfo: { id: string; name: string } | null;
  detectedSem?: SemesterType;
  detectedYear?: string;
}> {
  const existingMatched = await tryUpdateExistingUserClass(
    existingUserClassId,
    pcg,
    sem,
    year,
    externalId,
    name,
  );

  if (existingMatched) {
    return {
      classId: existingMatched.id,
      classInfo: existingMatched,
      detectedSem: sem,
      detectedYear: year,
    };
  }

  const cohortClass = await findOrCreateCohortClass(
    pcg,
    sem,
    year,
    externalId,
    name,
  );
  if (cohortClass) {
    return {
      classId: cohortClass.id,
      classInfo: cohortClass,
      detectedSem: sem,
      detectedYear: year,
    };
  }

  return { classId: null, classInfo: null };
}

async function detectAndSyncClass(
  coursesList: CourseItem[],
  _rolesData: unknown,
  currentAcademic: { current_semester: string; current_year: string },
  existingUserClassId: string | null | undefined,
): Promise<{
  classId: string | null;
  classInfo: { id: string; name: string } | null;
  detectedSem?: SemesterType | null;
  detectedYear?: string | null;
}> {
  if (coursesList.length === 0) {
    return await detectClassWithoutCourses(
      existingUserClassId,
      currentAcademic,
    );
  }

  const courseWithGroup = findCourseWithGroup(coursesList);
  if (courseWithGroup?.usersubgroup) {
    const sub = courseWithGroup.usersubgroup;
    const pcg = sub.programme_config_group_id ?? sub.usergroup?.id ?? null;
    if (pcg != null) {
      const sem =
        normalizeSemester(
          sub.academic_semester || currentAcademic.current_semester,
        ) || "even";
      const year = sub.academic_year || currentAcademic.current_year;
      const externalId = sub.id != null ? Number(sub.id) : null;
      const nameRaw = sub.name && sub.name.trim() !== "" ? sub.name : "Class";
      const name = shortTextSchema.parse(nameRaw);

      logger.info(
        `[sync] detectAndSyncClass: cohort pcg=${pcg} sem=${sem} year=${year} externalId=${externalId} name=${redact(
          "username",
          nameRaw,
        )}`,
      );

      return await syncCohortClass(
        Number(pcg),
        sem,
        year,
        externalId,
        name,
        existingUserClassId,
      );
    }
  }

  return { classId: null, classInfo: null };
}

async function populateCourseCatalogAndMigrateTrackers(
  coursesList: CourseItem[],
  authId: string,
): Promise<void> {
  const supabaseAdmin = getAdminClient();
  const mappings = coursesList
    .filter((c) => c.id !== undefined && c.id !== null && c.code)
    .map((c) => ({
      ezygo_id: String(c.id),
      university_code: normalizeCourseCode(String(c.code)),
      course_name: c.name,
      last_seen_at: new Date().toISOString(),
    }));

  if (mappings.length > 0) {
    const [, trackersRes] = await Promise.all([
      supabaseAdmin
        .from("course_mappings")
        .upsert(mappings, { onConflict: "ezygo_id" }),
      supabaseAdmin.from("tracker").select("course").eq("auth_user_id", authId),
    ]);

    const currentTrackers = trackersRes.data;

    const coursesWithTrackers = new Set(
      currentTrackers?.map((t) => String(t.course)) || [],
    );

    const trackerUpdates = mappings
      .filter((m) => coursesWithTrackers.has(m.ezygo_id))
      .map((m) =>
        supabaseAdmin
          .from("tracker")
          .update({ course: m.university_code })
          .eq("auth_user_id", authId)
          .eq("course", m.ezygo_id),
      );

    if (trackerUpdates.length > 0) {
      await Promise.all(trackerUpdates);
    }
  }
}

async function detectClassAndPopulateCatalog(
  coursesList: CourseItem[],
  rolesData: unknown,
  authId: string,
  currentAcademic: { current_semester: string; current_year: string },
  existingUserClassId: string | null | undefined,
) {
  const [detection] = await Promise.all([
    detectAndSyncClass(
      coursesList,
      rolesData,
      currentAcademic,
      existingUserClassId,
    ),
    populateCourseCatalogAndMigrateTrackers(coursesList, authId),
  ]);
  return detection;
}

interface ExistingUserData {
  first_name?: string | null;
  last_name?: string | null;
  phone?: string | null;
  phone_iv?: string | null;
  gender?: string | null;
  gender_iv?: string | null;
  birth_date?: string | null;
  birth_date_iv?: string | null;
  terms_version?: string | null;
  class_id?: string | null;
  last_synced_at?: string | null;
}

function safeDecryptField(
  iv: string | null | undefined,
  content: string | null | undefined,
): string | null {
  if (!iv || !content) return null;
  try {
    return decrypt({ iv, content });
  } catch {
    return null;
  }
}

function readExistingProfileDecrypted(
  existingUser: ExistingUserData | null | undefined,
) {
  if (!existingUser) {
    return { localGender: null, localBirthDate: null, localPhone: null };
  }
  return {
    localGender: safeDecryptField(existingUser.gender_iv, existingUser.gender),
    localBirthDate: safeDecryptField(
      existingUser.birth_date_iv,
      existingUser.birth_date,
    ),
    localPhone: safeDecryptField(existingUser.phone_iv, existingUser.phone),
  };
}

function resolveMergedProfile(
  existingUser: ExistingUserData | null | undefined,
  ezygoData: EzygoProfileResponse,
) {
  const resolve = (
    local: string | null | undefined,
    remote: string | number | null | undefined,
  ) => {
    if (local && String(local).trim() !== "") return local;
    return remote ? String(remote) : null;
  };

  const { localGender, localBirthDate, localPhone } =
    readExistingProfileDecrypted(existingUser);

  const remoteFirst =
    ezygoData.first_name ||
    (ezygoData.full_name ? ezygoData.full_name.trim().split(" ")[0] : null);
  const remoteLast =
    ezygoData.last_name ||
    (ezygoData.full_name
      ? ezygoData.full_name.trim().split(" ").slice(1).join(" ")
      : null);

  const mergedFirst = resolve(existingUser?.first_name, remoteFirst);
  const mergedLast = resolve(existingUser?.last_name, remoteLast);
  const mergedPhone =
    localPhone || (ezygoData.mobile ?? ezygoData.user?.mobile ?? null);
  const mergedGender = resolve(localGender, ezygoData.gender ?? ezygoData.sex);
  const mergedBirthDate = resolve(
    localBirthDate,
    ezygoData.birth_date ?? ezygoData.dob,
  );

  return {
    mergedFirst,
    mergedLast,
    mergedPhone,
    mergedGender,
    mergedBirthDate,
  };
}

export interface LightSyncResult {
  academic: {
    year: string | null;
    semester: SemesterType | null;
    current_year: string;
    current_semester: string;
  };
}

export interface FullSyncResult extends LightSyncResult {
  id: string;
  class: { id: string; name: string } | null;
  profile: {
    firstName: string | null;
    lastName: string | null;
    username: string | null;
    email: string | null;
    phone: string | null;
    gender: string | null;
    birthDate: string | null;
    lastSyncedAt: string | null;
  };
  courses: Record<string, unknown>;
  terms_version: string | null;
  updated: boolean;
}

export type SyncResult = FullSyncResult | LightSyncResult;

async function fetchAcademicAndProfileData(
  token: string,
  fullSync: boolean,
): Promise<[Response | undefined, unknown, unknown]> {
  if (fullSync) {
    return Promise.all([
      egressFetch("myprofile", {
        headers: { Authorization: `Bearer ${token}` },
        cache: "no-store",
      }),
      egressFetch("user/setting/default_semester", {
        headers: { Authorization: `Bearer ${token}` },
        cache: "no-store",
      }).then(safeEzygoJson),
      egressFetch("user/setting/default_academic_year", {
        headers: { Authorization: `Bearer ${token}` },
        cache: "no-store",
      }).then(safeEzygoJson),
    ]);
  }

  const [semRaw, yearRaw] = await Promise.all([
    egressFetch("user/setting/default_semester", {
      headers: { Authorization: `Bearer ${token}` },
      cache: "no-store",
    }).then(safeEzygoJson),
    egressFetch("user/setting/default_academic_year", {
      headers: { Authorization: `Bearer ${token}` },
      cache: "no-store",
    }).then(safeEzygoJson),
  ]);
  return [undefined, semRaw, yearRaw];
}

async function parseProfileResponse(
  ezygoRes: Response | undefined,
  ezygoId: string,
): Promise<{ ezygoData: EzygoProfileResponse; resolvedEzygoId: string }> {
  if (!ezygoRes || !ezygoRes.ok) {
    if (ezygoRes?.status === 401) {
      throw new EzyGoSyncAuthError();
    }
    throw new EzyGoSyncUpstreamError(
      `EzyGo Profile failed: ${ezygoRes?.status}`,
      ezygoRes?.status,
    );
  }

  const json = await safeResponseJson<
    { data?: EzygoProfileResponse } | EzygoProfileResponse
  >(ezygoRes);
  if (!json) {
    throw new Error(
      `EzyGo Profile returned empty or invalid JSON: ${ezygoRes?.status}`,
    );
  }
  const parsedProfile = ezygoProfileSchema.safeParse(
    safeGet(json, "data") ?? json,
  );
  if (!parsedProfile.success) {
    throw new Error(`EzyGo Profile returned invalid data: ${ezygoRes?.status}`);
  }
  const ezygoData = parsedProfile.data;

  const resolvedEzygoId =
    ezygoId && String(ezygoId).trim() !== ""
      ? String(ezygoId)
      : String(ezygoData.user_id || ezygoData.user?.id || "");

  if (!resolvedEzygoId) {
    throw new Error("Missing EzyGo User ID (local and remote)");
  }

  return { ezygoData, resolvedEzygoId };
}

export async function performProfileSync(
  token: string,
  ezygoId: string,
  authId: string,
  fullSync: false,
  preFetchedExistingUser?: ExistingUserData | null,
): Promise<LightSyncResult>;

export async function performProfileSync(
  token: string,
  ezygoId: string,
  authId: string,
  fullSync?: true,
  preFetchedExistingUser?: ExistingUserData | null,
): Promise<FullSyncResult>;

export async function performProfileSync(
  token: string,
  ezygoId: string,
  authId: string,
  fullSync?: boolean,
  preFetchedExistingUser?: ExistingUserData | null,
): Promise<SyncResult>;

/**
 * Centrally performs a full profile sync from EzyGo to Supabase.
 * Handles Name, Email, Phone, Gender, Birth Date, and Academic Context.
 */
export async function performProfileSync(
  token: string,
  ezygoId: string,
  authId: string,
  fullSync: boolean = true,
  preFetchedExistingUser?: ExistingUserData | null,
): Promise<SyncResult> {
  const supabaseAdmin = getAdminClient();

  try {
    // Step 1: Fetch Profile and Academic Context in parallel
    const [ezygoRes, semRaw, yearRaw] = await fetchAcademicAndProfileData(
      token,
      fullSync,
    );

    const { ezygoAcademicSemester, ezygoAcademicYear, currentAcademic } =
      resolveAcademicContext(semRaw, yearRaw);

    // Step 2: Self-heal academic context if missing, and WAIT for it to finish
    await triggerAcademicSelfHeal(
      token,
      authId,
      ezygoAcademicSemester,
      ezygoAcademicYear,
      currentAcademic,
    );

    if (!fullSync) {
      // Fast path: if only a light sync is requested, we just return the academic context.
      // The backend route only uses `syncResult.academic` in this scenario.
      return {
        academic: {
          year: ezygoAcademicYear,
          semester: ezygoAcademicSemester,
          current_year: currentAcademic.current_year,
          current_semester: currentAcademic.current_semester,
        },
      };
    }

    const { ezygoData, resolvedEzygoId } = await parseProfileResponse(
      ezygoRes,
      ezygoId,
    );

    const existingUser =
      preFetchedExistingUser ??
      (
        await supabaseAdmin
          .from("users")
          .select(
            "first_name, last_name, phone, phone_iv, gender, gender_iv, birth_date, birth_date_iv, terms_version, class_id, last_synced_at",
          )
          .or(`id.eq.${resolvedEzygoId},auth_id.eq.${authId}`)
          .maybeSingle()
      ).data;

    // Step 3: Now fetch courses and roles (which depend on the healed semester)
    const [coursesRes, rolesData] = await Promise.all([
      egressFetch("institutionuser/courses/withusers", {
        headers: { Authorization: `Bearer ${token}` },
        cache: "no-store",
      }),
      egressFetch("institutionuser/myroles", {
        headers: { Authorization: `Bearer ${token}` },
        cache: "no-store",
      }).then(safeResponseJson),
    ]);

    const processed = await processCoursesData(coursesRes);
    const coursesMap = processed.coursesMap;
    const detection = await detectClassAndPopulateCatalog(
      processed.coursesList,
      rolesData,
      authId,
      currentAcademic,
      existingUser?.class_id,
    );
    const classId = detection.classId;
    const classInfo = detection.classInfo;

    const {
      mergedFirst,
      mergedLast,
      mergedPhone,
      mergedGender,
      mergedBirthDate,
    } = resolveMergedProfile(existingUser, ezygoData);

    const encPhone = mergedPhone ? encrypt(mergedPhone) : null;
    const encGender = mergedGender ? encrypt(mergedGender) : null;
    const encBirthDate = mergedBirthDate ? encrypt(mergedBirthDate) : null;

    const upsertUsername =
      ezygoData.username ?? ezygoData.user?.username ?? null;
    const upsertEmail = ezygoData.email ?? ezygoData.user?.email ?? null;

    const upsertData: Record<string, unknown> = {
      id: resolvedEzygoId,
      auth_id: authId,
      username: upsertUsername,
      email: upsertEmail,
      first_name: mergedFirst,
      last_name: mergedLast,
      phone: encPhone?.content ?? null,
      phone_iv: encPhone?.iv ?? null,
      gender: encGender?.content ?? null,
      gender_iv: encGender?.iv ?? null,
      birth_date: encBirthDate?.content ?? null,
      birth_date_iv: encBirthDate?.iv ?? null,
      ezygo_created_at: safeGet(ezygoData, "created_at")
        ? String(safeGet(ezygoData, "created_at"))
        : null,
      class_id: classId || existingUser?.class_id || null,
    };

    if (fullSync) {
      upsertData.last_synced_at = new Date().toISOString();
    }

    const { error: upsertError } = await supabaseAdmin
      .from("users")
      .upsert(upsertData, { onConflict: "id" });

    if (upsertError) {
      throw upsertError;
    }

    return {
      id: resolvedEzygoId,
      class:
        classInfo ||
        (existingUser?.class_id
          ? { id: existingUser.class_id, name: "Class" }
          : null),
      profile: {
        firstName: mergedFirst,
        lastName: mergedLast,
        username: upsertUsername,
        email: upsertEmail,
        phone: mergedPhone,
        gender: mergedGender,
        birthDate: mergedBirthDate,
        lastSyncedAt:
          (upsertData.last_synced_at as string) ||
          existingUser?.last_synced_at ||
          null,
      },
      academic: {
        year: ezygoAcademicYear,
        semester: ezygoAcademicSemester,
        current_year: currentAcademic.current_year,
        current_semester: currentAcademic.current_semester,
      },
      courses: coursesMap,
      terms_version: existingUser?.terms_version ?? null,
      updated: true,
    };
  } catch (err) {
    const isExpectedAuthExpiry = err instanceof EzyGoSyncAuthError;
    const isTransientUpstream =
      err instanceof EzyGoSyncUpstreamError ||
      isTransientUpstreamNetworkError(err);

    if (isExpectedAuthExpiry || isTransientUpstream) {
      logger.warn(
        `Sync skipped/failed (${isExpectedAuthExpiry ? "auth_expired" : "transient_upstream"}) for ${redact("id", authId)}:`,
        err,
      );
    } else {
      logger.error(`Sync error for ${redact("id", authId)}:`, err);
      Sentry.captureException(err, {
        tags: { type: "sync_failed", component: "sync_service" },
        extra: { ezygoId: redact("id", ezygoId), authId: redact("id", authId) },
      });
    }
    throw err;
  }
}
