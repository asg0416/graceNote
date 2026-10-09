import { strict as assert } from 'node:assert';
import { test } from 'node:test';
import { needsPersonReview, toOnboardingMemberships } from './person-match.ts';

test('one person in multiple affiliations can onboard', () => {
    assert.equal(needsPersonReview([{ person_id: 'one' }, { person_id: 'one' }]), false);
    assert.equal(needsPersonReview([]), false);
});
test('different people cannot be presented as multiple affiliations', () => {
    assert.equal(needsPersonReview([{ person_id: 'one' }, { person_id: 'two' }]), true);
});
test('unresolved or truncated identity results require review', () => {
    assert.equal(needsPersonReview([{ person_id: null }]), true);
    assert.equal(needsPersonReview([{}]), true);
    assert.equal(needsPersonReview(Array.from({ length: 51 }, () => ({ person_id: 'one' }))), true);
    assert.equal(needsPersonReview(Array.from({ length: 50 }, () => ({ person_id: 'one' }))), false);
});

const affiliation = { membership_id: 'membership-a', person_id: 'person-a',
    church_id: 'church-a', department_id: 'department-a', group_id: 'group-a',
    membership_state: 'current', full_name: 'Synthetic person' };
test('canonical-only onboarding uses explicit membership identity without inventing legacy ID', () => {
    const result = toOnboardingMemberships([affiliation]);
    assert.equal(result[0].membership_id, 'membership-a');
    assert.equal(result[0].id, null);
    assert.equal(result[0].legacy_member_directory_id, null);
});
test('onboarding excludes historical affiliations and department private details', () => {
    const source = { ...affiliation, notes: 'private department note', children_info: 'private' };
    const result = toOnboardingMemberships([source, { ...affiliation,
        membership_id: 'old', membership_state: 'ended' }]);
    assert.equal(result.length, 1);
    assert.equal('notes' in result[0], false);
    assert.equal('children_info' in result[0], false);
});
test('multiple real groups remain distinct and duplicate memberships do not repeat', () => {
    const result = toOnboardingMemberships([affiliation, affiliation,
        { ...affiliation, membership_id: 'membership-b', group_id: 'group-b', role_in_group: 'leader' }]);
    assert.equal(result.length, 2);
    assert.equal(result[0].membership_id, 'membership-b');
});
