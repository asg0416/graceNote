import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/settings_provider.dart';
import 'package:grace_note/core/providers/user_role_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _account = ProfileModel(
  id: 'account-a',
  fullName: '테스트 계정',
  churchId: 'church-a',
);

UserMembership _membership({
  required String groupId,
  required String groupName,
  required String role,
  String? departmentId = 'department-a',
  String? churchId = 'church-a',
}) {
  return UserMembership(
    groupId: groupId,
    groupName: groupName,
    roleInGroup: role,
    departmentId: departmentId,
    churchId: churchId,
  );
}

ProviderContainer _container(
  SharedPreferences prefs,
  List<UserMembership> memberships, {
  ProfileModel? profile,
  Stream<List<Map<String, dynamic>>>? groupsStream,
}) {
  return ProviderContainer(
    overrides: [
      // Keep the same preference boundary used by the application provider.
      sharedPreferencesProvider.overrideWithValue(prefs),
      availableMembershipsProvider.overrideWithValue(memberships),
      userProfileProvider
          .overrideWith((ref) => Stream.value(profile ?? _account)),
      userGroupsProvider.overrideWith(
          (ref) => groupsStream ?? Stream.value(<Map<String, dynamic>>[])),
    ],
  );
}

Future<SharedPreferences> _prefs([
  Map<String, Object> initialValues = const <String, Object>{},
]) async {
  SharedPreferences.setMockInitialValues(initialValues);
  return SharedPreferences.getInstance();
}

Future<void> _loadRoleInputs(ProviderContainer container) async {
  await container.read(userProfileProvider.future);
  await container.read(userGroupsProvider.future);
}

Map<String, dynamic> _group({
  required String id,
  required String name,
  required String role,
  String? startsAt,
  String? endsAt,
}) {
  return {
    'group_id': id,
    'group_name': name,
    'role_in_group': role,
    'church_id': 'church-a',
    'department_id': 'department-a',
    if (startsAt != null) 'membership_starts_at': startsAt,
    if (endsAt != null) 'membership_ends_at': endsAt,
  };
}

