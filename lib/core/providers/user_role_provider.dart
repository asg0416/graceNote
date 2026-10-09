import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/settings_provider.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppRole {
  admin('관리자'),
  leader('조장'),
  member('일반 회원');

  final String label;
  const AppRole(this.label);
}

/// 사용자가 소속된 모든 그룹과 역할 정보를 분석하는 프로바이더
final availableMembershipsProvider = Provider<List<UserMembership>>((ref) {
  final profileState = ref.watch(userProfileProvider);
  final groupsState = ref.watch(userGroupsProvider);
  final profile = profileState.hasError ? null : profileState.valueOrNull;
  final groups = groupsState.hasError
      ? <Map<String, dynamic>>[]
      : groupsState.valueOrNull ?? [];

  final List<UserMembership> memberships = [];

  // 1. 개별 그룹 소속 정보 추가
  for (final g in groups) {
    memberships.add(UserMembership.fromMap(g));
  }

  // 2. 전체 관리자 권한 (별도 항목으로 추가)
  final isGlobalAdmin = profile?.role == 'admin' || profile?.isMaster == true;
  if (isGlobalAdmin) {
    memberships.add(UserMembership(
      groupId: 'global_admin',
      groupName: '전체',
      roleInGroup: 'admin',
    ));
  }

  return memberships;
});

/// 호환성을 위해 유지: 현재 가능한 역할 종류만 반환
final availableRolesProvider = Provider<List<AppRole>>((ref) {
  final memberships = ref.watch(availableMembershipsProvider);
  final Set<AppRole> roles = {
    if (ref.watch(userProfileProvider).valueOrNull != null) AppRole.member,
  };

  for (final m in memberships) {
    if (m.roleInGroup == 'admin') roles.add(AppRole.admin);
    if (m.roleInGroup == 'leader') roles.add(AppRole.leader);
    if (m.roleInGroup == 'member') roles.add(AppRole.member);
  }

  return roles.toList()
    ..sort((a, b) =>
        AppRole.values.indexOf(a).compareTo(AppRole.values.indexOf(b)));
});

/// 현재 활성화된 소속(그룹+역할) 정보를 관리하는 프로바이더
final activeMembershipProvider =
    StateNotifierProvider<ActiveMembershipNotifier, UserMembership?>((ref) {
  final prefs = ref.watch(sharedPreferencesProvider);
  final memberships = ref.watch(availableMembershipsProvider);
  return ActiveMembershipNotifier(ref, prefs, memberships);
});

class ActiveMembershipNotifier extends StateNotifier<UserMembership?> {
  final Ref ref;
  final SharedPreferences prefs;
  final List<UserMembership> availableMemberships;
  static const String _membershipGroupKey = 'active_membership_group_id';
  static const String _membershipRoleKey = 'active_membership_role';

  bool get hasStoredWorkSpace {
    final role = prefs.getString(_membershipRoleKey);
    return role != null &&
        role != 'personal' &&
        role != 'member' &&
        prefs.getString(_membershipGroupKey) != null;
  }

  ActiveMembershipNotifier(this.ref, this.prefs, this.availableMemberships)
      : super(null) {
    _initMembership();
  }

  void _initMembership() {
    final savedGroupId = prefs.getString(_membershipGroupKey);
    final savedRole = prefs.getString(_membershipRoleKey);

    if (savedRole == 'personal') {
      state = null;
      return;
    }

    if (savedGroupId != null && savedRole != null && savedRole != 'member') {
      try {
        final savedMembership = availableMemberships.firstWhere(
            (m) => m.groupId == savedGroupId && m.roleInGroup == savedRole);
        state = savedMembership;
        return;
      } catch (_) {}
    }

    _setDefaultMembership();
  }

  void _setDefaultMembership() {
    // Every account starts in its personal space. This is a display mode,
    // never a synthetic membership or a database role grant.
    state = null;
  }

  Future<void> setPersonalSpace() async {
    state = null;
    await prefs.remove(_membershipGroupKey);
    await prefs.setString(_membershipRoleKey, 'personal');
  }

  Future<void> setMembership(UserMembership membership) async {
    if (!availableMemberships.any((item) =>
        item.groupId == membership.groupId &&
        item.roleInGroup == membership.roleInGroup)) {
      return;
    }
    if (membership.roleInGroup == 'member') {
      await setPersonalSpace();
      return;
    }
    state = membership;
    await prefs.setString(_membershipGroupKey, membership.groupId);
    await prefs.setString(_membershipRoleKey, membership.roleInGroup);
  }

  void reset() {
    prefs.remove(_membershipGroupKey);
    prefs.remove(_membershipRoleKey);
    _setDefaultMembership();
  }
}

/// 현재 활성화된 역할을 관리하는 프로바이더 (activeMembershipProvider에 의존하도록 변경)
final activeRoleProvider = Provider<AppRole?>((ref) {
  final activeMembership = ref.watch(activeMembershipProvider);
  if (activeMembership == null) {
    final profile = ref.watch(userProfileProvider);
    // Personal history and notes do not require a current church group.
    // This grants no leader/admin role and does not invent a membership.
    if (profile.valueOrNull != null) return AppRole.member;
    return null;
  }

  switch (activeMembership.roleInGroup) {
    case 'admin':
      return AppRole.admin;
    case 'leader':
      return AppRole.leader;
    default:
      return AppRole.member;
  }
});

/// Personal space only shows real memberships active in the displayed week.
/// Member groups come first; leading a group also permits personal reading.
List<Map<String, dynamic>> personalSpaceGroups(
    List<Map<String, dynamic>> groups, DateTime week) {
  final seen = <String>{};
  final active = groups.where((g) {
    final membership = UserMembership.fromMap(g);
    return membership.groupId.isNotEmpty &&
        membership.groupId != 'global_admin' &&
        membership.isActiveOnWeek(week);
  }).toList();
  active.sort((a, b) => (a['role_in_group'] == 'member' ? 0 : 1)
      .compareTo(b['role_in_group'] == 'member' ? 0 : 1));
  return active.where((g) => seen.add(g['group_id'].toString())).toList();
}
