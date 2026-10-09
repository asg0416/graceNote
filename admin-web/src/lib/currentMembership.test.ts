import assert from 'node:assert/strict';
import test from 'node:test';
import { isMembershipCurrent } from './currentMembership.ts';

test('a person who joined earlier today is immediately current', () => {
    assert.equal(isMembershipCurrent({ status: 'active', starts_at: '2026-09-07T04:00:00Z', groups: { active_from: '2026-09-07' } }, new Date('2026-09-07T13:00:00Z')), true);
});
test('Korean date starts are active before UTC midnight', () => {
    assert.equal(isMembershipCurrent({ status: 'active', groups: { active_from: '2026-09-07' } }, new Date('2026-09-06T16:00:00Z')), true);
});
test('future starts and exact ended boundaries are not current', () => {
    const now = new Date('2026-09-07T13:00:00Z');
    assert.equal(isMembershipCurrent({ status: 'active', starts_at: '2026-09-07T14:00:00Z' }, now), false);
    assert.equal(isMembershipCurrent({ status: 'active', ends_at: now.toISOString() }, now), false);
    assert.equal(isMembershipCurrent({ status: 'ended' }, now), false);
});
