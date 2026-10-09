import assert from 'node:assert/strict';
import test from 'node:test';
import { assertMemberWritePersisted } from './memberWriteVerification.ts';

const person = { id: 'person-a', display_name: '합성 성도' };
const church = { id: 'church-a' };
const department = { id: 'department-a', church_id: 'church-a' };
const group = { id: 'group-a', name: '조 A', church_id: 'church-a', department_id: 'department-a' };
const membership = {
    id: 'membership-a',
    legacy_member_directory_id: 'legacy-a',
    person_id: 'person-a',
    church_id: 'church-a',
    department_id: 'department-a',
    group_id: 'group-a',
    role: 'member',
    status: 'active',
    starts_at: '2026-01-01T00:00:00Z',
    ends_at: null,
    people: person,
    churches: church,
    departments: department,
    groups: group,
};

type QueryError = { message: string } | null;
type QueryResult = { data: unknown[]; error: QueryError };
type QueryLike = {
    select(selection: string): QueryLike;
    in(column: string, values: string[]): QueryLike;
    then<TResult1 = QueryResult, TResult2 = never>(
        onfulfilled?: ((value: QueryResult) => TResult1 | PromiseLike<TResult1>) | null,
        onrejected?: ((reason: unknown) => TResult2 | PromiseLike<TResult2>) | null,
    ): PromiseLike<TResult1 | TResult2>;
};

function client(rows: unknown[], error: QueryError = null) {
    const calls: string[] = [];
    const selections: string[] = [];
    const filters: Array<{ column: string; values: string[] }> = [];
    return {
        calls,
        selections,
        filters,
        from(table: string) {
            calls.push(table);
            assert.equal(table, 'memberships', '저장 확인은 canonical memberships만 조회해야 합니다');
            const result = { data: rows, error };
            const query: QueryLike = {
                select(selection: string) {
                    selections.push(selection);
                    return query;
                },
                in(column: string, values: string[]) {
                    filters.push({ column, values });
                    return query;
                },
                then<TResult1 = QueryResult, TResult2 = never>(
                    onfulfilled?: ((value: QueryResult) => TResult1 | PromiseLike<TResult1>) | null,
                    onrejected?: ((reason: unknown) => TResult2 | PromiseLike<TResult2>) | null,
                ) {
                    return Promise.resolve(result).then(onfulfilled, onrejected);
                },
            };
            return query;
        },
    };
}

test('canonical membership과 person 관계만으로 저장을 확인한다', async () => {
    const db = client([membership]);

    await assertMemberWritePersisted(db, [membership.legacy_member_directory_id]);

    assert.deepEqual(db.calls, ['memberships']);
    assert.deepEqual(db.filters, [{
        column: 'legacy_member_directory_id',
        values: ['legacy-a'],
    }]);
    assert.match(db.selections[0], /people!memberships_person_id_fkey/);
    assert.match(db.selections[0], /churches!memberships_church_id_fkey/);
    assert.match(db.selections[0], /departments!memberships_department_id_fkey/);
    assert.match(db.selections[0], /groups!memberships_group_id_fkey/);
});

test('다른 사람·교회·부서·조 관계를 저장 성공으로 오인하지 않는다', async () => {
    const wrongRows = [
        { people: { id: 'other-person', display_name: '다른 사람' } },
        { people: null },
        { church_id: 'other-church', churches: { id: 'other-church' } },
        { churches: null },
        { department_id: 'other-department', departments: { id: 'other-department', church_id: 'church-a' } },
        { departments: null },
        { groups: { id: 'other-group', name: '다른 조', church_id: 'church-a', department_id: 'department-a' } },
        { groups: null },
    ];

    for (const wrong of wrongRows) {
        await assert.rejects(
            assertMemberWritePersisted(client([{ ...membership, ...wrong }]), ['legacy-a']),
            /사람 연결 누락|소속 기록 누락/
        );
    }
});

test('legacy ID가 없거나 canonical membership 조회가 비어 있으면 실패한다', async () => {
    await assert.rejects(
        assertMemberWritePersisted(client([]), ['legacy-missing']),
        /canonical 소속 기록.*legacy-missing/
    );

    await assert.rejects(
        assertMemberWritePersisted(client([{ ...membership }]), ['legacy-a', 'legacy-missing']),
        /canonical 소속 기록.*legacy-missing/
    );
});

test('종료·미래 기간과 조 없는 소속도 저장 결과로 인정한다', async () => {
    const ended = {
        ...membership,
        id: 'membership-ended',
        legacy_member_directory_id: 'legacy-ended',
        status: 'ended',
        starts_at: '2025-01-01T00:00:00Z',
        ends_at: '2025-12-31T00:00:00Z',
    };
    const future = {
        ...membership,
        id: 'membership-future',
        legacy_member_directory_id: 'legacy-future',
        status: 'active',
        starts_at: '2099-01-01T00:00:00Z',
        ends_at: null,
    };
    const groupless = {
        ...membership,
        id: 'membership-groupless',
        legacy_member_directory_id: 'legacy-groupless',
        status: 'inactive',
        group_id: null,
        groups: null,
    };
    const db = client([ended, future, groupless]);

    await assertMemberWritePersisted(db, ['legacy-ended', 'legacy-future', 'legacy-groupless']);
});

test('동일 legacy ID의 여러 membership 기간을 모두 확인하면서 허용한다', async () => {
    const endedPeriod = {
        ...membership,
        id: 'membership-old-period',
        status: 'ended',
        starts_at: '2025-01-01T00:00:00Z',
        ends_at: '2025-12-31T00:00:00Z',
    };
    const futurePeriod = {
        ...membership,
        id: 'membership-future-period',
        status: 'active',
        starts_at: '2099-01-01T00:00:00Z',
        ends_at: null,
    };

    await assertMemberWritePersisted(client([endedPeriod, futurePeriod]), ['legacy-a']);
    await assert.rejects(
        assertMemberWritePersisted(client([endedPeriod, { ...futurePeriod, groups: null }]), ['legacy-a']),
        /소속 기록 누락/
    );
});

test('소속 오류 메시지는 people 관계의 표시 이름을 사용한다', async () => {
    await assert.rejects(
        assertMemberWritePersisted(client([{ ...membership, groups: null }]), ['legacy-a']),
        /합성 성도/
    );
});
