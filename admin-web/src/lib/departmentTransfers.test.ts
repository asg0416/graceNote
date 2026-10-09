import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import {
    acceptDepartmentTransferMembers,
    graduateDepartmentMembers,
    normalizeTransferAssignments,
    transferErrorMessage,
} from './departmentTransfers.ts';

test('졸업 RPC는 선택된 사람을 null 대신 배열로 전달한다', async () => {
    let called: { name: string; args: Record<string, unknown> } | undefined;
    const client = {
        rpc: async (name: string, args: Record<string, unknown>) => {
            called = { name, args };
            return { data: [{ transfer_id: 'transfer-1', member_count: 2, status: 'pending' }], error: null };
        },
    } as unknown as SupabaseClient;

    const result = await graduateDepartmentMembers(client, {
        churchId: 'church-1',
        sourceDepartmentId: 'department-1',
        graduationYear: 2026,
        personIds: ['person-1', 'person-2'],
    });

    assert.deepEqual(result, { transferId: 'transfer-1', memberCount: 2, status: 'pending' });
    assert.equal(called?.name, 'graduate_department_members');
    assert.deepEqual(called?.args, {
        p_church_id: 'church-1',
        p_source_department_id: 'department-1',
        p_graduation_year: 2026,
        p_person_ids: ['person-1', 'person-2'],
    });
});

test('졸업 대상이 비어 있으면 부서 전체로 해석하지 않고 RPC 호출 전에 막는다', async () => {
    let rpcCalls = 0;
    const client = {
        rpc: async () => {
            rpcCalls += 1;
            return { data: { transfer_id: 'transfer-1', member_count: 0, status: 'pending' }, error: null };
        },
    } as unknown as SupabaseClient;

    await assert.rejects(
        graduateDepartmentMembers(client, {
            churchId: 'church-1',
            sourceDepartmentId: 'department-1',
            graduationYear: 2026,
            personIds: [],
        }),
        /한 명 이상 선택/
    );

    assert.equal(rpcCalls, 0);
});

test('인수 payload는 공백을 정리하고 중복 사람을 거절한다', () => {
    assert.deepEqual(normalizeTransferAssignments([
        { personId: ' person-1 ', destinationDepartmentId: ' dept-1 ', destinationGroupId: ' ' },
    ]), [{ personId: 'person-1', destinationDepartmentId: 'dept-1', destinationGroupId: null }]);

    assert.throws(() => normalizeTransferAssignments([
        { personId: 'person-1', destinationDepartmentId: 'dept-1' },
        { personId: 'person-1', destinationDepartmentId: 'dept-2' },
    ]), /두 번/);
    assert.throws(() => normalizeTransferAssignments([]), /선택/);
});

test('인수 RPC는 사람별 목적 부서와 조를 한 트랜잭션 payload로 보낸다', async () => {
    let called: { name: string; args: Record<string, unknown> } | undefined;
    const client = {
        rpc: async (name: string, args: Record<string, unknown>) => {
            called = { name, args };
            return {
                data: [{
                    person_id: 'person-1',
                    membership_id: 'membership-1',
                    destination_department_id: 'dept-1',
                    destination_group_id: 'group-1',
                }],
                error: null,
            };
        },
    } as unknown as SupabaseClient;

    const result = await acceptDepartmentTransferMembers(client, {
        transferId: 'transfer-1',
        assignments: [{ personId: 'person-1', destinationDepartmentId: 'dept-1', destinationGroupId: 'group-1' }],
        startedAt: '2027-01-01T00:00:00.000Z',
    });

    assert.deepEqual(result.accepted, [{
        personId: 'person-1',
        membershipId: 'membership-1',
        destinationDepartmentId: 'dept-1',
        destinationGroupId: 'group-1',
    }]);
    assert.equal(called?.name, 'accept_department_transfer_members');
    assert.deepEqual(called?.args, {
        p_transfer_id: 'transfer-1',
        p_assignments: [{
            person_id: 'person-1',
            destination_department_id: 'dept-1',
            destination_group_id: 'group-1',
        }],
        p_started_at: '2027-01-01T00:00:00.000Z',
    });
});

test('DB 오류는 관리자 화면에서 바로 처리할 수 있는 한국어 안내로 변환한다', () => {
    assert.match(transferErrorMessage('Destination group is not active in the destination department'), /인수 부서 또는 조/);
    assert.match(transferErrorMessage('A different church period overlaps the destination period'), /다른 교회/);
    assert.match(transferErrorMessage('Duplicate transfer assignment'), /두 번|새로고침/);
    assert.match(transferErrorMessage('permission denied'), /담당 범위/);
});
