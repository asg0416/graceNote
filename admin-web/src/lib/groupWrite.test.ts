import assert from 'node:assert/strict';
import test from 'node:test';
import { updateGroupDetails } from './groupWrite.ts';

test('조 이름과 설정은 한 번 저장하고 명부를 별도로 쓰지 않는다', async () => {
    const calls: unknown[] = [];
    const client = { from: (table: 'groups') => {
        assert.equal(table, 'groups');
        return { update: (values: { name: string }) => {
            calls.push(values);
            return { eq: (column: 'id', id: string) => {
                assert.equal(column, 'id'); assert.equal(id, 'group-a');
                return { select: (columns: 'id') => {
                    assert.equal(columns, 'id');
                    return { single: async () => ({ data: { id }, error: null }) };
                } };
            } };
        } };
    } };
    await updateGroupDetails(client, 'group-a', { name: ' 새 이름 ', climbing_threshold: 4 });
    assert.deepEqual(calls, [{ name: '새 이름', climbing_threshold: 4 }]);
});

for (const response of [
    { data: null, error: { message: 'permission denied' } },
    { data: null, error: null },
    { data: { id: 'other-group' }, error: null },
]) {
    test(`조 저장 실패·미반영을 성공으로 처리하지 않는다: ${JSON.stringify(response)}`, async () => {
        let writes = 0;
        const client = { from: (_table: 'groups') => ({ update: (_values: { name: string }) => {
            writes++;
            return { eq: (_column: 'id', _id: string) => ({ select: (_columns: 'id') => ({ single: async () => response }) }) };
        } }) };
        await assert.rejects(updateGroupDetails(client, 'group-a', { name: '새 이름' }));
        assert.equal(writes, 1);
    });
}
