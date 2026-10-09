import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import { canShowErasureExecution, executeAccountErasure } from './accountErasure.ts';

const id = 'af700000-0000-0000-0000-000000000001';
function client(result: unknown, check?: (name: string, options: unknown) => void) {
    return { functions: { invoke: async (name: string, options: unknown) => { check?.(name, options); return result; } } } as unknown as SupabaseClient;
}
test('DEV erasure controls require server-managed synthetic flag even for published policy', () => {
    assert.equal(canShowErasureExecution('https://eftdfxmdiefdduksdpwg.supabase.co', true, {}), false);
    assert.equal(canShowErasureExecution('https://eftdfxmdiefdduksdpwg.supabase.co', false, { groo_erasure_test: true }), true);
    assert.equal(canShowErasureExecution('https://production.invalid', false, { groo_erasure_test: true }), false);
});
test('unconfirmed deletion never invokes server', async () => {
    await assert.rejects(executeAccountErasure(client(null, () => assert.fail('unexpected invocation')), id, false), /별도/);
});
test('execution sends only request and explicit confirmation; completion must match receipt', async () => {
    await executeAccountErasure(client({ data: { status: 'completed', request_id: id }, error: null }, (name, options) => {
        assert.equal(name, 'delete-account');
        assert.deepEqual(options, { body: { request_id: id, confirm: 'DELETE' } });
    }), id, true);
    await assert.rejects(executeAccountErasure(client({ data: { status: 'completed', request_id: 'other' } }), id, true), /완료를 확인하지 못/);
});
test('not-ready and handoff are not presented as deleted', async () => {
    for (const [payload, expected] of [[{ error: 'account_erasure_not_ready' }, /아직 준비/], [{ status: 'needs_handoff' }, /권한 이관/]] as const) {
        await assert.rejects(executeAccountErasure(client({ error: { context: Response.json(payload, { status: 503 }) } }), id, true), expected);
    }
});
test('malformed server error is sanitized and does not claim rollback', async () => {
    await assert.rejects(executeAccountErasure(client({ error: { context: new Response('<secret>raw failure</secret>', { status: 503 }) } }), id, true), /일부 단계/);
});
