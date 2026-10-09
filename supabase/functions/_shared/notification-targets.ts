const DEPARTMENT_SCOPE_ROLES = new Set([
  "department_pastor",
  "department_officer",
]);

type NotificationQueryResult = { data: unknown; error: unknown };
type NotificationQuery = {
  select(fields: string): NotificationQuery;
  eq(field: string, value: string): NotificationQuery;
  then<TResult = NotificationQueryResult>(
    onfulfilled?:
      | ((value: NotificationQueryResult) => TResult | PromiseLike<TResult>)
      | null,
    onrejected?: ((reason: unknown) => TResult | PromiseLike<TResult>) | null,
  ): PromiseLike<TResult>;
};
type NotificationClientLike = {
  from(table: string): NotificationQuery;
};

export type NotificationAdminScope = {
  account_id?: string | null;
  church_id?: string | null;
  department_id?: string | null;
  scope_role?: string | null;
  status?: string | null;
  starts_at?: string | null;
  ends_at?: string | null;
};

export type NotificationAdminProfile = {
  id?: string | null;
  church_id?: string | null;
  role?: string | null;
  admin_status?: string | null;
  is_master?: boolean | null;
  push_reminder_enabled?: boolean | null;
};

function parseTimestamp(value: unknown): number | null {
  if (typeof value !== "string" || value.length === 0) return null;
  const parsed = Date.parse(value);
  return Number.isFinite(parsed) ? parsed : null;
}

/**
 * Returns whether an explicit scope covers a department at the given instant.
 * A church_admin scope is intentionally church-wide; the other two roles are
 * exact department grants. Invalid or expired rows fail closed.
 */
export function notificationScopeCoversDepartment(
  scope: NotificationAdminScope,
  churchId: string,
  departmentId: string,
  now = new Date(),
): boolean {
  if (
    !churchId || !departmentId || scope.church_id !== churchId ||
    scope.status !== "active"
  ) {
    return false;
  }

  const nowMs = now.getTime();
  if (!Number.isFinite(nowMs)) return false;

  const startsAt = parseTimestamp(scope.starts_at);
  const endsAt = parseTimestamp(scope.ends_at);
  if (scope.starts_at != null && startsAt == null) return false;
  if (scope.ends_at != null && endsAt == null) return false;
  if (startsAt != null && nowMs < startsAt) return false;
  if (endsAt != null && nowMs >= endsAt) return false;

  if (scope.scope_role === "church_admin") {
    return scope.department_id == null;
  }
  return DEPARTMENT_SCOPE_ROLES.has(scope.scope_role ?? "") &&
    scope.department_id === departmentId;
}

/**
 * Selects approved canonical administrator profiles for one department.
 * Legacy profile role alone never grants a notification target. Masters are
 * retained as the explicit global-management exception, but remain church
 * isolated.
 */
export function selectNotificationAdminProfiles(
  scopes: NotificationAdminScope[],
  profiles: NotificationAdminProfile[],
  churchId: string,
  departmentId: string,
  now = new Date(),
): NotificationAdminProfile[] {
  const scopedAccountIds = new Set(
    scopes
      .filter((scope) =>
        notificationScopeCoversDepartment(scope, churchId, departmentId, now)
      )
      .map((scope) => scope.account_id)
      .filter((accountId): accountId is string => Boolean(accountId)),
  );

  const selected = profiles.filter((profile) => {
    if (!profile.id || profile.church_id !== churchId) return false;
    if (profile.is_master === true) return true;
    return profile.role === "admin" &&
      profile.admin_status === "approved" &&
      scopedAccountIds.has(profile.id);
  });

  const seen = new Set<string>();
  return selected.filter((profile) => {
    if (!profile.id || seen.has(profile.id)) return false;
    seen.add(profile.id);
    return true;
  });
}

/**
 * Service-role notification reads must apply the same scope and profile
 * checks that can_manage_department() applies to an authenticated caller.
 * Query failures return no administrators rather than falling back to the
 * legacy role=admin department-wide expansion.
 */
export async function getNotificationAdminProfiles(
  client: unknown,
  churchId: string,
  departmentId: string,
  options: { now?: Date; includePushPreference?: boolean } = {},
): Promise<NotificationAdminProfile[]> {
  if (!churchId || !departmentId) return [];

  const db = client as NotificationClientLike;
  const { data: rawScopes, error: scopeError } = await db
    .from("account_admin_scopes")
    .select(
      "account_id,church_id,department_id,scope_role,status,starts_at,ends_at",
    )
    .eq("church_id", churchId)
    .eq("status", "active");
  if (scopeError) return [];
  const scopes = Array.isArray(rawScopes)
    ? rawScopes as NotificationAdminScope[]
    : [];

  const profileSelect = options.includePushPreference
    ? "id,church_id,role,admin_status,is_master,push_reminder_enabled"
    : "id,church_id,role,admin_status,is_master";
  // Read the church slice so an explicit master account remains eligible even
  // though masters do not need a synthetic account_admin_scopes row.
  const { data: rawProfiles, error: profileError } = await db
    .from("profiles")
    .select(profileSelect)
    .eq("church_id", churchId);
  if (profileError) return [];
  const profiles = Array.isArray(rawProfiles)
    ? rawProfiles as NotificationAdminProfile[]
    : [];

  return selectNotificationAdminProfiles(
    scopes,
    profiles,
    churchId,
    departmentId,
    options.now,
  );
}

