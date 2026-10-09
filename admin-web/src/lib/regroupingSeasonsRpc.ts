type RpcErrorLike = {
    message?: string;
};

type RpcResult<T> = {
    data: T | null;
    error: RpcErrorLike | null;
};

type RpcClientLike = {
    rpc: <T = unknown>(
        functionName: string,
        args?: Record<string, unknown>
    ) => PromiseLike<RpcResult<T>>;
};

export type CanonicalRegroupingMembershipResult = {
    membership_id: string;
    legacy_member_directory_id: string | null;
};

const assertNoRpcError = (error: RpcErrorLike | null, fallbackMessage: string) => {
    if (error) {
        throw new Error(error.message || fallbackMessage);
    }
};

export const createRegroupingSeason = async (
    supabase: RpcClientLike,
    payload: {
        churchId: string;
        departmentId: string;
        title: string;
        effectiveWeekDate: string;
        endWeekDate?: string | null;
    }
) => {
    const { data, error } = await supabase.rpc<string>('create_regrouping_season', {
        p_church_id: payload.churchId,
        p_department_id: payload.departmentId,
        p_title: payload.title,
        p_effective_week_date: payload.effectiveWeekDate,
        p_end_week_date: payload.endWeekDate || null,
    });

    assertNoRpcError(error, '조편성 계획 생성에 실패했습니다.');
    if (!data) {
        throw new Error('조편성 계획 ID를 받지 못했습니다.');
    }

    return data;
};

export const registerCurrentRegroupingSeason = async (
    supabase: RpcClientLike,
    payload: {
        churchId: string;
        departmentId: string;
        title: string;
        effectiveWeekDate: string;
        endWeekDate?: string | null;
    }
) => {
    const { data, error } = await supabase.rpc<string>('register_current_regrouping_season', {
        p_church_id: payload.churchId,
        p_department_id: payload.departmentId,
        p_title: payload.title,
        p_effective_week_date: payload.effectiveWeekDate,
        p_end_week_date: payload.endWeekDate || null,
    });

    assertNoRpcError(error, '현재 조편성 시즌 등록에 실패했습니다.');
    if (!data) {
        throw new Error('현재 조편성 시즌 ID를 받지 못했습니다.');
    }

    return data;
};

export const saveRegroupingSeasonDraft = async (
    supabase: RpcClientLike,
    payload: {
        seasonId: string;
        groups: Array<Record<string, unknown>>;
        assignments: Array<Record<string, unknown>>;
    }
) => {
    const { data, error } = await supabase.rpc<Array<{
        plan_group_count: number;
        assignment_count: number;
    }>>('save_regrouping_season_draft', {
        p_season_id: payload.seasonId,
        p_groups: payload.groups,
        p_assignments: payload.assignments,
    });

    assertNoRpcError(error, '조편성 계획 저장에 실패했습니다.');

    const first = Array.isArray(data) ? data[0] : null;
    return {
        planGroupCount: first?.plan_group_count ?? 0,
        assignmentCount: first?.assignment_count ?? 0,
    };
};

export const updateRegroupingSeason = async (
    supabase: RpcClientLike,
    payload: {
        seasonId: string;
        title: string;
        effectiveWeekDate: string;
        endWeekDate?: string | null;
    }
) => {
    const { error } = await supabase.rpc('update_regrouping_season', {
        p_season_id: payload.seasonId,
        p_title: payload.title,
        p_effective_week_date: payload.effectiveWeekDate,
        p_end_week_date: payload.endWeekDate || null,
    });

    assertNoRpcError(error, '조편성 계획 정보 수정에 실패했습니다.');
};

export const applyRegroupingSeason = async (
    supabase: RpcClientLike,
    payload: { seasonId: string }
) => {
    const { data, error } = await supabase.rpc('apply_regrouping_season', {
        p_season_id: payload.seasonId,
    });

    assertNoRpcError(error, '조편성 계획 적용에 실패했습니다.');

    return data;
};

/**
 * Save the live regrouping board through the canonical membership RPC.
 * `legacy_member_directory_id` remains a nullable compatibility pointer; the
 * returned `membership_id` is the only identifier used to confirm the write.
 */
export const saveCanonicalRegroupingMemberships = async (
    supabase: RpcClientLike,
    payload: {
        churchId: string;
        departmentId: string;
        groups: Array<Record<string, unknown>>;
        assignments: Array<Record<string, unknown>>;
        effectiveWeekDate?: string | null;
    }
) => {
    const { data, error } = await supabase.rpc<CanonicalRegroupingMembershipResult[]>(
        'save_regrouping_memberships_canonical',
        {
            p_church_id: payload.churchId,
            p_department_id: payload.departmentId,
            p_groups: payload.groups,
            p_assignments: payload.assignments,
            ...(payload.effectiveWeekDate
                ? { p_effective_week_date: payload.effectiveWeekDate }
                : {}),
        },
    );

    assertNoRpcError(error, '정본 조편성 저장에 실패했습니다.');

    const rows = Array.isArray(data) ? data : [];
    if (payload.assignments.length > 0 && rows.some((row) => !row?.membership_id)) {
        throw new Error('정본 조편성 저장 결과에 membership_id가 없습니다.');
    }
    if (payload.assignments.length > 0 && rows.length === 0) {
        throw new Error('정본 조편성 저장 결과를 받지 못했습니다.');
    }

    return rows;
};

export const deletePendingRegroupingSeason = async (
    supabase: RpcClientLike,
    payload: { seasonId: string }
) => {
    const { data, error } = await supabase.rpc<boolean>('delete_pending_regrouping_season', {
        p_season_id: payload.seasonId,
    });

    assertNoRpcError(error, '적용 대기 조편성 계획 삭제에 실패했습니다.');

    return data === true;
};

export const syncCurrentRegroupingSeasonPlanFromLive = async (
    supabase: RpcClientLike,
    payload: { seasonId: string }
) => {
    const { data, error } = await supabase.rpc<Array<{
        plan_group_count: number;
        assignment_count: number;
    }>>('sync_current_regrouping_season_plan_from_live', {
        p_season_id: payload.seasonId,
    });

    assertNoRpcError(error, '현재 시즌 조편성 동기화에 실패했습니다.');

    const first = Array.isArray(data) ? data[0] : null;
    return {
        planGroupCount: first?.plan_group_count ?? 0,
        assignmentCount: first?.assignment_count ?? 0,
    };
};

export const updateCurrentRegroupingGroupPeriods = async (
    supabase: RpcClientLike,
    payload: {
        seasonId: string;
        groups: Array<Record<string, unknown>>;
    }
) => {
    const { data, error } = await supabase.rpc<number>('update_current_regrouping_group_periods', {
        p_season_id: payload.seasonId,
        p_groups: payload.groups,
    });

    assertNoRpcError(error, '현재 시즌 조 활동 기간 보정에 실패했습니다.');

    return typeof data === 'number' ? data : 0;
};
