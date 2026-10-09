import type { SupabaseClient } from '@supabase/supabase-js';

export const ADMIN_SCOPE_ROLES = [
    'church_admin',
    'department_pastor',
    'department_officer',
] as const;

export type AdminScopeRole = (typeof ADMIN_SCOPE_ROLES)[number];
export type DepartmentAdminScopeRole = Exclude<AdminScopeRole, 'church_admin'>;

export type AdminScopeRow = {
    id: string;
    account_id: string;
    church_id: string;
    department_id: string | null;
    scope_role: AdminScopeRole;
    status: 'active' | 'revoked' | string;
    starts_at: string;
    ends_at: string | null;
    granted_at: string;
    revoked_at: string | null;
};

export type AdminScopeDraft = {
    churchAdmin: boolean;
    departmentIdsByRole: Record<DepartmentAdminScopeRole, string[]>;
};

export type AdminScopeChange = {
    scopeRole: AdminScopeRole;
    departmentId: string | null;
};

type RpcClientLike = Pick<SupabaseClient, 'rpc'>;

const DEPARTMENT_SCOPE_ROLES: DepartmentAdminScopeRole[] = [
    'department_pastor',
    'department_officer',
];

export const ADMIN_SCOPE_ROLE_LABELS: Record<AdminScopeRole, string> = {
    church_admin: '교회 전체 관리자',
    department_pastor: '부서 목회자',
    department_officer: '부서 임원',
};

export function emptyAdminScopeDraft(): AdminScopeDraft {
    return {
        churchAdmin: false,
        departmentIdsByRole: {
            department_pastor: [],
            department_officer: [],
        },
    };
}

function normalizeIds(values: string[]) {
    return [...new Set(values.map((value) => value.trim()).filter(Boolean))].sort();
}

export function isCurrentAdminScope(scope: Pick<AdminScopeRow, 'status' | 'starts_at' | 'ends_at'>, now = new Date()) {
    if (scope.status !== 'active') return false;

    const startsAt = new Date(scope.starts_at).getTime();
    const endsAt = scope.ends_at ? new Date(scope.ends_at).getTime() : null;
    const nowTime = now.getTime();
    return Number.isFinite(startsAt)
        && startsAt <= nowTime
        && (endsAt === null || (Number.isFinite(endsAt) && endsAt > nowTime));
}

export function canManageDepartment(
    scopes: readonly AdminScopeRow[],
    departmentId: string,
    churchId: string,
    now = new Date()
) {
    const normalizedDepartmentId = departmentId.trim();
    const normalizedChurchId = churchId.trim();
    if (!normalizedDepartmentId || !normalizedChurchId) return false;

    return scopes.some((scope) => {
        if (!isCurrentAdminScope(scope, now) || scope.church_id !== normalizedChurchId) return false;
        if (scope.scope_role === 'church_admin') return scope.department_id === null;
        return scope.department_id === normalizedDepartmentId;
    });
}

export function canManageDepartmentSet(
    scopes: readonly AdminScopeRow[],
    departments: ReadonlyArray<{ id: string; church_id: string }>,
    now = new Date()
) {
    return departments.length > 0
        && departments.every((department) => canManageDepartment(scopes, department.id, department.church_id, now));
}

export function filterManagedDepartments<T extends { id: string; church_id: string }>(
    departments: readonly T[],
    scopes: readonly AdminScopeRow[],
    isMaster = false,
    now = new Date()
) {
    if (isMaster) return [...departments];
    return departments.filter((department) => (
        canManageDepartment(scopes, department.id, department.church_id, now)
    ));
}

export function buildAdminScopeDraft(scopes: AdminScopeRow[], now = new Date()): AdminScopeDraft {
    const draft = emptyAdminScopeDraft();

    for (const scope of scopes) {
        if (!isCurrentAdminScope(scope, now)) continue;
        if (scope.scope_role === 'church_admin' && scope.department_id === null) {
            draft.churchAdmin = true;
            continue;
        }
        if (scope.scope_role !== 'church_admin' && scope.department_id) {
            draft.departmentIdsByRole[scope.scope_role] = normalizeIds([
                ...draft.departmentIdsByRole[scope.scope_role],
                scope.department_id,
            ]);
        }
    }

    return draft;
}