export async function getNotificationAdminProfileIds(
  client: unknown,
  churchId: string,
  departmentId: string,
  options: { now?: Date } = {},
): Promise<string[]> {
  return (await getNotificationAdminProfiles(
    client,
    churchId,
    departmentId,
    options,
  ))
    .map((profile) => profile.id)
    .filter((id): id is string => Boolean(id));
}

export type WeeklyRecord = {
  group_id?: string | null;
  recorded_group_id?: string | null;
  week_id?: string | null;
  status?: string | null;
};

export type WeeklySubmission = WeeklyRecord & {
  attendance_submitted_at?: string | null;
  prayer_submitted_at?: string | null;
  attendance_submission_kind?: string | null;
  prayer_submission_kind?: string | null;
};

export type WeeklyNotificationGroup = {
  id: string;
  name?: string | null;
  church_id: string;
  department_id?: string | null;
};

export type WeeklyNotificationWeek = {
  id: string;
  church_id: string;
};

export type IncompleteWeeklyGroup = WeeklyNotificationGroup & {
  week_id: string;
  noAttendance: boolean;
  noPrayer: boolean;
  hasDraftOnly: boolean;
};

/** The recorded group owns a submission, including a weekly joint record. */
export function getNotificationRecordGroupId(row: WeeklyRecord): string | null {
  return row.recorded_group_id || row.group_id || null;
}

/**
 * Calculates missing weekly records from the canonical submission markers.
 * A row with a non-null marker is complete even for a `no_meeting` submission.
 * The recorded group owns a legacy/raw row when that field is present, so a
 * joint record with group_id=A and recorded_group_id=B is counted for B.
 */
export function calculateIncompleteWeeklyGroups(
  groups: WeeklyNotificationGroup[],
  weeks: WeeklyNotificationWeek[],
  submissionRows: WeeklySubmission[],
  prayerRows: WeeklyRecord[],
): {
  attendedKeys: Set<string>;
  publishedPrayerKeys: Set<string>;
  draftOnlyKeys: Set<string>;
  incompleteGroups: IncompleteWeeklyGroup[];
} {
  const weekByChurch = new Map<string, string>();
  for (const week of weeks) {
    if (!weekByChurch.has(week.church_id)) {
      weekByChurch.set(week.church_id, week.id);
    }
  }

  const attendedKeys = new Set<string>();
  const publishedPrayerKeys = new Set<string>();
  for (const row of submissionRows) {
    const groupId = getNotificationRecordGroupId(row);
    if (!groupId || !row.week_id) continue;
    const key = `${groupId}:${row.week_id}`;
    if (row.attendance_submitted_at != null) attendedKeys.add(key);
    if (row.prayer_submitted_at != null) publishedPrayerKeys.add(key);
  }

  // Draft details are presentation-only. Completion itself must never fall
  // back to prayer row existence; the submission marker above is authoritative.
  const publishedPrayerRowKeys = new Set<string>();
  const draftPrayerKeys = new Set<string>();
  for (const row of prayerRows) {
    const groupId = getNotificationRecordGroupId(row);
    if (!groupId || !row.week_id) continue;
    const key = `${groupId}:${row.week_id}`;
    if (row.status === "published") publishedPrayerRowKeys.add(key);
    if (row.status === "draft") draftPrayerKeys.add(key);
  }

  const draftOnlyKeys = new Set(
    [...draftPrayerKeys].filter((key) => !publishedPrayerRowKeys.has(key)),
  );
  const incompleteGroups: IncompleteWeeklyGroup[] = [];
  for (const group of groups) {
    const weekId = weekByChurch.get(group.church_id);
    if (!weekId) continue;
    const key = `${group.id}:${weekId}`;
    const noAttendance = !attendedKeys.has(key);
    const noPrayer = !publishedPrayerKeys.has(key);
    if (noAttendance || noPrayer) {
      incompleteGroups.push({
        ...group,
        week_id: weekId,
        noAttendance,
        noPrayer,
        hasDraftOnly: noPrayer && draftOnlyKeys.has(key),
      });
    }
  }

  return { attendedKeys, publishedPrayerKeys, draftOnlyKeys, incompleteGroups };
}
