import assert from 'node:assert/strict';
import test from 'node:test';
import {
    getCanonicalMemberDetailHref,
    mapCanonicalDirectoryRow,
    mapCanonicalMembershipRow,
    routeIdentityForCanonicalRow,
    selectCanonicalDirectoryRow,
    selectCanonicalMembershipRow,
    selectCanonicalRosterRows,
} from './personDepartmentDirectoryDetail.ts';

const baseRow = (overrides: Record<string, unknown> = {}) => ({
    membership_id: 'membership-default',
    legacy_member_directory_id: 'directory-route',
    person_id: 'person-a',
    church_id: 'church-a',
    department_id: 'department-a',
    department_name: '청년부',
    group_id: 'group-a',
    group_name: '믿음',
    profile_id: 'profile-a',
    display_name: '홍길동',
    normalized_phone: '01012345678',
    role: 'member',
    status: 'active',
    membership_state: 'current',
    is_current: true,
    starts_at: '2026-01-01T00:00:00Z',
    ends_at: null,
    updated_at: '2026-01-02T00:00:00Z',
    ...overrides,
});

test('같은 legacy route의 여러 기간은 현재 기간을 우선한다', () => {
    const ended = baseRow({
        membership_id: 'membership-ended',
        membership_state: 'ended',
        is_current: false,
        starts_at: '2026-08-01T00:00:00Z',
        ends_at: '2026-08-31T00:00:00Z',
    });
    const current = baseRow({
        membership_id: 'membership-current',
        starts_at: '2026-01-01T00:00:00Z',
    });

    assert.equal(
        selectCanonicalDirectoryRow([ended, current], 'directory-route')?.membership_id,
        'membership-current',
    );
});

test('현재 기간이 없으면 상태보다 최신 시작 기간을 선택한다', () => {
    const dormant = baseRow({
        membership_id: 'membership-dormant',
        membership_state: 'dormant',
        is_current: false,
        starts_at: '2026-03-01T00:00:00Z',
    });
    const ended = baseRow({
        membership_id: 'membership-ended-latest',
        membership_state: 'ended',
        is_current: false,
        starts_at: '2026-07-01T00:00:00Z',
        ends_at: '2026-07-31T00:00:00Z',
    });

    assert.equal(
        selectCanonicalDirectoryRow([dormant, ended], 'directory-route')?.membership_id,
        'membership-ended-latest',
    );
});

test('legacy route가 없으면 person 또는 membership ID로 대체하지 않는다', () => {
    const row = baseRow({
        membership_id: 'membership-fallback',
        legacy_member_directory_id: null,
    });

    assert.equal(selectCanonicalDirectoryRow([row], 'directory-route'), null);
});

test('membership route는 명시적으로 선택했을 때만 canonical-only 행을 연다', () => {
    const row = baseRow({
        membership_id: 'membership-only',
        legacy_member_directory_id: null,
    });

    assert.equal(selectCanonicalDirectoryRow([row], 'membership-only'), null);
    assert.equal(
        selectCanonicalMembershipRow([row], 'membership-only')?.person_id,
        'person-a',
    );
});

test('명부 roster는 legacy 기간을 접고 canonical-only membership을 숨기지 않는다', () => {
    const legacyEnded = baseRow({
        membership_id: 'membership-old',
        membership_state: 'ended',
        is_current: false,
        starts_at: '2025-01-01T00:00:00Z',
    });
    const legacyCurrent = baseRow({
        membership_id: 'membership-current',
        starts_at: '2026-01-01T00:00:00Z',
    });
    const canonicalOnly = baseRow({
        membership_id: 'membership-only',
        legacy_member_directory_id: null,
        person_id: 'person-canonical-only',
    });

    const selected = selectCanonicalRosterRows([legacyEnded, legacyCurrent, canonicalOnly]);

    assert.deepEqual(
        selected.map(row => row.membership_id).sort(),
        ['membership-current', 'membership-only'],
    );
});

test('상세 매핑은 legacy id와 canonical 조직 필드를 함께 보존한다', () => {
    const mapped = mapCanonicalDirectoryRow(baseRow({
        membership_state: 'dormant',
        is_current: false,
        is_dormant: true,
        spouse_name: '배우자',
    }));

    assert.equal(mapped.id, 'directory-route');
    assert.equal(mapped.membership_id, 'membership-default');
    assert.equal(mapped.departments.name, '청년부');
    assert.equal(mapped.groups.name, '믿음');
    assert.equal(mapped.is_linked, true);
});

test('canonical-only 상세 매핑은 명시한 membership id를 route key로 쓰고 legacy id는 null로 보존한다', () => {
    const mapped = mapCanonicalDirectoryRow(baseRow({
        membership_id: 'membership-only',
        legacy_member_directory_id: null,
    }), { routeIdentity: 'membership' });

    assert.equal(mapped.id, 'membership-only');
    assert.equal(mapped.membership_id, 'membership-only');
    assert.equal(mapped.legacy_member_directory_id, null);
    assert.equal(mapped.route_identity, 'membership');
});

test('canonical row의 명부 route identity는 legacy alias 유무로만 정한다', () => {
    assert.equal(routeIdentityForCanonicalRow(baseRow()), 'legacy');
    assert.equal(routeIdentityForCanonicalRow(baseRow({ legacy_member_directory_id: null })), 'membership');
});

test('상세 href는 canonical-only를 membership identity로 열고 누락 키는 차단한다', () => {
    const legacy = mapCanonicalDirectoryRow(baseRow());
    const canonicalOnly = mapCanonicalDirectoryRow(baseRow({
        membership_id: 'membership/only',
        legacy_member_directory_id: null,
    }), { routeIdentity: 'membership' });

    assert.equal(getCanonicalMemberDetailHref(legacy), '/members/directory-route');
    assert.equal(
        getCanonicalMemberDetailHref(canonicalOnly),
        '/members/membership%2Fonly?identity=membership',
    );
    assert.equal(
        getCanonicalMemberDetailHref({ route_identity: 'legacy', legacy_member_directory_id: null }),
        null,
    );
    assert.equal(
        getCanonicalMemberDetailHref({ route_identity: 'membership', membership_id: null }),
        null,
    );
});

test('소속 이력 매핑은 membership id를 UI 행 key로 사용한다', () => {
    const mapped = mapCanonicalMembershipRow(baseRow({
        membership_id: 'membership-ended',
        membership_state: 'ended',
        is_current: false,
        legacy_member_directory_id: null,
    }));

    assert.equal(mapped.id, 'membership-ended');
    assert.equal(mapped.membership_id, 'membership-ended');
    assert.equal(mapped.legacy_member_directory_id, null);
    assert.equal(mapped.status, 'ended');
});
