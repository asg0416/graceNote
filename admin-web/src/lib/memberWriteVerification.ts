/* eslint-disable @typescript-eslint/no-explicit-any */

type Related<T> = T | T[] | null | undefined;

type PersonRelation = {
    id: string;
    display_name: string | null;
};

type ChurchRelation = {
    id: string;
};

type DepartmentRelation = {
    id: string;
    church_id: string;
};

type GroupRelation = {
    id: string;
    name: string | null;
    church_id: string;
    department_id: string | null;
};

type MembershipRow = {
    id: string;
    legacy_member_directory_id: string | null;
    person_id: string | null;
    church_id: string | null;
    department_id: string | null;
    group_id: string | null;
    role: string | null;
    status: string | null;
    starts_at: string | null;
    ends_at: string | null;
    people: Related<PersonRelation>;
    churches: Related<ChurchRelation>;
    departments: Related<DepartmentRelation>;
    groups: Related<GroupRelation>;
};

type SupabaseLike = {
    from: (table: string) => any;
};

const uniqueIds = (ids: string[]) => (
    Array.from(new Set(ids.filter(Boolean)))
);

const firstRelated = <T>(value: Related<T>): T | null => {
    if (Array.isArray(value)) return value[0] || null;
    return value || null;
};

const formatNames = (rows: MembershipRow[], ids: Set<string>) => {
    const names = Array.from(new Set(rows
        .filter((row) => row.legacy_member_directory_id && ids.has(row.legacy_member_directory_id))
        .map((row) => (
            firstRelated(row.people)?.display_name?.trim()
            || row.person_id
            || row.legacy_member_directory_id
            || '알 수 없는 성도'
        ))));

    if (names.length <= 5) return names.join(', ');
    return `${names.slice(0, 5).join(', ')} 외 ${names.length - 5}명`;
};

export const assertMemberWritePersisted = async (
    supabase: SupabaseLike,
    memberDirectoryIds: string[],
    contextLabel = '성도 저장'
) => {
    const ids = uniqueIds(memberDirectoryIds);
    if (ids.length === 0) return;

    // The caller still receives the historical directory ID from existing
    // write RPCs, but canonical memberships are the only persistence proof.
    const { data: membershipRows, error: membershipError } = await supabase
        .from('memberships')
        .select(`
            id,
            legacy_member_directory_id,
            person_id,
            church_id,
            department_id,
            group_id,
            role,
            status,
            starts_at,
            ends_at,
            people!memberships_person_id_fkey(id, display_name),
            churches!memberships_church_id_fkey(id),
            departments!memberships_department_id_fkey(id, church_id),
            groups!memberships_group_id_fkey(id, name, church_id, department_id)
        `)
        .in('legacy_member_directory_id', ids);

    if (membershipError) throw membershipError;

    const memberships = (membershipRows || []) as MembershipRow[];
    const persistedIds = new Set(memberships
        .map((row) => row.legacy_member_directory_id)
        .filter((id): id is string => typeof id === 'string' && ids.includes(id)));
    const missingIds = ids.filter((id) => !persistedIds.has(id));

    if (missingIds.length > 0) {
        throw new Error(
            `${contextLabel} 후 canonical 소속 기록을 다시 확인하지 못했습니다: ${missingIds.join(', ')}`
        );
    }

    const scopedMemberships = memberships.filter((row) => {
        const legacyId = row.legacy_member_directory_id;
        return typeof legacyId === 'string' && ids.includes(legacyId);
    });
    const missingPersonIds = new Set<string>();
    const missingScopeIds = new Set<string>();

    // Do not filter by status or timestamps: ended and future periods are
    // valid persistence evidence, and a membership may intentionally have no
    // group.  Non-null department/group IDs still need their canonical rows.
    for (const membership of scopedMemberships) {
        const legacyId = membership.legacy_member_directory_id;
        if (!legacyId) continue;

        const person = firstRelated(membership.people);
        const church = firstRelated(membership.churches);
        const department = firstRelated(membership.departments);
        const group = firstRelated(membership.groups);
        const personExists = Boolean(
            membership.person_id
            && person
            && person.id === membership.person_id
        );
        const churchExists = Boolean(
            membership.church_id
            && church
            && church.id === membership.church_id
        );
        const departmentExists = membership.department_id === null
            || Boolean(
                department
                && department.id === membership.department_id
                && department.church_id === membership.church_id
            );
        const groupExists = membership.group_id === null
            || Boolean(
                group
                && group.id === membership.group_id
                && group.church_id === membership.church_id
                && (membership.department_id === null || group.department_id === membership.department_id)
            );

        if (!personExists) missingPersonIds.add(legacyId);
        if (!churchExists || !departmentExists || !groupExists) missingScopeIds.add(legacyId);
    }

    if (missingPersonIds.size === 0 && missingScopeIds.size === 0) {
        return;
    }

    const messages = [
        missingPersonIds.size > 0
            ? `사람 연결 누락: ${formatNames(scopedMemberships, missingPersonIds)}`
            : null,
        missingScopeIds.size > 0
            ? `소속 기록 누락: ${formatNames(scopedMemberships, missingScopeIds)}`
            : null,
    ].filter(Boolean);

    throw new Error(
        `${contextLabel} 후 canonical 사람·소속 저장 결과를 확인하지 못했습니다. ${messages.join(' / ')}`
    );
};
