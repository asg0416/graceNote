import assert from 'node:assert/strict';
import test from 'node:test';
import { isOpenAffiliation } from './archiveAffiliation.ts';
const now = Date.parse('2026-09-09T00:00:00Z');
test('종료일이 지난 active 기간 때문에 졸업 이력이 숨지 않는다', () => {
    assert.equal(isOpenAffiliation({ status: 'active', ends_at: '2026-09-08T00:00:00Z' }, now), false);
    assert.equal(isOpenAffiliation({ status: 'active', ends_at: '2026-09-09T00:00:00Z' }, now), false);
});
test('현재 또는 예정 active 소속은 중복 복구 대상에서 제외한다', () => {
    assert.equal(isOpenAffiliation({ status: 'active', ends_at: null }, now), true);
    assert.equal(isOpenAffiliation({ status: 'active', ends_at: '2027-01-01T00:00:00Z' }, now), true);
});
test('비활성·종료 소속은 열린 소속으로 취급하지 않는다', () => {
    assert.equal(isOpenAffiliation({ status: 'inactive', ends_at: null }, now), false);
    assert.equal(isOpenAffiliation({ status: 'ended', ends_at: null }, now), false);
});
