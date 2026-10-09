import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import { fetchPersonPrayerHistory } from './personPrayerHistory.ts';

for (const personId of ['person-a', null]) {
    test(`person history preserves church, identity and pagination: ${personId}`, async () => {
        const filters: Record<string, unknown> = {};
        const query = {
            select(value: string) { filters.select = value; return this; },
            eq(key: string, value: string) { filters[key] = value; return this; },
            order() { return this; },
            async range(start: number, end: number) {
                filters.range = [start, end];
                return { data: [{ id: 'old-prayer', directory_member_id: null }], error: null };
            },
        };
        const client = { from: () => query } as unknown as SupabaseClient;
        const result = await fetchPersonPrayerHistory(client,
            { id: 'directory-a', person_id: personId, church_id: 'church-a' }, 1, 10);
        assert.equal(result[0].id, 'old-prayer');
        assert.equal(filters['weeks.church_id'], 'church-a');
        assert.match(filters.select as string, /weeks!prayer_entries_week_id_fkey!inner/);
        assert.doesNotMatch(filters.select as string, /\*/);
        assert.doesNotMatch(filters.select as string, /draft_content|draft_updated_at/);
        assert.equal(filters.status, 'published');
        assert.deepEqual(filters.range, [10, 19]);
        assert.equal(filters[personId ? 'person_id' : 'directory_member_id'], personId || 'directory-a');
        assert.equal(filters[personId ? 'directory_member_id' : 'person_id'], undefined);
    });
}

test('history errors propagate without retrying a broader query', async () => {
    let calls = 0;
    const error = new Error('access denied');
    const query = { select() { return this; }, eq() { return this; }, order() { return this; },
        async range() { calls++; return { data: null, error }; } };
    await assert.rejects(fetchPersonPrayerHistory({ from: () => query } as unknown as SupabaseClient,
        { id: 'directory-a', person_id: 'person-a', church_id: 'church-a' }, 0, 10), error);
    assert.equal(calls, 1);
});
