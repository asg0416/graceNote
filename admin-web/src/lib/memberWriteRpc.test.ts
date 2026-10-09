import assert from 'node:assert/strict';
import test from 'node:test';
import {
  movePersonMembershipToGroup,
  upsertMemberPersonMembership,
} from './memberWriteRpc.ts';

const canonicalPayload = {
  church_id: 'church-a',
  department_id: 'department-a',
  group_name: '조 A',
  full_name: '합성 성도',
  phone: '010-1234-5678',
  role_in_group: 'member',
  family_name: null,
  spouse_name: null,
  children_info: null,
  birth_date: '1980-01-02',
  wedding_anniversary: null,
  notes: null,
  avatar_url: null,
  is_active: true,
};

const canonicalResult = {
  membership_id: 'membership-a',
  person_id: 'person-a',
  church_id: 'church-a',
  department_id: 'department-a',
  group_id: 'group-a',
  role: 'member',
  status: 'active',
  starts_at: '2026-09-09T00:00:00Z',
  ends_at: null,
  display_name: '합성 성도',
  normalized_phone: '01012345678',
  primary_profile_id: null,
  birth_date: '1980-01-02',
  wedding_anniversary: null,
  avatar_url: null,
  family_name: null,
  spouse_name: null,
  children_info: null,
  notes: null,
};

const groupQueryClient = (groups: unknown[], rpcResult: unknown = [canonicalResult]) => {
  const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  const groupFilters: Array<{ column: string; value: string }> = [];
  const client = {
    calls,
    groupFilters,
    from(table: string) {
      assert.equal(table, 'groups');
      const query = {
        select: () => query,
        eq: (column: string, value: string) => {
          groupFilters.push({ column, value });
          return query;
        },
        limit: async () => ({ data: groups, error: null }),
      };
      return query;
    },
    rpc: async (name: string, args: Record<string, unknown> = {}) => {
      calls.push({ name, args });
      return { data: rpcResult, error: null };
    },
  };
  return client;
};

test('canonical 신규 저장은 정확한 그룹을 확인하고 membership 결과를 UI 별칭으로 반환한다', async () => {
  const db = groupQueryClient([{ id: 'group-a', name: '조 A' }]);

  const result = await upsertMemberPersonMembership(db, canonicalPayload);

  assert.equal(db.calls.length, 1);
  assert.equal(db.calls[0].name, 'upsert_canonical_person_membership');
  assert.equal(db.calls[0].args.p_membership_id, null);
  assert.equal(db.calls[0].args.p_group_id, 'group-a');
  assert.equal(db.calls[0].args.p_role, 'member');
  assert.equal(db.calls[0].args.p_unassign_group, false);
  assert.deepEqual(db.groupFilters, [
    { column: 'church_id', value: 'church-a' },
    { column: 'department_id', value: 'department-a' },
    { column: 'name', value: '조 A' },
  ]);
  assert.equal(result.id, 'membership-a');
  assert.equal(result.membership_id, 'membership-a');
  assert.equal(result.full_name, '합성 성도');
  assert.equal(result.phone, '01012345678');
  assert.equal(result.role_in_group, 'member');
  assert.equal(result.is_active, true);
  assert.equal(result.legacy_member_directory_id, null);
});

test('동일 교회·부서에 같은 이름의 그룹이 둘 이상이면 저장하지 않는다', async () => {
  const db = groupQueryClient([
    { id: 'group-a', name: '조 A' },
    { id: 'group-b', name: '조 A' },
  ]);

  await assert.rejects(
    upsertMemberPersonMembership(db, canonicalPayload),
    /조가 여러 개라 저장할 수 없습니다/,
  );
  assert.equal(db.calls.length, 0);
});

test('기존 편집은 명시된 membership_id와 group_id만 보내며 legacy id로 추정하지 않는다', async () => {
  const db = groupQueryClient([canonicalResult]);
  const result = await upsertMemberPersonMembership(db, {
    ...canonicalPayload,
    id: 'legacy-directory-a',
    membership_id: 'membership-a',
    legacy_member_directory_id: 'legacy-directory-a',
    group_id: 'group-a',
    group_name: '조 A',
    person_id: 'person-a',
    update_person_basics: true,
    update_department_details: true,
  });

  assert.equal(db.calls[0].args.p_membership_id, 'membership-a');
  assert.equal(db.calls[0].args.p_group_id, 'group-a');
  assert.equal(db.calls[0].args.p_update_person_basics, true);
  assert.equal(db.calls[0].args.p_update_department_details, true);
  assert.equal(result.id, 'membership-a');
  assert.equal(result.legacy_member_directory_id, 'legacy-directory-a');
});

