import assert from 'node:assert/strict';
import test from 'node:test';
import type { SupabaseClient } from '@supabase/supabase-js';
import { checkDirectoryDuplicate, directorySuggestionKey } from './directoryDuplicate.ts';

function makeClient(result: { data: unknown; error: Error | null }) {
    const filters: Record<string, unknown> = {};
    let selected = '';
    let tableName = '';
    const chain = {
        select: (columns: string) => { selected = columns; return chain; },
        eq: (column: string, value: unknown) => { filters[column] = value; return chain; },
        in: (column: string, values: unknown[]) => { filters[column] = values; return chain; },
        limit: () => chain,
        maybeSingle: async () => result,
    };
    const client = {
        from: (table: string) => { tableName = table; return chain; },
    } as unknown as SupabaseClient;
    return { client, filters, get table() { return tableName; }, get columns() { return selected; } };
}

test('확정된 person 중복은 canonical membership 기준으로 차단한다', async () => {
    const mock = makeClient({ data: { membership_id: 'membership-existing', group_name: '기존 조' }, error: null });
    const result = await checkDirectoryDuplicate(mock.client, {
        churchId: 'church-a', departmentId: 'dept-a', personId: 'person-a', name: '동명이인', phone: '010-0000-0000'
    });

    assert.deepEqual(result, { decision: 'block', groupName: '기존 조' });
    assert.equal(mock.table, 'person_department_directory_read');
    assert.equal(mock.columns, 'membership_id, group_name');
    assert.equal(mock.filters.church_id, 'church-a');
    assert.equal(mock.filters.department_id, 'dept-a');
    assert.deepEqual(mock.filters.membership_state, ['current', 'scheduled']);
    assert.equal(mock.filters.person_id, 'person-a');
    assert.equal(mock.filters.full_name, undefined);
    assert.equal(mock.filters.normalized_phone, undefined);
});

test('이름과 전화번호가 일치하면 숫자 정규화 후 확인을 요청한다', async () => {
    const mock = makeClient({ data: { membership_id: 'membership-scheduled', group_name: '예약 조' }, error: null });
    const result = await checkDirectoryDuplicate(mock.client, {
        churchId: 'church-a', departmentId: 'dept-a', personId: null, name: '동명이인', phone: '010-1234-5678'
    });

    assert.deepEqual(result, { decision: 'confirm', groupName: '예약 조' });
    assert.equal(mock.filters.full_name, '동명이인');
    assert.equal(mock.filters.normalized_phone, '01012345678');
    assert.equal(mock.filters.person_id, undefined);
    assert.deepEqual(mock.filters.membership_state, ['current', 'scheduled']);
});

test('current/scheduled canonical 소속이 없으면 중복이 아니다', async () => {
    const mock = makeClient({ data: null, error: null });
    const result = await checkDirectoryDuplicate(mock.client, {
        churchId: 'church-a', departmentId: 'dept-a', name: '새 성도', phone: '(010) 9999-0000'
    });

    assert.deepEqual(result, { decision: 'none' });
    assert.equal(mock.filters.normalized_phone, '01099990000');
    assert.deepEqual(mock.filters.membership_state, ['current', 'scheduled']);
});

test('canonical 조회 오류는 호출자에게 전달한다', async () => {
    const error = new Error('canonical view unavailable');
    const mock = makeClient({ data: null, error });
    await assert.rejects(
        checkDirectoryDuplicate(mock.client, {
            churchId: 'church-a', departmentId: 'dept-a', name: '성도', phone: '01000000000'
        }),
        error
    );
});

test('person이 없는 동명이인 후보를 같은 사람으로 합치지 않는다', () => {
    assert.notEqual(directorySuggestionKey({ id: 'a' }), directorySuggestionKey({ id: 'b' }));
    assert.equal(directorySuggestionKey({ id: 'a', person_id: 'p' }), directorySuggestionKey({ id: 'b', person_id: 'p' }));
});
