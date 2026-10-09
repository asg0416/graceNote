import assert from 'node:assert/strict';
import test from 'node:test';
import {
  mapCanonicalRegroupingMember,
  selectCanonicalRegroupingAssignmentRow,
} from './regroupingCanonicalMembers.ts';

const personId = '11111111-1111-4111-8111-111111111111';
const membershipId = '22222222-2222-4222-8222-222222222222';
const otherMembershipId = '33333333-3333-4333-8333-333333333333';
const legacyId = '44444444-4444-4444-8444-444444444444';

test('canonical assignment lookup prefers membership_id and never matches by display text', () => {
  const rows = [
    {
      membership_id: otherMembershipId,
      person_id: personId,
      display_name: '같은 이름',
      normalized_phone: '01000000000',
      membership_state: 'current',
      starts_at: '2026-08-01T00:00:00Z',
    },
    {
      membership_id: membershipId,
      person_id: personId,
      display_name: '같은 이름',
      normalized_phone: '01000000000',
      membership_state: 'ended',
      starts_at: '2026-01-01T00:00:00Z',
    },
  ];

  assert.equal(
    selectCanonicalRegroupingAssignmentRow(rows, {
      source_membership_id: membershipId,
      person_id: personId,
      full_name: '전혀 다른 사람',
      phone: '01000000000',
    })?.membership_id,
    membershipId,
  );
  assert.equal(
    selectCanonicalRegroupingAssignmentRow(rows, {
      source_membership_id: 'missing-membership',
      person_id: 'missing-person',
      full_name: '같은 이름',
      phone: '01000000000',
    }),
    null,
  );
  assert.equal(
    selectCanonicalRegroupingAssignmentRow(rows, {
      source_membership_id: membershipId,
      person_id: '55555555-5555-4555-8555-555555555555',
    }),
    null,
  );
});

test('person fallback chooses the current canonical period without collapsing memberships', () => {
  const rows = [
    {
      membership_id: membershipId,
      person_id: personId,
      membership_state: 'ended',
      starts_at: '2026-01-01T00:00:00Z',
    },
    {
      membership_id: otherMembershipId,
      person_id: personId,
      membership_state: 'current',
      starts_at: '2026-08-01T00:00:00Z',
    },
  ];

  assert.equal(
    selectCanonicalRegroupingAssignmentRow(rows, { person_id: personId })?.membership_id,
    otherMembershipId,
  );
});

test('canonical mapping keeps canonical-only members and leaves legacy pointer nullable', () => {
  const mapped = mapCanonicalRegroupingMember({
    membership_id: membershipId,
    person_id: personId,
    display_name: '정본 성도',
    normalized_phone: '01012345678',
    group_id: null,
    group_name: null,
    role: 'member',
    legacy_member_directory_id: null,
    is_active: true,
  }, {
    id: 'temp-copy-should-not-be-a-pointer',
    groupId: 'plan-group-1',
    sourceGroupId: null,
    sourceGroupName: null,
    startsWeekDate: '2026-09-06',
    endsWeekDate: '2026-12-27',
  });

  assert.equal(mapped?.id, 'temp-copy-should-not-be-a-pointer');
  assert.equal(mapped?.membership_id, membershipId);
  assert.equal(mapped?.person_id, personId);
  assert.equal(mapped?.source_member_directory_id, null);
  assert.equal(mapped?.group_id, 'plan-group-1');
  assert.equal(mapped?.starts_week_date, '2026-09-06');
  assert.equal(mapped?.ends_week_date, '2026-12-27');
});

test('canonical mapping copies only an explicit legacy directory pointer', () => {
  const mapped = mapCanonicalRegroupingMember({
    membership_id: membershipId,
    person_id: personId,
    display_name: '연결 성도',
    legacy_member_directory_id: legacyId,
  });

  assert.equal(mapped?.source_member_directory_id, legacyId);
});
