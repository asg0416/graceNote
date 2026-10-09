import 'package:grace_note/core/providers/membership_refresh.dart';
import 'package:grace_note/core/repositories/account_memberships.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/utils/record_completion_status.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';

// Repository Providers
final repositoryProvider = Provider((ref) => GraceNoteRepository());

// Current User Profile Provider (Auth linked & Real-time Reactive)
final userProfileProvider = StreamProvider<ProfileModel?>((ref) async* {
  // Token refreshes must not destroy a working profile subscription.
  // Only an actual account change rebuilds this provider.
  ref.watch(authStateProvider
      .select((_) => Supabase.instance.client.auth.currentUser?.id));

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) {
    yield null;
    return;
  }

  ProfileModel? lastKnownProfile;

  try {
    final initialProfile = await Supabase.instance.client
        .from('profiles')
        .select()
        .eq('id', user.id)
        .maybeSingle();

    if (initialProfile != null) {
      lastKnownProfile = ProfileModel.fromJson(initialProfile);
      yield lastKnownProfile;
    }
  } catch (e) {
    debugPrint(
        'userProfileProvider: Initial profile fetch failed, falling back to realtime stream: $e');
  }

  // [FIX] 웹소켓 끊김/초기 네트워크 에러 시 무한 재시도로 강력하게 복구
  while (true) {
    try {
      final stream = Supabase.instance.client
          .from('profiles')
          .stream(primaryKey: ['id'])
          .eq('id', user.id)
          .map((data) {
            if (data.isEmpty) return lastKnownProfile;
            lastKnownProfile = ProfileModel.fromJson(data.first);
            return lastKnownProfile;
          })
          // [FIX] RealtimeSubscribeException(timedOut) 등 Realtime 에러를 stream 레벨에서 흡수
          // yield* 로 에러가 전파되기 전에 차단하여 provider가 AsyncError로 전환되지 않도록 방지
          .handleError((e) {
            debugPrint(
                'userProfileProvider: Realtime stream error (swallowed, will retry): $e');
          })
          .distinct();

      yield* stream;

      // 스트림이 예기치 않게 종료된 경우 2초 대기 후 다시 열기 시도
      await Future.delayed(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('userProfileProvider: Unexpected error, retrying in 2s: $e');
      await Future.delayed(const Duration(seconds: 2));
    }
  }
});

// [NEW] Helper provider for a definitive profile fetch (used to speed up redirection)
final userProfileFutureProvider = FutureProvider<ProfileModel?>((ref) async {
  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return null;

  // Retry up to 10 times for the profile to appear (DB trigger delay can be high under load)
  for (int i = 0; i < 10; i++) {
    try {
      final response = await Supabase.instance.client
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      if (response != null) {
        final profile = ProfileModel.fromJson(response);
        if (profile.isOnboardingComplete) {
          debugPrint('userProfileFutureProvider: Found completed profile');
          return profile;
        }
        debugPrint(
            'userProfileFutureProvider: Found profile but onboarding incomplete. Retrying...');
      }
    } catch (e) {
      debugPrint(
          'userProfileFutureProvider: Fetch attempt ${i + 1} failed: $e');
      // [FIX] Failed to fetch 등 네트워크 에러 시에도 잠시 대기 후 재시도
    }
    await Future.delayed(const Duration(milliseconds: 500));
  }
  debugPrint(
      'userProfileFutureProvider: Failed to find completed profile after retires');
  return null;
});

// Auth State Provider
final authStateProvider = StreamProvider<AuthState>((ref) {
  // Use a broadcast stream to allow multiple listeners
  return Supabase.instance.client.auth.onAuthStateChange.handleError((e) {
    // [ROOT CAUSE FIX] Ignore transient PKCE errors on web refresh
    if (e.toString().contains('Code verifier')) {
      debugPrint('Ignoring transient PKCE error: $e');
      return;
    }
    throw e;
  });
});

/// The prayer feed cache is tied to the active auth identity. A retained
/// provider from a prior account clears itself as soon as auth changes.
final prayerFeedAuthenticatedAccountIdProvider = Provider<String?>((ref) {
  ref.watch(authStateProvider
      .select((_) => Supabase.instance.client.auth.currentUser?.id));
  return Supabase.instance.client.auth.currentUser?.id;
});

// All churches available for selection
final allChurchesProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final response =
      await Supabase.instance.client.from('churches').select('id, name');

  return (response as List)
      .map<Map<String, dynamic>>((e) => {
            'id': e['id'],
            'name': e['name'],
          })
      .toList();
});

// Fetch single church name by ID
final churchNameProvider =
    FutureProvider.family<String, String>((ref, churchId) async {
  final response = await Supabase.instance.client
      .from('churches')
      .select('name')
      .eq('id', churchId)
      .single();
  return response['name'] as String;
});

