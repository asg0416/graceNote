import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import {
    buildAdminScopeDraft,
    canManageDepartment,
    canManageDepartmentSet,
    diffAdminScopeChanges,
    emptyAdminScopeDraft,
    filterManagedDepartments,
    isCurrentAdminScope,
    saveAdminScopeDraft,
    type AdminScopeDraft,
    type AdminScopeRow,
} from './adminScopes.ts';

const now = new Date('2026-09-09T00:00:00.000Z');

function scope(overrides: Partial<AdminScopeRow>): AdminScopeRow {
    return {
        id: 'scope-default',
        account_id: 'account-1',
        church_id: 'church-1',
        department_id: null,
        scope_role: 'church_admin',
        status: 'active',
        starts_at: '2026-09-01T00:00:00.000Z',
        ends_at: null,
        granted_at: '2026-09-01T00:00:00.000Z',
        revoked_at: null,
        ...overrides,
    };
}

test('현재 scope를 교회 전체와 여러 부서 역할 초안으로 표현한다', () => {
    const draft = buildAdminScopeDraft([
        scope({ id: 'scope-church' }),
        scope({
            id: 'scope-pastor-a',
            department_id: 'dept-a',
            scope_role: 'department_pastor',
        }),
        scope({
            id: 'scope-pastor-b',
            department_id: 'dept-b',
            scope_role: 'department_pastor',
        }),
        scope({
            id: 'scope-expired',
            department_id: 'dept-old',
            scope_role: 'department_officer',
            ends_at: '2026-09-08T23:59:59.000Z',
        }),
    ], now);

    assert.deepEqual(draft, {
        churchAdmin: true,
        departmentIdsByRole: {
            department_pastor: ['dept-a', 'dept-b'],
            department_officer: [],
        },
    });
    assert.equal(isCurrentAdminScope(scope({ starts_at: '2026-09-10T00:00:00.000Z' }), now), false);
});

test('졸업 권한은 현재 같은 교회의 담당 부서에만 적용한다', () => {
    const scopes = [
        scope({ id: 'scope-a', church_id: 'church-1', department_id: 'dept-a', scope_role: 'department_pastor' }),
        scope({ id: 'scope-b', church_id: 'church-1', department_id: 'dept-b', scope_role: 'department_officer' }),
        scope({ id: 'scope-expired', church_id: 'church-1', department_id: 'dept-c', scope_role: 'department_officer', ends_at: '2026-09-08T23:59:59.000Z' }),
        scope({ id: 'scope-revoked', church_id: 'church-1', department_id: 'dept-d', scope_role: 'department_pastor', status: 'revoked' }),
        scope({ id: 'scope-other-church', church_id: 'church-2', department_id: 'dept-e', scope_role: 'department_pastor' }),
    ];

    assert.equal(canManageDepartment(scopes, 'dept-a', 'church-1', now), true);
    assert.equal(canManageDepartment(scopes, 'dept-b', 'church-1', now), true);
    assert.equal(canManageDepartment(scopes, 'dept-c', 'church-1', now), false);
    assert.equal(canManageDepartment(scopes, 'dept-d', 'church-1', now), false);
    assert.equal(canManageDepartment(scopes, 'dept-e', 'church-1', now), false);
    assert.deepEqual(filterManagedDepartments([
        { id: 'dept-a', church_id: 'church-1' },
        { id: 'dept-b', church_id: 'church-1' },
        { id: 'dept-c', church_id: 'church-1' },
    ], scopes, false, now).map((department) => department.id), ['dept-a', 'dept-b']);
});

test('인수에는 모든 목적 부서 권한이 필요하고 출발 부서 권한만으로는 부족하다', () => {
    const scopes = [scope({ department_id: 'source-dept', scope_role: 'department_pastor' })];
    const destination = { id: 'destination-dept', church_id: 'church-1' };

    assert.equal(canManageDepartment(scopes, 'source-dept', 'church-1', now), true);
    assert.equal(canManageDepartmentSet(scopes, [destination], now), false);
    assert.equal(canManageDepartmentSet(scopes, [], now), false);
    assert.equal(canManageDepartmentSet([
        ...scopes,
        scope({ id: 'destination-scope', department_id: 'destination-dept', scope_role: 'department_officer' }),
    ], [destination], now), true);
    assert.equal(canManageDepartmentSet([
        ...scopes,
        scope({ id: 'destination-scope', department_id: 'destination-dept', scope_role: 'department_officer' }),
    ], [destination, { id: 'other-dept', church_id: 'church-1' }], now), false);
});

