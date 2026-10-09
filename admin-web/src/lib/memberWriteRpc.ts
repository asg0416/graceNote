/* eslint-disable @typescript-eslint/no-explicit-any */

export type MemberWritePayload = {
    /**
     * Legacy directory id kept only as a nullable display/route alias. It is
     * never sent as the canonical membership id.
     */
    id?: string | null;
    membership_id?: string | null;
    legacy_member_directory_id?: string | null;
    church_id?: string | null;
    department_id?: string | null;
    group_id?: string | null;
    full_name?: string | null;
    phone?: string | null;
    group_name?: string | null;
    role?: string | null;
    role_in_group?: string | null;
    family_name?: string | null;
    spouse_name?: string | null;
    children_info?: string | null;
    birth_date?: string | null;
    wedding_anniversary?: string | null;
    notes?: string | null;
    avatar_url?: string | null;
    profile_id?: string | null;
    person_id?: string | null;
    is_active?: boolean | null;
    starts_at?: string | null;
    ends_at?: string | null;
    update_person_basics?: boolean | null;
    update_department_details?: boolean | null;
    unassign_group?: boolean;
};

export type CanonicalMemberWriteResult = MemberWritePayload & {
    id: string;
    membership_id: string;
    legacy_member_directory_id: string | null;
    full_name: string;
    phone: string | null;
    role_in_group: string;
    is_active: boolean;
};

export type MovePersonMembershipPayload = {
    membershipId: string;
    targetGroupId: string | null;
    targetDepartmentId?: string | null;
    effectiveWeekDate: string;
};

export type CanonicalMembershipMoveResult = {
    id: string;
    membership_id: string;
    person_id: string | null;
    church_id: string | null;
    department_id: string | null;
    group_id: string | null;
    starts_at: string | null;
    ends_at: string | null;
    legacy_member_directory_id: string | null;
    [key: string]: unknown;
};

type RpcClientLike = {
    rpc: (
        functionName: string,
        args?: Record<string, unknown>
    ) => PromiseLike<{ data: any; error: { message?: string } | null }>;
    from?: (table: string) => any;
};

const cleanText = (value: unknown): string | null => {
    if (value === null || value === undefined) return null;
    const text = String(value).trim();
    return text.length > 0 ? text : null;
};

const canonicalResultRow = (data: any) => (
    Array.isArray(data) ? data[0] : data
);

const hasOwnField = (row: any, field: string): boolean => (
    row !== null && row !== undefined && Object.prototype.hasOwnProperty.call(row, field)
);

const rowFieldOr = (row: any, field: string, fallback: unknown): any => (
    hasOwnField(row, field) ? row[field] : fallback
);

const resultIsActive = (row: any, payload: MemberWritePayload): boolean => {
    if (typeof row?.is_active === 'boolean') return row.is_active;
    if (row?.status === 'active') return true;
    if (row?.status === 'inactive' || row?.status === 'ended') return false;
    return payload.is_active !== false;
};

/**
 * Resolve a group name only for a new canonical membership. Existing rows
 * must arrive with an explicit group_id (or deliberately use unassign_group);
 * a legacy directory id is never used as a membership id or group hint.
 */
const resolveCanonicalGroupId = async (
    supabase: RpcClientLike,
    payload: MemberWritePayload,
): Promise<string | null> => {
    if (payload.group_id !== undefined) {
        const explicitGroupId = cleanText(payload.group_id);
        if (payload.unassign_group && explicitGroupId) {
            throw new Error('조를 지정하면서 조 배정을 해제할 수 없습니다.');
        }
        return explicitGroupId;
    }

    // NULL p_group_id preserves an existing membership's group in the RPC.
    // This also prevents a partial legacy-shaped form from changing history.
    if (cleanText(payload.membership_id)) return null;

    const groupName = cleanText(payload.group_name);
    if (!groupName || groupName === '미정' || groupName === '미배정') return null;
    if (!payload.church_id || !payload.department_id) {
        throw new Error('그룹을 확인하려면 교회와 부서가 필요합니다.');
    }
    if (!supabase.from) {
        throw new Error('그룹 정보를 확인할 수 없습니다.');
    }

    const { data, error } = await supabase
        .from('groups')
        .select('id, name')
        .eq('church_id', payload.church_id)
        .eq('department_id', payload.department_id)
        .eq('name', groupName)
        .limit(2);

    if (error) {
        throw new Error(error.message || '그룹 정보를 확인하지 못했습니다.');
    }

    const rows = Array.isArray(data) ? data : [];
    if (rows.length > 1) {
        throw new Error(`'${groupName}' 이름의 조가 여러 개라 저장할 수 없습니다. 교회와 부서를 확인해 주세요.`);
    }
    const groupId = cleanText(rows[0]?.id);
    if (!groupId) {
        throw new Error(`'${groupName}' 조를 찾을 수 없습니다. 조 목록을 새로고침해 주세요.`);
    }
    return groupId;
};

