export const isUuid = (value: unknown) =>
    typeof value === 'string' &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);

const getDateText = (value: unknown) =>
    typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : null;

const getUuidText = (value: unknown) =>
    typeof value === 'string' && isUuid(value) ? value : null;

export const buildRegroupingSeasonGroupsPayload = (groups: Array<Record<string, unknown>>) =>
    groups.map((group, index) => {
        const id = typeof group.id === 'string' ? group.id : null;
        const planGroupId = typeof group.plan_group_id === 'string' && isUuid(group.plan_group_id)
            ? group.plan_group_id
            : null;
        const sourceGroupId = typeof group.source_group_id === 'string' && isUuid(group.source_group_id)
            ? group.source_group_id
            : !planGroupId && isUuid(id)
                ? id
                : null;

        return {
            id,
            plan_group_id: planGroupId,
            source_group_id: sourceGroupId,
            name: String(group.name || ''),
            color_hex: typeof group.color_hex === 'string' && group.color_hex ? group.color_hex : null,
            sort_order: index,
            leader_person_id: typeof group.leader_person_id === 'string' && isUuid(group.leader_person_id)
                ? group.leader_person_id
                : null,
            starts_week_date: getDateText(group.starts_week_date),
            ends_week_date: getDateText(group.ends_week_date),
            plan_status: group.plan_status === 'ended' ? 'ended' : 'active',
            is_new_member_group: Boolean(group.is_new_member_group),
            climbing_threshold: group.is_new_member_group
                ? Number(group.climbing_threshold || 4)
                : null,
        };
    });

export const buildRegroupingSeasonAssignmentsPayload = (members: Array<Record<string, unknown>>) =>
    members
        .map((member, index) => {
            const personId = typeof member.person_id === 'string' && isUuid(member.person_id)
                ? member.person_id
                : typeof member.phase2_person_id === 'string' && isUuid(member.phase2_person_id)
                    ? member.phase2_person_id
                    : null;

            if (!personId) return null;

            const groupId = typeof member.group_id === 'string' && member.group_id ? member.group_id : null;
            const role = typeof member.role_in_group === 'string' && member.role_in_group
                ? member.role_in_group
                : typeof member.role === 'string' && member.role
                    ? member.role
                    : 'member';

            const changeType = typeof member.plan_change_type === 'string' && member.plan_change_type
                ? member.plan_change_type
                : typeof member.change_type === 'string' && member.change_type
                    ? member.change_type
                    : null;
            const rawPreviousGroupName = typeof member.previous_group_name === 'string' && member.previous_group_name
                ? member.previous_group_name
                : null;
            const sourceGroupName = typeof member.source_membership_group_name === 'string' && member.source_membership_group_name
                ? member.source_membership_group_name
                : null;
            const previousGroupName = changeType === 'removed'
                ? getGroupLabel(rawPreviousGroupName) || getGroupLabel(sourceGroupName) || null
                : rawPreviousGroupName || sourceGroupName || null;
            const sourceMembershipGroupId = getUuidText(member.source_membership_group_id);
            const previousSourceGroupId = getUuidText(member.previous_source_group_id);
            const safePreviousSourceGroupId = changeType === 'added'
                ? null
                : previousSourceGroupId || sourceMembershipGroupId;

            return {
                group_id: groupId,
                plan_group_id: null,
                person_id: personId,
                role_in_group: role,
                sort_order: index,
                change_type: changeType,
                previous_source_group_id: safePreviousSourceGroupId || null,
                previous_group_name: previousGroupName,
                source_membership_id: typeof member.phase2_membership_id === 'string' && isUuid(member.phase2_membership_id)
                    ? member.phase2_membership_id
                    : typeof member.membership_id === 'string' && isUuid(member.membership_id)
                        ? member.membership_id
                        : null,
                source_member_directory_id: typeof member.source_member_directory_id === 'string' && isUuid(member.source_member_directory_id)
                    ? member.source_member_directory_id
                    : null,
                starts_week_date: getDateText(member.starts_week_date),
                ends_week_date: getDateText(member.ends_week_date),
            };
        })
        .filter((assignment): assignment is NonNullable<typeof assignment> => assignment !== null);

export const mergeAppliedSeasonMemberWithLiveMembership = (
    member: Record<string, unknown>,
    liveMember?: Record<string, unknown> | null
) => {
    if (!liveMember) return member;

    return {
        ...member,
        phone: member.phone || liveMember.phone || null,
        group_id: liveMember.group_id || member.group_id || null,
        group_name: liveMember.group_name || member.group_name || null,
        role_in_group: liveMember.role_in_group || member.role_in_group || 'member',
        family_name: member.family_name || liveMember.family_name || null,
        spouse_name: member.spouse_name || liveMember.spouse_name || null,
        children_info: member.children_info || liveMember.children_info || null,
        birth_date: member.birth_date || liveMember.birth_date || null,
        wedding_anniversary: member.wedding_anniversary || liveMember.wedding_anniversary || null,
        notes: member.notes || liveMember.notes || null,
        avatar_url: member.avatar_url || liveMember.avatar_url || null,
        profile_id: member.profile_id || liveMember.profile_id || null,
        phase2_membership_id: liveMember.phase2_membership_id || member.phase2_membership_id || null,
        membership_id: liveMember.membership_id || member.membership_id || null,
        phase2_person_id: member.phase2_person_id || liveMember.phase2_person_id || null,
        person_id: member.person_id || liveMember.person_id || null,
        source_member_directory_id: member.source_member_directory_id || liveMember.source_member_directory_id || null,
        source_membership_group_id: liveMember.source_membership_group_id || null,
        source_membership_group_name: liveMember.source_membership_group_name || null,
        starts_week_date: member.starts_week_date || liveMember.starts_week_date || null,
        ends_week_date: member.ends_week_date ?? liveMember.ends_week_date ?? null,
        plan_change_type: null,
        change_type: null,
        previous_source_group_id: null,
        previous_group_name: null,
    };
};

