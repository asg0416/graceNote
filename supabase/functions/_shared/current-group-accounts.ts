type Row = Record<string, any>;

function timestamp(value: unknown, boundary: "start" | "end"): number {
  if (typeof value !== "string" || value.length === 0) return Number.NaN;
  if (/^\d{4}-\d{2}-\d{2}$/.test(value)) {
    // Date-only service periods include the stated end date. Represent the
    // exclusive boundary as the next KST midnight so the normal `< end`
    // comparison remains correct at every instant on the end date.
    const parsed = Date.parse(`${value}T00:00:00+09:00`);
    return boundary === "end" ? parsed + 24 * 60 * 60 * 1000 : parsed;
  }
  return Date.parse(value);
}

function isCurrent(membership: Row, group: Row, now: Date): boolean {
  if (membership.status !== "active" || group.is_active !== true) return false;
  const starts = [membership.starts_at, group.active_from]
    .filter(Boolean)
    .map((value) => timestamp(value, "start"));
  const ends = [membership.ends_at, group.ended_at]
    .filter(Boolean)
    .map((value) => timestamp(value, "end"));
  return [...starts, ...ends].every(Number.isFinite)
    && now.getTime() >= Math.max(-Infinity, ...starts)
    && now.getTime() < Math.min(Infinity, ...ends);
}

// Service-role reads must verify identity and church explicitly; there is no RLS fallback.
export async function getCurrentGroupAccounts(
  client: any,
  groupIds: string[],
  options: { leadersOnly?: boolean; includePushPreference?: boolean; now?: Date } = {},
): Promise<Row[]> {
  const ids = [...new Set(groupIds.filter(Boolean))];
  if (!ids.length) return [];
  const { data: groups, error: groupError } = await client.from("groups")
    .select("id,church_id,department_id,is_active,active_from,ended_at").in("id", ids);
  if (groupError) return [];
  const byGroup = new Map<string, Row>((groups || []).filter((g: Row) => ids.includes(g.id)).map((g: Row) => [g.id, g]));
  let query = client.from("memberships")
    .select("person_id,group_id,church_id,department_id,role,status,starts_at,ends_at")
    .in("group_id", ids).eq("status", "active");
  if (options.leadersOnly) query = query.eq("role", "leader");
  const { data: memberships, error: membershipError } = await query;
  if (membershipError) return [];
  const now = options.now ?? new Date();
  const current = (memberships || []).filter((m: Row) => {
    const group = byGroup.get(m.group_id);
    return m.person_id && group && m.church_id === group.church_id
      && m.department_id === group.department_id
      && (!options.leadersOnly || m.role === "leader") && isCurrent(m, group, now);
  });
  const personIds = [...new Set(current.map((m: Row) => m.person_id))];
  if (!personIds.length) return [];
  const { data: accounts, error: accountError } = await client.from("profiles")
    .select(`id,person_id,church_id${options.includePushPreference ? ",push_reminder_enabled" : ""}`)
    .in("person_id", personIds);
  if (accountError) return [];
  const result = new Map<string, Row>();
  for (const m of current) {
    for (const account of accounts || []) {
      if (!account.id || account.person_id !== m.person_id || account.church_id !== m.church_id) continue;
      result.set(`${account.id}:${m.group_id}`, {
        profile_id: account.id, group_id: m.group_id, profiles: account,
      });
    }
  }
  return [...result.values()];
}
