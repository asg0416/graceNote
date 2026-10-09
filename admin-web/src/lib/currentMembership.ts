type Period = { status?: string; starts_at?: string | null; ends_at?: string | null;
    groups?: { active_from?: string | null; ended_at?: string | null } | null };

function timestamp(value: string) {
    // Group start dates are Korean service dates; membership timestamps are instants.
    return new Date(/^\d{4}-\d{2}-\d{2}$/.test(value) ? `${value}T00:00:00+09:00` : value).getTime();
}

export function isMembershipCurrent(membership: Period, now = new Date()) {
    if (membership.status !== 'active') return false;
    const starts = [membership.starts_at, membership.groups?.active_from].filter((v): v is string => Boolean(v)).map(timestamp);
    const ends = [membership.ends_at, membership.groups?.ended_at].filter((v): v is string => Boolean(v)).map(timestamp);
    if ([...starts, ...ends].some(v => !Number.isFinite(v))) return false;
    return now.getTime() >= Math.max(-Infinity, ...starts) && now.getTime() < Math.min(Infinity, ...ends);
}
