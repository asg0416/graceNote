export function needsPersonReview(rows: readonly { person_id?: string | null }[]): boolean {
    const people = new Set(rows.map((row) => row.person_id));
    return rows.length > 50 || people.size > 1 || people.has(null) || people.has(undefined);
}

interface OnboardingAffiliation {
    membership_id: string;
    legacy_member_directory_id?: string | null;
    person_id: string;
    full_name?: string | null;
    church_id: string;
    department_id?: string | null;
    department_name?: string | null;
    group_id?: string | null;
    group_name?: string | null;
    role_in_group?: string | null;
    membership_state: string;
}

export function toOnboardingMemberships(rows: readonly OnboardingAffiliation[]) {
    const current = rows.filter(row => row.membership_state === 'current');
    const hasGroup = current.some(row => !!row.group_id);
    const distinct = new Map(current
        .filter(row => !hasGroup || !!row.group_id)
        .map(row => [row.membership_id, row]));
    return [...distinct.values()].map(row => ({
        id: row.legacy_member_directory_id ?? null,
        legacy_member_directory_id: row.legacy_member_directory_id ?? null,
        membership_id: row.membership_id,
        person_id: row.person_id,
        full_name: row.full_name,
        church_id: row.church_id,
        department_id: row.department_id,
        group_id: row.group_id,
        group_name: row.group_name,
        role_in_group: row.role_in_group ?? 'member',
        departments: { name: row.department_name },
    })).sort((a, b) => {
        if (a.role_in_group === 'leader' && b.role_in_group !== 'leader') return -1;
        if (a.role_in_group !== 'leader' && b.role_in_group === 'leader') return 1;
        return String(a.group_name ?? '').localeCompare(String(b.group_name ?? ''), 'ko');
    }).slice(0, 10);
}