// Fetch single department name by ID
final departmentNameProvider =
    FutureProvider.family<String, String>((ref, departmentId) async {
  final response = await Supabase.instance.client
      .from('departments')
      .select('name')
      .eq('id', departmentId)
      .single();
  return response['name'] as String;
});

// All groups in the church
final churchGroupsProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, churchId) async {
  final response = await Supabase.instance.client
      .from('groups')
      .select('id, name')
      .eq('church_id', churchId)
      .eq('is_active', true);

  return (response as List)
      .map<Map<String, dynamic>>((e) => {
            'id': e['id'],
            'name': e['name'],
          })
      .toList();
});

// [NEW] Get all existing week dates for navigation restriction
final availableWeeksProvider =
    StreamProvider.family<List<DateTime>, String>((ref, churchId) {
  return Supabase.instance.client
      .from('weeks')
      .stream(primaryKey: ['id'])
      .eq('church_id', churchId)
      .order('week_date', ascending: false) // 최신순 정렬
      .map((data) {
        return data.where((e) => e['is_active'] != false).map<DateTime>((e) {
          return DateTime.parse(e['week_date'] as String);
        }).toList();
      })
      .handleError((e) {
        debugPrint('availableWeeksProvider error: $e');
        return <DateTime>[];
      });
});

// User's assigned groups (Real-time Reactive)
final userGroupsProvider = StreamProvider<List<Map<String, dynamic>>>((ref) {
  // Keep the confirmed membership list across token refreshes/reconnects.
  // Sign-out or a different account still rebuilds the provider.
  ref.watch(authStateProvider
      .select((_) => Supabase.instance.client.auth.currentUser?.id));

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return Stream.value([]);

  final controller = StreamController<List<Map<String, dynamic>>>();
  var hasConfirmedMemberships = false;

  final refresh = MembershipRefresh(
    load: () => _fetchUserGroups(user.id),
    onError: (error) {
      final code = error is PostgrestException ? error.code : error.runtimeType;
      debugPrint('userGroupsProvider: membership read failed ($code)');
      if (!hasConfirmedMemberships && !controller.isClosed) {
        controller.addError(error);
      }
    },
    publish: (rows) {
      if (!controller.isClosed) {
        hasConfirmedMemberships = true;
        controller.add(rows);
      }
    },
  );

  Future<void> triggerUpdate() async {
    await Future.delayed(const Duration(milliseconds: 200));
    refresh.request();
  }

  // Initial fetch
  triggerUpdate();

  // Account changes and canonical memberships refresh the role list.
  final profileSub = Supabase.instance.client
      .from('profiles')
      .stream(primaryKey: ['id'])
      .eq('id', user.id)
      .listen(
        (_) => triggerUpdate(),
        onError: (e, stack) {
          debugPrint('userGroupsProvider: profile stream error: $e');
          refresh.request();
        },
      );

  StreamSubscription<List<Map<String, dynamic>>>? membershipSub;
  Supabase.instance.client
      .from('profiles')
      .select('person_id')
      .eq('id', user.id)
      .maybeSingle()
      .then((profile) {
    final personId = profile?['person_id']?.toString();
    if (personId == null || personId.isEmpty || controller.isClosed) {
      return;
    }

    membershipSub = Supabase.instance.client
        .from('memberships')
        .stream(primaryKey: ['id'])
        .eq('person_id', personId)
        .listen(
          (_) => triggerUpdate(),
          onError: (e, stack) {
            debugPrint('userGroupsProvider: memberships stream error: $e');
            refresh.request();
          },
        );
  }).catchError((e) {
    debugPrint('userGroupsProvider: failed to subscribe memberships: $e');
  });

  ref.onDispose(() {
    refresh.dispose();
    profileSub.cancel();
    membershipSub?.cancel();
    controller.close();
  });

  return controller.stream;
});

// Keep seasonal display rules while reading identity only from canonical membership rows.
Future<List<Map<String, dynamic>>> _fetchUserGroups(String profileId) async {
  final rows =
      await fetchAccountMembershipRows(Supabase.instance.client, profileId);
  final seasonAwareRows =
      await _overlayAppliedSeasonGroupPeriodsForUserRows(rows);
  return _normalizeUserGroupRows(seasonAwareRows,
      roleKey: 'role', source: 'phase2');
}