test('저장 RPC가 명시한 NULL 상세값은 stale payload 값으로 되살리지 않는다', async () => {
  const db = groupQueryClient([ { id: 'group-a', name: '조 A' } ], [{
    ...canonicalResult,
    family_name: null,
    spouse_name: null,
    children_info: null,
    notes: null,
    birth_date: null,
    avatar_url: null,
    primary_profile_id: null,
  }]);

  const result = await upsertMemberPersonMembership(db, {
    ...canonicalPayload,
    family_name: '오래된 가족 정보',
    spouse_name: '오래된 배우자',
    children_info: '오래된 자녀 정보',
    notes: '오래된 메모',
    birth_date: '1970-01-01',
    avatar_url: 'https://example.invalid/old.png',
  });

  assert.equal(result.family_name, null);
  assert.equal(result.spouse_name, null);
  assert.equal(result.children_info, null);
  assert.equal(result.notes, null);
  assert.equal(result.birth_date, null);
  assert.equal(result.avatar_url, null);
  assert.equal(result.profile_id, null);
});

test('legacy id만 있는 기존 저장은 canonical membership을 추정하지 않고 중단한다', async () => {
  const db = groupQueryClient([]);

  await assert.rejects(
    upsertMemberPersonMembership(db, {
      ...canonicalPayload,
      id: 'legacy-directory-a',
    }),
    /membership_id가 필요합니다/,
  );
  assert.equal(db.calls.length, 0);
});

test('성도 이동은 canonical membership과 적용 주차를 전용 RPC에 전달하고 새 ID를 반환한다', async () => {
  const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  const result = await movePersonMembershipToGroup({
    rpc: async (name, args) => {
      calls.push({ name, args: args || {} });
      return {
        data: [{
          membership_id: 'membership-moved',
          person_id: 'person-a',
          church_id: 'church-a',
          department_id: 'department-b',
          group_id: 'group-b',
          starts_at: '2026-09-13T00:00:00Z',
          ends_at: null,
          legacy_member_directory_id: null,
        }],
        error: null,
      };
    },
  }, {
    membershipId: 'membership-a',
    targetGroupId: 'group-b',
    targetDepartmentId: 'department-b',
    effectiveWeekDate: '2026-09-13',
  });

  assert.deepEqual(calls, [{
    name: 'move_person_membership_to_group',
    args: {
      p_membership_id: 'membership-a',
      p_target_group_id: 'group-b',
      p_effective_week_date: '2026-09-13',
      p_target_department_id: 'department-b',
    },
  }]);
  assert.equal(result.id, 'membership-moved');
  assert.equal(result.membership_id, 'membership-moved');
  assert.equal(result.department_id, 'department-b');
  assert.equal(result.group_id, 'group-b');
});

test('성도 이동은 NULL 조를 명시적으로 전달하며 실패 시 재시도하지 않는다', async () => {
  const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  await assert.rejects(
    movePersonMembershipToGroup({
      rpc: async (name, args) => {
        calls.push({ name, args: args || {} });
        return { data: null, error: { message: 'permission denied' } };
      },
    }, {
      membershipId: 'membership-a',
      targetGroupId: null,
      effectiveWeekDate: '2026-09-13',
    }),
    { message: 'permission denied' },
  );
  assert.deepEqual(calls, [{
    name: 'move_person_membership_to_group',
    args: {
      p_membership_id: 'membership-a',
      p_target_group_id: null,
      p_effective_week_date: '2026-09-13',
    },
  }]);
});

test('성도 이동은 타부서 미편성 undo를 위해 명시된 target department를 전달한다', async () => {
  const calls: Array<{ name: string; args: Record<string, unknown> }> = [];
  await movePersonMembershipToGroup({
    rpc: async (name, args) => {
      calls.push({ name, args: args || {} });
      return {
        data: [{
          membership_id: 'membership-restored',
          department_id: 'department-a',
          group_id: null,
        }],
        error: null,
      };
    },
  }, {
    membershipId: 'membership-moved',
    targetGroupId: null,
    targetDepartmentId: 'department-a',
    effectiveWeekDate: '2026-09-13',
  });

  assert.deepEqual(calls[0], {
    name: 'move_person_membership_to_group',
    args: {
      p_membership_id: 'membership-moved',
      p_target_group_id: null,
      p_effective_week_date: '2026-09-13',
      p_target_department_id: 'department-a',
    },
  });
});

test('성도 이동은 legacy ID만으로 canonical membership을 추정하지 않는다', async () => {
  let called = false;
  await assert.rejects(
    movePersonMembershipToGroup({
      rpc: async () => {
        called = true;
        return { data: null, error: null };
      },
    }, {
      membershipId: '',
      targetGroupId: 'group-b',
      effectiveWeekDate: '2026-09-13',
    }),
    /membership_id가 필요합니다/,
  );
  assert.equal(called, false);
});
