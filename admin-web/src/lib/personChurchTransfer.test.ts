import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import { personTransferError, transferPersonChurch } from './personChurchTransfer.ts';

test('church transfer sends stable person and explicit destination', async () => {
    let args: unknown;
    const client = { rpc: async (name: string, params: unknown) => {
        assert.equal(name, 'transfer_person_to_church_canonical'); args = params;
        return { data: [{
            membership_id: 'new-membership', person_id: 'person', church_id: 'church',
            department_id: 'department', group_id: null, role: 'member', status: 'active',
            starts_at: '2026-09-09T00:00:00.000Z', ends_at: null,
        }], error: null };
    } } as unknown as SupabaseClient;
    assert.deepEqual(await transferPersonChurch(client, { personId: 'person', churchId: 'church', departmentId: 'department', reason: ' requested ' }), {
        membership_id: 'new-membership', person_id: 'person', church_id: 'church',
        department_id: 'department', group_id: null, role: 'member', status: 'active',
        starts_at: '2026-09-09T00:00:00.000Z', ends_at: null, id: 'new-membership',
    });
    assert.deepEqual(args, { p_person_id: 'person', p_destination_church_id: 'church', p_destination_department_id: 'department', p_destination_group_id: null, p_reason: 'requested' });
});
test('canonical transfer rejects a non-canonical result', async () => {
    const client = { rpc: async () => ({ data: [{ id: 'legacy-row' }], error: null }) } as unknown as SupabaseClient;
    await assert.rejects(
        transferPersonChurch(client, { personId: 'person', churchId: 'church', departmentId: 'department', reason: 'requested' }),
        /이동 결과를 확인하지 못했습니다/,
    );
});
test('empty transfer details do not call the database', async () => {
    const client = { rpc: () => { throw new Error('Unexpected database call'); } } as unknown as SupabaseClient;
    await assert.rejects(transferPersonChurch(client, { personId: 'person', churchId: '', departmentId: '', reason: '' }), /교회·부서/);
});
test('transfer preconditions become actionable Korean messages', () => {
    assert.match(personTransferError('Remove future source-church season assignments before transferring'), /미래 조편성/);
    assert.match(personTransferError('Revoke church administrator authority before transferring this account'), /관리자 권한/);
    assert.match(personTransferError('Only the platform administrator can transfer a person between churches.'), /최고관리자/);
});