String _dateText(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

Future<List<dynamic>> _overlayAppliedSeasonGroupPeriodsForUserRows(
    List<dynamic> rows) async {
  if (rows.isEmpty) return rows;

  final today = _dateOnly(DateTime.now());
  final todayText = _dateText(today);
  final copiedRows = rows
      .whereType<Map>()
      .map((row) => Map<String, dynamic>.from(row))
      .toList();
  final rowsByDepartment = <String, List<Map<String, dynamic>>>{};

  for (final row in copiedRows) {
    final group = row['groups'];
    if (group is! Map) continue;
    final departmentId = group['department_id']?.toString();
    if (departmentId == null || departmentId.isEmpty) continue;
    rowsByDepartment.putIfAbsent(departmentId, () => []).add(row);
  }

  if (rowsByDepartment.isEmpty) return copiedRows;

  for (final entry in rowsByDepartment.entries) {
    try {
      final seasons = await Supabase.instance.client
          .from('regrouping_seasons')
          .select('id')
          .eq('department_id', entry.key)
          .eq('status', 'applied')
          .lte('effective_week_date', todayText)
          .or('end_week_date.is.null,end_week_date.gte.$todayText')
          .order('effective_week_date', ascending: false)
          .limit(1);

      final seasonRows = List<Map<String, dynamic>>.from(seasons);
      if (seasonRows.isEmpty) continue;
      final seasonId = seasonRows.first['id']?.toString();
      if (seasonId == null || seasonId.isEmpty) continue;

      final groupIds = entry.value
          .map((row) => row['group_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      if (groupIds.isEmpty) continue;

      final planRows = await Supabase.instance.client
          .from('regrouping_plan_groups')
          .select(
              'source_group_id, starts_week_date, ends_week_date, plan_status')
          .eq('season_id', seasonId)
          .inFilter('source_group_id', groupIds);

      final planByGroupId = {
        for (final row in List<Map<String, dynamic>>.from(planRows))
          if (row['source_group_id'] != null)
            row['source_group_id'].toString(): row,
      };

      for (final row in entry.value) {
        final groupId = row['group_id']?.toString();
        final plan = groupId == null ? null : planByGroupId[groupId];
        if (plan == null || row['groups'] is! Map) continue;
        final group = Map<String, dynamic>.from(row['groups'] as Map);
        row['groups'] = {
          ...group,
          'active_from': plan['starts_week_date']?.toString(),
          'ended_at': plan['ends_week_date']?.toString(),
          'season_plan_period_applied': true,
          'season_plan_status': plan['plan_status']?.toString(),
        };
      }
    } catch (e) {
      debugPrint('userGroupsProvider: season group period overlay failed: $e');
    }
  }

  return copiedRows;
}

List<Map<String, dynamic>> _normalizeUserGroupRows(
  List<dynamic> rows, {
  required String roleKey,
  required String source,
}) {
  final today = _dateOnly(DateTime.now());

  final List<Map<String, dynamic>> rawGroups = rows
      .map<Map<String, dynamic>>((e) {
        return {
          'group_id': e['group_id']?.toString() ?? '',
          'group_name': e['groups']?['name']?.toString() ?? '알 수 없는 조',
          'church_id': e['groups']?['church_id']?.toString() ?? '',
          'department_id': e['groups']?['department_id']
              ?.toString(), // [NEW] Added department_id
          'color_hex':
              e['groups']?['color_hex']?.toString() ?? '', // [NEW] 조 색상 추가
          'department_name':
              e['groups']?['departments']?['name']?.toString() ?? '부서 미정',
          'profile_mode':
              e['groups']?['departments']?['profile_mode']?.toString() ??
                  'individual',
          'role_in_group': (e[roleKey] ?? 'member').toString(),
          'is_new_member_group': e['groups']?['is_new_member_group'] ?? false,
          'climbing_threshold': e['groups']?['climbing_threshold'],
          'phase2_membership_id':
              source == 'phase2' ? e['id']?.toString() : null,
          'membership_starts_at': source == 'phase2'
              ? e['starts_at']?.toString()
              : e['joined_at']?.toString(),
          'membership_ends_at':
              source == 'phase2' ? e['ends_at']?.toString() : null,
          'membership_status': source == 'phase2'
              ? e['status']?.toString()
              : (e['is_active'] == false ? 'inactive' : 'active'),
          'group_is_active': e['groups']?['is_active'],
          'group_active_from': e['groups']?['active_from']?.toString(),
          'group_ended_at': e['groups']?['ended_at']?.toString(),
          'season_plan_period_applied':
              e['groups']?['season_plan_period_applied'] == true,
          'season_plan_status': e['groups']?['season_plan_status']?.toString(),
          'membership_source': source,
        };
      })
      .where((g) => _isGroupMembershipSelectable(g, today))
      .toList();

  // [UNIQUE] 중복 데이터 제거 (group_id와 role_in_group의 조합이 동일한 경우 제거)
  final Set<String> seen = {};
  final groups = rawGroups.where((g) {
    final key = '${g['group_id']}_${g['role_in_group']}';
    if (seen.contains(key)) return false;
    seen.add(key);
    return true;
  }).toList();

  // [ROLE PRIORITY] 정렬 로직 추가: 관리자 > 조장 > 조원 순으로 정렬하여 대표 소속 결정 시 유리하게 함
  groups.sort((a, b) {
    final roleA = a['role_in_group'];
    final roleB = b['role_in_group'];

    int getPriority(String role) {
      if (role == 'admin') return 0;
      if (role == 'leader') return 1;
      return 2;
    }

    return getPriority(roleA).compareTo(getPriority(roleB));
  });

  return groups;
}

DateTime _dateOnly(DateTime value) =>
    DateTime(value.year, value.month, value.day);

DateTime? _parseDateOnly(dynamic value) {
  if (value == null) return null;
  final parsed = DateTime.tryParse(value.toString());
  if (parsed == null) return null;
  final local = parsed.toLocal();
  return DateTime(local.year, local.month, local.day);
}

bool _startsOnOrBeforeToday(dynamic value, DateTime today) {
  final date = _parseDateOnly(value);
  return date == null || !date.isAfter(today);
}

bool _endsOnOrAfterToday(dynamic value, DateTime today) {
  final date = _parseDateOnly(value);
  return date == null || !date.isBefore(today);
}

bool _isGroupMembershipActiveOn(Map<String, dynamic> group, DateTime today) {
  return group['group_is_active'] != false &&
      _startsOnOrBeforeToday(group['membership_starts_at'], today) &&
      _endsOnOrAfterToday(group['membership_ends_at'], today) &&
      _startsOnOrBeforeToday(group['group_active_from'], today) &&
      _endsOnOrAfterToday(group['group_ended_at'], today);
}

bool _rangesOverlap(
  dynamic firstStart,
  dynamic firstEnd,
  dynamic secondStart,
  dynamic secondEnd,
) {
  final aStart = _parseDateOnly(firstStart);
  final aEnd = _parseDateOnly(firstEnd);
  final bStart = _parseDateOnly(secondStart);
  final bEnd = _parseDateOnly(secondEnd);

  if (aEnd != null && bStart != null && aEnd.isBefore(bStart)) return false;
  if (bEnd != null && aStart != null && bEnd.isBefore(aStart)) return false;
  return true;
}

bool _isGroupMembershipSelectable(Map<String, dynamic> group, DateTime today) {
  if (_isGroupMembershipActiveOn(group, today)) return true;

  final role = group['role_in_group']?.toString();
  final membershipStatus = group['membership_status']?.toString();

  // 조장은 조 활성 기간이 오늘 이전에 끝났더라도, 현재 적용 시즌에 남아 있는
  // 조라면 과거 출석/기도 보정이 필요할 수 있다. 삭제/종료된 조까지 다시
  // 노출하지 않도록 plan_status=active인 시즌 조만 허용한다.
  return role == 'leader' &&
      membershipStatus != 'inactive' &&
      group['group_is_active'] != false &&
      group['season_plan_period_applied'] == true &&
      group['season_plan_status'] == 'active' &&
      _rangesOverlap(
        group['membership_starts_at'],
        group['membership_ends_at'],
        group['group_active_from'],
        group['group_ended_at'],
      );
}

// Selected Week Provider (Current context for app — 기도소식 화면용)
final selectedWeekDateProvider = StateProvider<DateTime>((ref) {
  final now = DateTime.now();
  // Snap to the most recent Sunday (or today if it's Sunday)
  return DateTime(now.year, now.month, now.day)
      .subtract(Duration(days: now.weekday % 7));
});

/// 기록(출석/기도) 화면 전용 주차 선택 상태.
/// 기도소식 화면의 날짜 변경이 기록 화면에 영향을 주지 않도록 분리.
final attendanceSelectedWeekProvider = StateProvider<DateTime>((ref) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day)
      .subtract(Duration(days: now.weekday % 7));
});

final regroupingSeasonForWeekProvider =
    FutureProvider.family<Map<String, dynamic>?, String>((ref, key) async {
  final separatorIndex = key.indexOf(':');
  if (separatorIndex <= 0 || separatorIndex >= key.length - 1) return null;

  final departmentId = key.substring(0, separatorIndex);
  final weekDate = DateTime.tryParse(key.substring(separatorIndex + 1));
  if (departmentId.isEmpty || weekDate == null) return null;

  return ref
      .watch(repositoryProvider)
      .getRegroupingSeasonForWeek(departmentId, weekDate);
});

// [NEW] Attendance Screen Action Trigger Provider
enum AttendanceAction { share, addMember }

final attendanceActionProvider =
    StateProvider<AttendanceAction?>((ref) => null);

/// 대시보드에서 등록/수정 버튼을 통해 진입했을 때 출석체크 팝업을 즉시 띄우기 위한 트리거.
final shouldAutoOpenAttendanceCheckProvider =
    StateProvider<bool>((ref) => false);

/// 사용자가 텍스트 입력 중인지 추적하는 전역 가드.
/// true일 때 백그라운드 resume 시 data provider invalidation을 건너뜁니다.
final isUserEditingProvider = StateProvider<bool>((ref) => false);

// Week ID Provider (Computed from selected date)
final weekIdProvider =
    FutureProvider.family<String?, String>((ref, String churchId) async {
  final date = ref.watch(selectedWeekDateProvider);
  final groupsAsync = ref.watch(userGroupsProvider);
  final groups = groupsAsync.value ?? [];

  // 현재 교회의 조장이나 관리자인지 확인
  final isAuthorized = groups.any((g) =>
      g['church_id'] == churchId &&
      (g['role_in_group'] == 'leader' || g['role_in_group'] == 'admin'));

  return ref
      .watch(repositoryProvider)
      .getOrCreateWeek(churchId, date, createIfMissing: isAuthorized);
});

/// 주차 화면이 다른 날짜로 이동해도 이전 주차 조회 결과를 잠시 보관합니다.
/// 선택 주차 provider를 직접 구독하면 날짜를 되돌릴 때 같은 주차를 다시
/// 요청하므로, 교회와 날짜를 키로 분리해 조회 결과를 캐시합니다.
final weekIdForDateProvider =
    FutureProvider.autoDispose.family<String?, String>((ref, key) async {
  _retainPrayerWeekCache(ref);
  final parts = key.split(':');
  if (parts.length != 2) return null;
  final churchId = parts[0];
  final weekDate = DateTime.tryParse(parts[1]);
  if (churchId.isEmpty || weekDate == null) return null;

  final groupsAsync = ref.watch(userGroupsProvider);
  final groups = groupsAsync.value ?? const <Map<String, dynamic>>[];
  final isAuthorized = groups.any((group) =>
      group['church_id'] == churchId &&
      (group['role_in_group'] == 'leader' ||
          group['role_in_group'] == 'admin'));
  return ref.watch(repositoryProvider).getOrCreateWeek(
        churchId,
        weekDate,
        createIfMissing: isAuthorized,
      );
});

String prayerWeekCacheKey(DateTime date) {
  final sunday = DateTime(date.year, date.month, date.day)
      .subtract(Duration(days: date.weekday % 7));
  final month = sunday.month.toString().padLeft(2, '0');
  final day = sunday.day.toString().padLeft(2, '0');
  return '${sunday.year}-$month-$day';
}

/// In-memory feed keys include account and active workspace to prevent a
/// retained week from being reused after an account or role-space change.
String prayerFeedCacheKey({
  required String accountId,
  required String workspaceKey,
  required String resourceId,
  required String churchId,
  required DateTime date,
}) =>
    '$accountId:$workspaceKey:$resourceId:$churchId:${prayerWeekCacheKey(date)}';

void _retainPrayerWeekCache(Ref ref) {
  final link = ref.keepAlive();
  final timer = Timer(const Duration(minutes: 5), link.close);
  ref.onDispose(timer.cancel);
}

/// 기도소식 화면용 조별 데이터. 날짜별로 캐시하고 화면을 벗어난 뒤에도
/// 5분간 유지해 주차를 오갈 때 같은 서버 조회를 반복하지 않습니다.
final weeklyPrayerFeedDataProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, String>((ref, key) async {
  _retainPrayerWeekCache(ref);
  final parts = key.split(':');
  if (parts.length != 5) return {'prayers': [], 'record_submission': null};
  final accountId = parts[0];
  final groupId = parts[2];
  final churchId = parts[3];
  final weekDate = parts[4];
  final activeAccountId = ref.watch(prayerFeedAuthenticatedAccountIdProvider);
  if (accountId.isEmpty ||
      groupId.isEmpty ||
      churchId.isEmpty ||
      activeAccountId != accountId) {
    return {'prayers': [], 'record_submission': null};
  }
  final weekId = await ref.watch(
    weekIdForDateProvider('$churchId:$weekDate').future,
  );
  if (weekId == null) return {'prayers': [], 'record_submission': null};
  return ref.watch(repositoryProvider).getPrayerWeeklyFeed(groupId, weekId);
});

/// 기도소식 화면용 부서 전체 데이터. 기존 provider와 같은 서버 조회를
/// 날짜별 family cache로 보관합니다.
final departmentPrayerFeedDataProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, String>((ref, key) async {
  _retainPrayerWeekCache(ref);
  final parts = key.split(':');
  if (parts.length != 5) return {'groups': [], 'prayers': []};
  final accountId = parts[0];
  final departmentId = parts[2];
  final churchId = parts[3];
  final weekDate = parts[4];
  final activeAccountId = ref.watch(prayerFeedAuthenticatedAccountIdProvider);
  if (accountId.isEmpty ||
      departmentId.isEmpty ||
      churchId.isEmpty ||
      activeAccountId != accountId) {
    return {'groups': [], 'prayers': []};
  }
  final weekId = await ref.watch(
    weekIdForDateProvider('$churchId:$weekDate').future,
  );
  if (weekId == null) return {'groups': [], 'prayers': []};
  return ref
      .watch(repositoryProvider)
      .getDepartmentWeeklyData(departmentId, weekId);
});

// Departments Provider
final departmentsProvider =
    FutureProvider.family<List<DepartmentModel>, String>((ref, churchId) async {
  return ref.watch(repositoryProvider).getDepartments(churchId);
});

// All groups in a specific department
final departmentGroupsProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, departmentId) async {
  return ref.watch(repositoryProvider).getGroupsInDepartment(departmentId);
});