const mapCanonicalMemberWriteResult = (
    data: any,
    payload: MemberWritePayload,
    resolvedGroupId: string | null,
): CanonicalMemberWriteResult => {
    const row = canonicalResultRow(data);
    const membershipId = cleanText(row?.membership_id);
    if (!membershipId) {
        throw new Error('canonical 성도 저장 RPC가 membership_id를 반환하지 않았습니다.');
    }

    const displayName = cleanText(
        hasOwnField(row, 'display_name')
            ? row.display_name
            : (hasOwnField(row, 'full_name') ? row.full_name : payload.full_name),
    ) || '';
    const phone = cleanText(
        hasOwnField(row, 'normalized_phone')
            ? row.normalized_phone
            : (hasOwnField(row, 'phone') ? row.phone : payload.phone),
    );
    const role = cleanText(
        hasOwnField(row, 'role')
            ? row.role
            : (hasOwnField(row, 'role_in_group') ? row.role_in_group : (payload.role_in_group ?? payload.role)),
    ) || 'member';

    return {
        ...payload,
        ...row,
        id: membershipId,
        membership_id: membershipId,
        // The canonical RPC deliberately does not manufacture a legacy
        // pointer. Preserve a known nullable pointer from the snapshot only.
        legacy_member_directory_id: cleanText(
            rowFieldOr(row, 'legacy_member_directory_id', payload.legacy_member_directory_id),
        ),
        church_id: rowFieldOr(row, 'church_id', payload.church_id ?? null),
        department_id: rowFieldOr(row, 'department_id', payload.department_id ?? null),
        group_id: rowFieldOr(row, 'group_id', resolvedGroupId),
        group_name: rowFieldOr(row, 'group_name', payload.group_name ?? null),
        person_id: rowFieldOr(row, 'person_id', payload.person_id ?? null),
        profile_id: hasOwnField(row, 'primary_profile_id')
            ? row.primary_profile_id
            : rowFieldOr(row, 'profile_id', payload.profile_id ?? null),
        full_name: displayName,
        display_name: displayName,
        phone,
        normalized_phone: rowFieldOr(row, 'normalized_phone', phone),
        role,
        role_in_group: role,
        is_active: resultIsActive(row, payload),
        starts_at: rowFieldOr(row, 'starts_at', payload.starts_at ?? null),
        ends_at: rowFieldOr(row, 'ends_at', payload.ends_at ?? null),
        birth_date: rowFieldOr(row, 'birth_date', payload.birth_date ?? null),
        wedding_anniversary: rowFieldOr(row, 'wedding_anniversary', payload.wedding_anniversary ?? null),
        avatar_url: rowFieldOr(row, 'avatar_url', payload.avatar_url ?? null),
        family_name: rowFieldOr(row, 'family_name', payload.family_name ?? null),
        spouse_name: rowFieldOr(row, 'spouse_name', payload.spouse_name ?? null),
        children_info: rowFieldOr(row, 'children_info', payload.children_info ?? null),
        notes: rowFieldOr(row, 'notes', payload.notes ?? null),
    } as CanonicalMemberWriteResult;
};

