import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import { fetchDashboardMemberships } from './dashboardMemberships.ts';

function fake(total: number, failAt = -1) {
    const calls: { filters: Record<string, string>; range?: number[] }[] = [];
    return { calls, client: { from(table: string) {
        assert.equal(table, 'memberships');
        const call: typeof calls[number] = { filters: {} }; calls.push(call);
        const chain = {
            select() { return chain; },
            eq(k: string, v: string) { call.filters[k] = v; return chain; },
            order(k: string) { assert.equal(k, 'id'); return chain; },
            async range(start: number, end: number) {
                call.range = [start, end];
                if (start === failAt) return { data: null, error: new Error('page unavailable') };
                return { error: null, data: Array.from({ length: Math.max(0, Math.min(total - start, end - start + 1)) }, (_, i) => ({ id: `${start+i}`, person_id: `p${start+i}`, group_id: null })) };
            },
        }; return chain;
    } } as unknown as SupabaseClient };
}

test('1,201개 소속 전체를 읽고 매 페이지에 같은 교회·부서를 제한한다', async () => {
    const f = fake(1201);
    const rows = await fetchDashboardMemberships(f.client, { churchId: 'c', departmentId: 'd' });
    assert.equal(rows.length, 1201);
    assert.equal(new Set(rows.map(r => r.id)).size, 1201);
    assert.deepEqual(f.calls.map(c => c.range), [[0,499], [500,999], [1000,1499]]);
    for (const call of f.calls) assert.deepEqual(call.filters, { status: 'active', church_id: 'c', department_id: 'd' });
});
test('후속 페이지 오류를 일부 인원수로 숨기지 않는다', async () => {
    const f = fake(1001, 500);
    await assert.rejects(fetchDashboardMemberships(f.client, {}), /page unavailable/);
});
test('빈 소속은 추가 조회 없이 빈 결과다', async () => {
    const f = fake(0);
    assert.deepEqual(await fetchDashboardMemberships(f.client, {}), []);
    assert.equal(f.calls.length, 1);
});