// Weekly Data for Department (for "All" tab)
final departmentWeeklyDataProvider =
    FutureProvider.family<Map<String, dynamic>, String>(
        (ref, paramString) async {
  final parts = paramString.split(':');
  if (parts.length < 2) return {'groups': [], 'prayers': []};

  final String departmentId = parts[0];
  final String churchId = parts[1];

  final weekId = await ref.watch(weekIdProvider(churchId).future);
  if (weekId == null) return {'groups': [], 'prayers': []};
  return ref
      .watch(repositoryProvider)
      .getDepartmentWeeklyData(departmentId, weekId);
});

// Group Members Provider
final groupMembersProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, groupId) async {
  return ref.watch(repositoryProvider).getGroupMembers(groupId);
});

// [NEW] Member Climbing Progress Provider (Params: "directoryMemberId:groupId")
// [FIX] Member Climbing Progress Provider (Real-time Stream)
// Params: "directoryMemberId:groupId"
String groupAttendanceStreamScopeKey(
  String accountId,
  String groupId,
  Iterable<Map<String, dynamic>> memberships,
) {
  final membershipScope = memberships
      .where((row) => row['group_id']?.toString() == groupId)
      .map((row) => [
            row['phase2_membership_id'],
            row['role_in_group'],
            row['membership_status'],
            row['membership_starts_at'],
            row['membership_ends_at'],
          ].map((value) => value?.toString() ?? '').join(':'))
      .toList()
    ..sort();
  return '$accountId|$groupId|${membershipScope.join(';')}';
}