void main() {
  test('소속 조회 실패 시 화면 예외 없이 업무 권한을 비운다', () async {
    final prefs = await _prefs();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      userProfileProvider.overrideWith((ref) => Stream.value(_account)),
      userGroupsProvider
          .overrideWith((ref) => Stream.error(StateError('offline'))),
    ]);
    addTearDown(container.dispose);
    await container.read(userProfileProvider.future);
    await expectLater(
        container.read(userGroupsProvider.future), throwsStateError);
    expect(container.read(availableMembershipsProvider), isEmpty);
    expect(container.read(activeMembershipProvider), isNull);
  });

  final leader = _membership(
    groupId: 'group-a',
    groupName: 'A조',
    role: 'leader',
  );
  final otherGroupMember = _membership(
    groupId: 'group-b',
    groupName: 'B조',
    role: 'member',
  );
  final administrator = _membership(
    groupId: 'global_admin',
    groupName: '전체',
    role: 'admin',
    departmentId: null,
  );

  test('조장 단독 소속은 개인 공간과 조장 업무 공간을 오간다', () async {
    final prefs = await _prefs();
    final container = _container(prefs, [leader]);
    addTearDown(container.dispose);
    await _loadRoleInputs(container);

    final notifier = container.read(activeMembershipProvider.notifier);
    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);

    await notifier.setMembership(leader);
    expect(container.read(activeMembershipProvider), same(leader));
    expect(container.read(activeRoleProvider), AppRole.leader);

    await notifier.setPersonalSpace();
    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);
    expect(prefs.getString('active_membership_group_id'), isNull);
    expect(prefs.getString('active_membership_role'), 'personal');
  });

  test('조장과 다른 조 일반 회원 소속에서 일반 회원 선택은 개인 공간이다', () async {
    final prefs = await _prefs();
    final container = _container(prefs, [leader, otherGroupMember]);
    addTearDown(container.dispose);
    await _loadRoleInputs(container);

    final notifier = container.read(activeMembershipProvider.notifier);
    await notifier.setMembership(leader);
    expect(container.read(activeRoleProvider), AppRole.leader);

    await notifier.setMembership(otherGroupMember);
    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);
    expect(prefs.getString('active_membership_group_id'), isNull);
    expect(prefs.getString('active_membership_role'), 'personal');
  });

  test('관리자 소속으로 전환하면 관리자 역할을 사용한다', () async {
    final prefs = await _prefs();
    final container = _container(prefs, [administrator]);
    addTearDown(container.dispose);

    final notifier = container.read(activeMembershipProvider.notifier);
    await notifier.setMembership(administrator);

    expect(container.read(activeMembershipProvider), same(administrator));
    expect(container.read(activeRoleProvider), AppRole.admin);
    expect(prefs.getString('active_membership_group_id'), 'global_admin');
    expect(prefs.getString('active_membership_role'), 'admin');
  });

  test('소속이 없는 로그인 계정은 개인 공간과 일반 회원 역할로 시작한다', () async {
    final prefs = await _prefs();
    final container = _container(prefs, const <UserMembership>[]);
    addTearDown(container.dispose);
    await _loadRoleInputs(container);

    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);
  });

  test('새 notifier가 저장된 개인 공간을 복구한다', () async {
    final prefs = await _prefs();
    final first = _container(prefs, [leader]);
    final firstNotifier = first.read(activeMembershipProvider.notifier);
    await firstNotifier.setMembership(leader);
    await firstNotifier.setPersonalSpace();
    first.dispose();

    final second = _container(prefs, [leader]);
    addTearDown(second.dispose);
    await _loadRoleInputs(second);

    expect(second.read(activeMembershipProvider), isNull);
    expect(second.read(activeRoleProvider), AppRole.member);
    expect(prefs.getString('active_membership_group_id'), isNull);
    expect(prefs.getString('active_membership_role'), 'personal');
  });

  test('저장된 조장이 사라지면 개인 공간으로 fallback한다', () async {
    final prefs = await _prefs(<String, Object>{
      'active_membership_group_id': 'group-gone',
      'active_membership_role': 'leader',
    });
    final container = _container(prefs, const <UserMembership>[]);
    addTearDown(container.dispose);
    await _loadRoleInputs(container);

    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);
  });

  test('available 목록에 없는 임의 membership은 현재 공간을 바꾸지 않는다', () async {
    final prefs = await _prefs();
    final container = _container(prefs, [leader]);
    addTearDown(container.dispose);
    final notifier = container.read(activeMembershipProvider.notifier);
    final arbitraryMembership = _membership(
      groupId: 'group-forged',
      groupName: '임의 조',
      role: 'admin',
    );

    await notifier.setMembership(leader);
    await notifier.setMembership(arbitraryMembership);

    expect(container.read(activeMembershipProvider), same(leader));
    expect(container.read(activeRoleProvider), AppRole.leader);
    expect(prefs.getString('active_membership_group_id'), 'group-a');
    expect(prefs.getString('active_membership_role'), 'leader');
  });

  test('personalSpaceGroups는 해당 주차의 member와 leader 조만 member 우선으로 반환한다', () {
    final groups = [
      _group(id: 'group-leader', name: '조장 조', role: 'leader'),
      _group(id: 'group-member', name: '조원 조', role: 'member'),
      _group(id: 'group-member', name: '조원 조 중복', role: 'leader'),
      _group(
        id: 'group-ended',
        name: '종료 조',
        role: 'member',
        endsAt: '2026-09-05T14:59:59Z',
      ),
      _group(
        id: 'group-future',
        name: '예정 조',
        role: 'leader',
        startsAt: '2026-09-12T15:00:00Z',
      ),
      _group(id: 'global_admin', name: '전체', role: 'admin'),
    ];

    final result = personalSpaceGroups(groups, DateTime(2026, 9, 6));

    expect(
      result.map((group) => group['group_id']),
      ['group-member', 'group-leader'],
    );
    expect(
      result.map((group) => group['role_in_group']),
      ['member', 'leader'],
    );
  });

  test('개인 공간 역할은 groups 스트림 오류가 있어도 profile 로딩 후 일반 회원이다', () async {
    final prefs = await _prefs();
    final container = _container(
      prefs,
      const <UserMembership>[],
      groupsStream: Stream<List<Map<String, dynamic>>>.error(
        StateError('membership read failed'),
      ),
    );
    addTearDown(container.dispose);

    await container.read(userProfileProvider.future);
    await expectLater(
      container.read(userGroupsProvider.future),
      throwsA(isA<StateError>()),
    );

    expect(container.read(activeMembershipProvider), isNull);
    expect(container.read(activeRoleProvider), AppRole.member);
  });
}