const getNestedRecord = (value: unknown) => {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return {};
    return value as Record<string, unknown>;
};

const getText = (...values: unknown[]) => {
    for (const value of values) {
        if (typeof value === 'string' && value.trim()) return value;
    }
    return '';
};

const getGroupLabel = (value: unknown) => {
    const label = typeof value === 'string' ? value.trim() : '';
    if (!label || label === '추가 소속') return '';
    return label;
};

export const mapRegroupingSeasonDraftToBoard = ({
    planGroups,
    assignments,
}: {
    planGroups: Array<Record<string, unknown>>;
    assignments: Array<Record<string, unknown>>;
}) => {
    const groups = [...planGroups]
        .sort((left, right) => Number(left.sort_order || 0) - Number(right.sort_order || 0))
        .map(group => {
            const id = String(group.id || '');
            const sourceGroup = getNestedRecord(group.source_group);
            return {
                id,
                plan_group_id: id,
                source_group_id: typeof group.source_group_id === 'string' ? group.source_group_id : null,
                name: String(group.name || ''),
                color_hex: typeof group.color_hex === 'string' && group.color_hex ? group.color_hex : '#4f46e5',
                sort_order: Number(group.sort_order || 0),
                starts_week_date: getDateText(group.starts_week_date),
                ends_week_date: getDateText(group.ends_week_date),
                plan_status: group.plan_status === 'ended' ? 'ended' : 'active',
                is_new_member_group: Boolean(group.is_new_member_group ?? sourceGroup.is_new_member_group),
                climbing_threshold: group.climbing_threshold ?? sourceGroup.climbing_threshold ?? null,
            };
        });

    const members = [...assignments]
        .sort((left, right) => Number(left.sort_order || 0) - Number(right.sort_order || 0))
        .map(assignment => {
            const person = getNestedRecord(assignment.people);
            // New callers attach the canonical view row explicitly. The
            // legacy nested shape remains readable for old saved fixtures,
            // but no page query needs to embed member_directory anymore.
            const canonicalMember = getNestedRecord(assignment.canonical_member);
            const directory = Object.keys(canonicalMember).length > 0
                ? canonicalMember
                : getNestedRecord(assignment.member_directory);
            const sourceMembership = getNestedRecord(assignment.source_membership);
            const sourceMembershipGroup = getNestedRecord(sourceMembership.group);
            const previousSourceGroup = getNestedRecord(assignment.previous_source_group);
            const changeType = getText(assignment.change_type) || null;
            const sourceDirectoryId = typeof assignment.source_member_directory_id === 'string'
                ? assignment.source_member_directory_id
                : typeof sourceMembership.legacy_member_directory_id === 'string'
                    ? sourceMembership.legacy_member_directory_id
                    : null;
            const resolvedSourceGroupName = ['moved', 'removed'].includes(changeType || '')
                ? getText(
                    getGroupLabel(assignment.previous_group_name),
                    getGroupLabel(previousSourceGroup.name),
                    getGroupLabel(sourceMembershipGroup.name),
                    getGroupLabel(directory.group_name),
                )
                : getText(
                    getGroupLabel(sourceMembershipGroup.name),
                    getGroupLabel(previousSourceGroup.name),
                    getGroupLabel(directory.group_name),
                    getGroupLabel(assignment.previous_group_name),
                );
            const resolvedSourceGroupId = ['moved', 'removed'].includes(changeType || '')
                ? getText(assignment.previous_source_group_id, sourceMembership.group_id) || null
                : getText(sourceMembership.group_id, assignment.previous_source_group_id) || null;

            return {
                id: `season-${String(assignment.id || '')}`,
                season_assignment_id: String(assignment.id || ''),
                full_name: getText(directory.full_name, directory.display_name, person.display_name, '이름 없음'),
                phone: getText(directory.phone, directory.normalized_phone, person.normalized_phone),
                group_id: typeof assignment.plan_group_id === 'string' ? assignment.plan_group_id : null,
                role_in_group: typeof assignment.role_in_group === 'string' ? assignment.role_in_group : 'member',
                family_name: getText(directory.family_name) || null,
                spouse_name: getText(directory.spouse_name) || null,
                children_info: getText(directory.children_info) || null,
                birth_date: getText(directory.birth_date) || null,
                wedding_anniversary: getText(directory.wedding_anniversary) || null,
                notes: getText(directory.notes) || null,
                avatar_url: getText(directory.avatar_url) || null,
                profile_id: getText(directory.profile_id) || null,
                is_active: directory.is_active === false ? false : true,
                left_at: getText(directory.left_at) || null,
                person_id: String(assignment.person_id || ''),
                phase2_person_id: String(assignment.person_id || ''),
                phase2_membership_id: typeof assignment.source_membership_id === 'string' ? assignment.source_membership_id : null,
                plan_change_type: changeType,
                previous_source_group_id: getText(assignment.previous_source_group_id) || null,
                previous_group_name: getText(assignment.previous_group_name) || null,
                source_membership_group_id: resolvedSourceGroupId,
                source_membership_group_name: resolvedSourceGroupName || null,
                source_member_directory_id: sourceDirectoryId,
                starts_week_date: getDateText(assignment.starts_week_date),
                ends_week_date: getDateText(assignment.ends_week_date),
            };
        });

    return { groups, members };
};