/// One attendance stream per authenticated account, group, and membership
/// scope. Supabase's stream builder supports one filter, so group_id is the
/// server-side filter and member-specific consumers project locally.
final groupAttendanceRowsProvider = StreamProvider.autoDispose
    .family<List<Map<String, dynamic>>, String>((ref, scopeKey) {
  final parts = scopeKey.split('|');
  if (parts.length != 3 || parts[0].isEmpty || parts[1].isEmpty) {
    return Stream.value(const <Map<String, dynamic>>[]);
  }
  final accountId = parts[0];
  final groupId = parts[1];
  if (ref.watch(prayerFeedAuthenticatedAccountIdProvider) != accountId) {
    return Stream.value(const <Map<String, dynamic>>[]);
  }

  return Supabase.instance.client
      .from('attendance')
      .stream(primaryKey: ['id'])
      .eq('group_id', groupId)
      .handleError((e) {
        debugPrint('groupAttendanceRowsProvider stream error: $e');
      });
});

final memberClimbingProgressProvider =
    StreamProvider.family<int, String>((ref, params) {
  final parts = params.split(':');
  if (parts.length < 2) return Stream.value(0);
  final directoryMemberId = parts[0];
  final groupId = parts[1];
  final accountId = ref.watch(prayerFeedAuthenticatedAccountIdProvider);
  final groupsAsync = ref.watch(userGroupsProvider);
  if (accountId == null || groupId.isEmpty || groupsAsync.isLoading) {
    return Stream.value(0);
  }

  final scopeKey = groupAttendanceStreamScopeKey(
    accountId,
    groupId,
    groupsAsync.valueOrNull ?? const <Map<String, dynamic>>[],
  );
  return ref.watch(groupAttendanceRowsProvider(scopeKey).stream).map(
      (rows) => countPresentAttendanceByMember(rows)[directoryMemberId] ?? 0);
});