test('교회 전체 관리자는 같은 교회의 모든 부서를 관리하지만 다른 교회 범위로 확장되지 않는다', () => {
    const scopes = [scope({ id: 'church-scope', department_id: null, scope_role: 'church_admin' })];

    assert.equal(canManageDepartment(scopes, 'dept-a', 'church-1', now), true);
    assert.equal(canManageDepartment(scopes, 'dept-a', 'church-2', now), false);
    assert.deepEqual(filterManagedDepartments([
        { id: 'dept-a', church_id: 'church-1' },
        { id: 'dept-b', church_id: 'church-1' },
        { id: 'dept-c', church_id: 'church-2' },
    ], scopes, false, now).map((department) => department.id), ['dept-a', 'dept-b']);
    assert.deepEqual(filterManagedDepartments([
        { id: 'dept-a', church_id: 'church-1' },
        { id: 'dept-c', church_id: 'church-2' },
    ], [], true, now).map((department) => department.id), ['dept-a', 'dept-c']);
});

test('초안 차이는 새 scope를 먼저 부여하고 빠진 scope를 회수한다', () => {
    const current = [
        scope({
            id: 'scope-old',
            department_id: 'dept-old',
            scope_role: 'department_officer',
        }),
    ];
    const draft: AdminScopeDraft = {
        ...emptyAdminScopeDraft(),
        departmentIdsByRole: {
            department_pastor: [' dept-new ', 'dept-new'],
            department_officer: [],
        },
    };

    const changes = diffAdminScopeChanges(current, draft, now);
    assert.deepEqual(changes.grants, [{
        scopeRole: 'department_pastor',
        departmentId: 'dept-new',
    }]);
    assert.deepEqual(changes.revokes.map((row) => row.id), ['scope-old']);
});

test('scope 교체 RPC는 전체 초안을 한 번에 보내고 입력 초안을 바꾸지 않는다', async () => {
    const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
    const client = {
        rpc: async (name: string, args: Record<string, unknown>) => {
            calls.push({ name, args });
            return { data: null, error: null };
        },
    } as unknown as SupabaseClient;
    const draft: AdminScopeDraft = {
        churchAdmin: false,
        departmentIdsByRole: {
            department_pastor: ['dept-new'],
            department_officer: ['dept-other'],
        },
    };
    const before = structuredClone(draft);

    const result = await saveAdminScopeDraft(client, {
        accountId: ' account-1 ',
        churchId: ' church-1 ',
        currentScopes: [scope({
            id: 'scope-old',
            department_id: 'dept-old',
            scope_role: 'department_officer',
        })],
        draft,
        now,
    });

    assert.deepEqual(result, { grantedCount: 2, revokedCount: 1 });
    assert.deepEqual(calls, [{
        name: 'replace_account_admin_scopes',
        args: {
            p_account_id: 'account-1',
            p_church_id: 'church-1',
            p_scopes: [
                { scope_role: 'department_pastor', department_id: 'dept-new' },
                { scope_role: 'department_officer', department_id: 'dept-other' },
            ],
        },
    }]);
    assert.deepEqual(draft, before);
});

test('scope 저장 오류는 한국어 안내를 반환하고 초안을 유지한다', async () => {
    const client = {
        rpc: async () => ({
            data: null,
            error: { message: 'last church management scope' },
        }),
    } as unknown as SupabaseClient;
    const draft: AdminScopeDraft = {
        churchAdmin: false,
        departmentIdsByRole: {
            department_pastor: [],
            department_officer: [],
        },
    };
    const before = structuredClone(draft);

    await assert.rejects(
        saveAdminScopeDraft(client, {
            accountId: 'account-1',
            churchId: 'church-1',
            currentScopes: [scope({ id: 'scope-last' })],
            draft,
            now,
        }),
        /마지막 교회 관리자 권한/
    );
    assert.deepEqual(draft, before);
});

test('교회 전체와 부서 범위 혼합은 RPC 전에 거부하고 초안을 유지한다', async () => {
    let rpcCalls = 0;
    const client = {
        rpc: async () => {
            rpcCalls += 1;
            return { data: null, error: null };
        },
    } as unknown as SupabaseClient;
    const draft: AdminScopeDraft = {
        churchAdmin: true,
        departmentIdsByRole: {
            department_pastor: ['dept-a'],
            department_officer: [],
        },
    };
    const before = structuredClone(draft);

    await assert.rejects(
        saveAdminScopeDraft(client, {
            accountId: 'account-1',
            churchId: 'church-1',
            currentScopes: [],
            draft,
            now,
        }),
        /함께 지정할 수 없습니다/
    );
    assert.equal(rpcCalls, 0);
    assert.deepEqual(draft, before);
});