export function draftToScopeChanges(draft: AdminScopeDraft): AdminScopeChange[] {
    const changes: AdminScopeChange[] = [];
    if (draft.churchAdmin) {
        changes.push({ scopeRole: 'church_admin', departmentId: null });
    }

    for (const scopeRole of DEPARTMENT_SCOPE_ROLES) {
        for (const departmentId of normalizeIds(draft.departmentIdsByRole[scopeRole] || [])) {
            changes.push({ scopeRole, departmentId });
        }
    }
    return changes;
}

function validateScopeChanges(changes: AdminScopeChange[]) {
    const hasChurchScope = changes.some((change) => change.scopeRole === 'church_admin');
    const departmentIds = new Set<string>();

    for (const change of changes) {
        if (change.scopeRole === 'church_admin') continue;
        if (!change.departmentId) {
            throw new Error('부서 권한에는 부서를 선택해야 합니다.');
        }
        if (departmentIds.has(change.departmentId)) {
            throw new Error('하나의 부서에는 하나의 부서 관리자 역할만 지정할 수 있습니다.');
        }
        departmentIds.add(change.departmentId);
    }

    if (hasChurchScope && departmentIds.size > 0) {
        throw new Error('교회 전체 권한과 부서 권한은 함께 지정할 수 없습니다.');
    }
}

function scopeKey(scopeRole: AdminScopeRole, departmentId: string | null) {
    return `${scopeRole}:${departmentId || '*'}`;
}

export function diffAdminScopeChanges(
    currentScopes: AdminScopeRow[],
    draft: AdminScopeDraft,
    now = new Date()
) {
    const current = currentScopes.filter((scope) => isCurrentAdminScope(scope, now));
    const desired = draftToScopeChanges(draft);
    const currentByKey = new Map(current.map((scope) => [scopeKey(scope.scope_role, scope.department_id), scope]));
    const desiredByKey = new Map(desired.map((scope) => [scopeKey(scope.scopeRole, scope.departmentId), scope]));

    return {
        grants: desired.filter((scope) => !currentByKey.has(scopeKey(scope.scopeRole, scope.departmentId))),
        revokes: current.filter((scope) => !desiredByKey.has(scopeKey(scope.scope_role, scope.department_id))),
    };
}

export function adminScopeErrorMessage(message: string) {
    if (/last church|last full|another full|master/i.test(message)) {
        return '마지막 교회 관리자 권한은 다른 전체 관리자나 master가 지원할 때만 회수할 수 있습니다.';
    }
    if (/permission|privilege|administrator(?:\s+is)?\s+required|not authorized|forbidden|42501/i.test(message)) {
        return '교회 전체 관리자 또는 master만 세부 권한을 변경할 수 있습니다.';
    }
    if (/another church|cross[- ]church|church.*department|department.*church/i.test(message)) {
        return '선택한 계정과 부서가 같은 교회인지 확인해 주세요.';
    }
    if (/approved|pending|target/i.test(message)) {
        return '승인된 관리자 계정만 세부 권한을 지정할 수 있습니다.';
    }
    if (/duplicate|already/i.test(message)) {
        return '이미 반영된 권한입니다. 최신 범위를 다시 불러와 주세요.';
    }
    return '세부 권한을 저장하지 못했습니다. 변경 내용은 유지되므로 다시 시도해 주세요.';
}

export async function saveAdminScopeDraft(
    client: RpcClientLike,
    input: {
        accountId: string;
        churchId: string;
        currentScopes: AdminScopeRow[];
        draft: AdminScopeDraft;
        now?: Date;
    }
) {
    const accountId = input.accountId.trim();
    const churchId = input.churchId.trim();
    if (!accountId || !churchId) throw new Error('계정과 교회 정보를 확인해 주세요.');

    const desiredChanges = draftToScopeChanges(input.draft);
    validateScopeChanges(desiredChanges);
    const { grants, revokes } = diffAdminScopeChanges(input.currentScopes, input.draft, input.now);

    // The replacement RPC validates the complete desired set and performs
    // all grant/revoke work in one database transaction. The local draft is
    // never mutated, so a rejected transaction leaves every choice available
    // for retry.
    const { error } = await client.rpc('replace_account_admin_scopes', {
        p_account_id: accountId,
        p_church_id: churchId,
        p_scopes: desiredChanges.map((change) => ({
            scope_role: change.scopeRole,
            department_id: change.departmentId,
        })),
    });
    if (error) {
        throw new Error(adminScopeErrorMessage([error.code, error.message].filter(Boolean).join(' ')));
    }

    return {
        grantedCount: grants.length,
        revokedCount: revokes.length,
    };
}