/// Counts present attendance for every member in one group from a single
/// server-filtered realtime subscription.
final groupClimbingProgressProvider =
    StreamProvider.family<Map<String, int>, String>((ref, groupId) {
  final accountId = ref.watch(prayerFeedAuthenticatedAccountIdProvider);
  final groupsAsync = ref.watch(userGroupsProvider);
  if (accountId == null ||
      groupId.isEmpty ||
      groupsAsync.isLoading ||
      !_hasGroupClimbingProgressAccess(
        groupsAsync.valueOrNull ?? const [],
        groupId,
      )) {
    return Stream.value(const <String, int>{});
  }

  final scopeKey = groupAttendanceStreamScopeKey(
    accountId,
    groupId,
    groupsAsync.valueOrNull ?? const <Map<String, dynamic>>[],
  );
  return ref
      .watch(groupAttendanceRowsProvider(scopeKey).stream)
      .map(countPresentAttendanceByMember)
      .distinct(mapEquals);
});

Map<String, int> countPresentAttendanceByMember(
    Iterable<Map<String, dynamic>> attendanceRows) {
  final counts = <String, int>{};
  for (final row in attendanceRows) {
    if (row['status'] != 'present') continue;
    final memberId = row['directory_member_id']?.toString();
    if (memberId == null || memberId.isEmpty) continue;
    counts.update(memberId, (count) => count + 1, ifAbsent: () => 1);
  }
  return counts;
}