export const upsertMemberPersonMembership = async (
    supabase: RpcClientLike,
    payload: MemberWritePayload
) : Promise<CanonicalMemberWriteResult> => {
    const membershipId = cleanText(payload.membership_id);
    const legacyId = cleanText(payload.legacy_member_directory_id ?? payload.id);
    if (legacyId && !membershipId && !legacyId.startsWith('temp-')) {
        throw new Error('canonical 저장에는 명부 ID가 아닌 membership_id가 필요합니다.');
    }

    const resolvedGroupId = await resolveCanonicalGroupId(supabase, payload);
    const requestedRole = cleanText(payload.role_in_group ?? payload.role);
    const { data, error } = await supabase.rpc('upsert_canonical_person_membership', {
        p_membership_id: membershipId,
        p_church_id: cleanText(payload.church_id),
        p_department_id: cleanText(payload.department_id),
        p_group_id: resolvedGroupId,
        p_full_name: cleanText(payload.full_name),
        p_phone: cleanText(payload.phone),
        p_role: requestedRole ?? (membershipId ? null : 'member'),
        p_family_name: cleanText(payload.family_name),
        p_spouse_name: cleanText(payload.spouse_name),
        p_children_info: cleanText(payload.children_info),
        p_birth_date: cleanText(payload.birth_date),
        p_wedding_anniversary: cleanText(payload.wedding_anniversary),
        p_notes: cleanText(payload.notes),
        p_avatar_url: cleanText(payload.avatar_url),
        p_profile_id: cleanText(payload.profile_id),
        p_person_id: cleanText(payload.person_id),
        p_is_active: payload.is_active ?? null,
        p_starts_at: cleanText(payload.starts_at),
        p_ends_at: cleanText(payload.ends_at),
        p_update_person_basics: payload.update_person_basics ?? null,
        p_update_department_details: payload.update_department_details ?? null,
        p_unassign_group: payload.unassign_group ?? false,
    });

    if (error) {
        throw new Error(error.message || 'canonical 성도 저장 RPC 실행에 실패했습니다.');
    }

    return mapCanonicalMemberWriteResult(data, payload, resolvedGroupId);
};

/**
 * Move an existing canonical membership through the period-splitting RPC.
 * The RPC returns the newly-created membership; callers must retain that ID
 * for any later move or undo. There is intentionally no legacy fallback or
 * retry with a different effective date. A target department is sent only
 * when supplied so an explicit cross-department unassigned destination can
 * be restored without inferring it from a legacy row.
 */
export const movePersonMembershipToGroup = async (
    supabase: RpcClientLike,
    payload: MovePersonMembershipPayload,
): Promise<CanonicalMembershipMoveResult> => {
    const membershipId = cleanText(payload.membershipId);
    const effectiveWeekDate = cleanText(payload.effectiveWeekDate);
    if (!membershipId) {
        throw new Error('성도 이동에는 membership_id가 필요합니다.');
    }
    if (!effectiveWeekDate) {
        throw new Error('성도 이동에는 적용 주차가 필요합니다.');
    }

    const rpcArgs = {
        p_membership_id: membershipId,
        p_target_group_id: cleanText(payload.targetGroupId),
        p_effective_week_date: effectiveWeekDate,
        ...(payload.targetDepartmentId !== undefined
            ? { p_target_department_id: cleanText(payload.targetDepartmentId) }
            : {}),
    };
    const { data, error } = await supabase.rpc('move_person_membership_to_group', rpcArgs);

    if (error) {
        throw new Error(error.message || '성도 소속 이동 RPC 실행에 실패했습니다.');
    }

    const row = canonicalResultRow(data);
    const returnedMembershipId = cleanText(row?.membership_id ?? row?.id);
    if (!returnedMembershipId) {
        throw new Error('성도 소속 이동 RPC가 새 membership_id를 반환하지 않았습니다.');
    }

    return {
        ...(row || {}),
        id: returnedMembershipId,
        membership_id: returnedMembershipId,
        person_id: row?.person_id ?? null,
        church_id: row?.church_id ?? null,
        department_id: row?.department_id ?? null,
        group_id: row?.group_id ?? null,
        starts_at: row?.starts_at ?? null,
        ends_at: row?.ends_at ?? null,
        legacy_member_directory_id: cleanText(row?.legacy_member_directory_id),
    };
};

export const setPersonDepartmentActiveStatus = async (
    supabase: RpcClientLike,
    payload: {
        personId: string;
        churchId: string;
        departmentId: string;
        isActive: boolean;
        restoreGroupIds?: string[];
    }
) => {
    const { data, error } = payload.isActive && payload.restoreGroupIds
        ? await supabase.rpc('restore_person_department_affiliation', {
            p_person_id: payload.personId,
            p_church_id: payload.churchId,
            p_department_id: payload.departmentId,
            p_group_ids: payload.restoreGroupIds,
        })
        : await supabase.rpc('set_person_department_active_status', {
            p_person_id: payload.personId,
            p_church_id: payload.churchId,
            p_department_id: payload.departmentId,
            p_is_active: payload.isActive,
        });

    if (error) {
        throw new Error(error.message || '부서 소속 활성 상태 변경 RPC 실행에 실패했습니다.');
    }

    return Array.isArray(data)
        ? data.map((row) => row.member_directory_id).filter(Boolean)
        : [];
};