bool _hasGroupClimbingProgressAccess(
  Iterable<Map<String, dynamic>> groups,
  String groupId,
) =>
    groups.any((group) =>
        group['group_id'] == groupId &&
        (group['role_in_group'] == 'leader' ||
            group['role_in_group'] == 'admin'));

// Weekly Data Provider (Attendance + Prayers)
// Params: "groupId:churchId" or "groupId:churchId:weekId"
final weeklyDataProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, String paramString) async {
  final parts = paramString.split(':');
  if (parts.length < 2) return {'attendance': [], 'prayers': []};

  final String groupId = parts[0];
  final String churchId = parts[1];

  String? weekId;
  if (parts.length >= 3) {
    weekId = parts[2];
  } else {
    // weekId가 없는 경우 (예: 출석체크 화면 진입 시) 현재 주차 사용
    weekId = await ref.watch(weekIdProvider(churchId).future);
  }

  if (weekId == null) return {'attendance': [], 'prayers': []};
  return ref.watch(repositoryProvider).getWeeklyData(groupId, weekId);
});

// Record completion statuses for a group date range.
// Params: "groupId:churchId:departmentId:YYYY-MM-DD:YYYY-MM-DD"
final recordCompletionStatusesProvider =
    FutureProvider.family<Map<String, RecordCompletionStatus>, String>(
        (ref, String paramString) async {
  final parts = paramString.split(':');
  if (parts.length < 5) return {};
  final groupId = parts[0];
  final churchId = parts[1];
  final departmentId = parts[2];
  final startDate = DateTime.tryParse(parts[3]);
  final endDate = DateTime.tryParse(parts[4]);
  if (groupId.isEmpty ||
      churchId.isEmpty ||
      startDate == null ||
      endDate == null) {
    return {};
  }
  return ref.watch(repositoryProvider).getGroupRecordCompletionStatusesInRange(
        groupId: groupId,
        churchId: churchId,
        departmentId: departmentId,
        startDate: startDate,
        endDate: endDate,
      );
});

// Attendance History Provider for Dashboard (Params: "groupId:year:month")
final attendanceHistoryProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, paramString) async {
  final parts = paramString.split(':');
  final groupId = parts[0];

  if (parts.length >= 3) {
    final year = int.tryParse(parts[1]);
    final month = int.tryParse(parts[2]);
    return ref
        .watch(repositoryProvider)
        .getGroupAttendanceHistory(groupId, year: year, month: month);
  }

  return ref.watch(repositoryProvider).getGroupAttendanceHistory(groupId);
});

// [NEW] Department Attendance History Provider (Params: "departmentId:year:month")
final departmentAttendanceHistoryProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, paramString) async {
  final parts = paramString.split(':');
  final departmentId = parts[0];

  if (parts.length >= 3) {
    final year = int.tryParse(parts[1]);
    final month = int.tryParse(parts[2]);
    return ref
        .watch(repositoryProvider)
        .getDepartmentAttendanceHistory(departmentId, year: year, month: month);
  }

  return ref
      .watch(repositoryProvider)
      .getDepartmentAttendanceHistory(departmentId);
});

// [NEW] Department Attendance Details (Members + Status)
// Param: "departmentId:weekId"
final departmentWeeklyAttendanceProvider =
    FutureProvider.family<Map<String, dynamic>, String>(
        (ref, paramString) async {
  final parts = paramString.split(':');
  if (parts.length < 2) return {'groups': []};

  final String departmentId = parts[0];
  final String weekId = parts[1];

  return ref
      .watch(repositoryProvider)
      .getDepartmentWeeklyAttendanceDetails(departmentId, weekId);
});

// Prayer Interactions Provider
final prayerInteractionsProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, profileId) async {
  return ref.watch(repositoryProvider).getPrayerInteractions(profileId);
});

// Saved Prayers with Data Provider
final savedPrayersProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, profileId) async {
  return ref.watch(repositoryProvider).getSavedPrayers(profileId);
});

// Own history follows the account, including periods without a current group/directory.
final ownPrayerHistoryProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  ref.watch(authStateProvider);
  final repository = ref.watch(repositoryProvider);
  final profile = await ref.watch(userProfileProvider.future);
  if (profile == null) return [];
  return repository.getOwnPrayerHistory();
});

// Member's Prayer History (Timeline) Provider
final memberPrayerHistoryProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, directoryMemberId) async {
  return ref
      .watch(repositoryProvider)
      .getMemberPrayerHistory(directoryMemberId);
});

// Real-time Unread Inquiry Count Provider
final unreadInquiryCountProvider = StreamProvider<int>((ref) {
  // Rebuild on auth changes
  ref.watch(authStateProvider);

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return Stream.value(0);

  return Supabase.instance.client
      .from('inquiries')
      .stream(primaryKey: ['id']).handleError((e) {
    debugPrint('unreadInquiryCountProvider stream error: $e');
    // Swallow error
  }).map((data) {
    // Filter by user_id and unread status in memory
    return data
        .where(
            (inq) => inq['user_id'] == user.id && inq['is_user_unread'] == true)
        .length;
  });
});

// All Notices Provider (Cached & Stable)
// All Notices Provider (Real-time with Joins)
final allNoticesProvider = StreamProvider<List<Map<String, dynamic>>>((ref) {
  // Rebuild on auth changes
  ref.watch(authStateProvider);

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return Stream.value([]);

  final controller = StreamController<List<Map<String, dynamic>>>();

  // Fetch Logic
  Future<void> fetchNotices() async {
    try {
      final response = await Supabase.instance.client
          .from('notices')
          .select('*, profiles!created_by(full_name), departments(name)')
          .order('is_pinned', ascending: false)
          .order('created_at', ascending: false);

      if (!controller.isClosed) {
        controller.add(List<Map<String, dynamic>>.from(response));
      }
    } catch (e) {
      debugPrint('Error fetching notices: $e');
    }
  }

  // Initial Fetch
  fetchNotices();

  // Listen to table changes
  final subscription = Supabase.instance.client
      .from('notices')
      .stream(primaryKey: ['id']).listen(
    (_) => fetchNotices(),
    onError: (e) => debugPrint('allNoticesProvider: stream error: $e'),
  );

  ref.onDispose(() {
    subscription.cancel();
    controller.close();
  });

  return controller.stream;
});

// User's read notice IDs (Real-time)
final userReadNoticeIdsProvider = StreamProvider<Set<String>>((ref) {
  // Rebuild on auth changes
  ref.watch(authStateProvider);

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return Stream.value({});

  return Supabase.instance.client
      .from('notice_reads')
      .stream(primaryKey: ['notice_id', 'user_id']).map((data) {
    return data
        .where((row) => row['user_id'] == user.id)
        .map((row) => row['notice_id'].toString())
        .toSet();
  }).handleError((e) {
    debugPrint('userReadNoticeIdsProvider error: $e');
    return <String>{};
  });
});

// New Notices Provider
final hasNewNoticesProvider = StreamProvider<bool>((ref) {
  // Rebuild on auth changes
  ref.watch(authStateProvider);

  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return Stream.value(false);

  // Watch read IDs
  final readIdsAsync = ref.watch(userReadNoticeIdsProvider);

  return readIdsAsync.when(
    data: (readIds) {
      return Supabase.instance.client
          .from('notices')
          .stream(primaryKey: ['id']).handleError((e) {
        debugPrint('hasNewNoticesProvider stream error: $e');
        // Swallow error
      }).map((data) {
        if (data.isEmpty) return false;
        // Any notice that isn't in the read set?
        return data.any((notice) => !readIds.contains(notice['id']));
      });
    },
    loading: () => Stream.value(false),
    error: (e, _) => Stream.value(false),
  );
});

/// 현재 사용자의 FCM 토큰 등록 여부.
/// 웹에서는 Supabase 등록 상태를 조회하고, native에서는 Firebase SDK가
/// 토큰 발급 상태를 관리하므로 별도 조회 없이 true를 반환한다.
final hasFcmTokenProvider = FutureProvider.autoDispose<bool>((ref) async {
  if (!kIsWeb) return true;
  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return true;
  final data = await Supabase.instance.client
      .from('fcm_tokens')
      .select('token')
      .eq('user_id', user.id)
      .limit(1);
  return (data as List).isNotEmpty;
});

// 특정 주차의 모임없는 날 조회
// key 형식: "$departmentId:YYYY-MM-DD" (YYYY-MM-DD는 해당 주 일요일)
final noMeetingDayProvider =
    FutureProvider.family<NoMeetingDayModel?, String>((ref, key) async {
  final colonIdx = key.indexOf(':');
  if (colonIdx <= 0) return null;
  final departmentId = key.substring(0, colonIdx);
  final weekDate = DateTime.parse(key.substring(colonIdx + 1));
  return ref.read(repositoryProvider).getNoMeetingDay(departmentId, weekDate);
});

// 특정 월의 모임없는 날 목록 조회 (대시보드용)
// key 형식: "$departmentId:$year:$month"
final noMeetingDaysInMonthProvider =
    FutureProvider.family<List<NoMeetingDayModel>, String>((ref, key) async {
  final parts = key.split(':');
  if (parts.length < 3 || parts[0].isEmpty) return [];
  final departmentId = parts[0];
  final year = int.parse(parts[1]);
  final month = int.parse(parts[2]);
  return ref
      .read(repositoryProvider)
      .getNoMeetingDaysInMonth(departmentId, year, month);
});
