import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/features/prayer/presentation/widgets/prayer_card.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:lucide_icons/lucide_icons.dart' as lucide;

import 'package:grace_note/core/providers/user_role_provider.dart';
import 'package:grace_note/core/widgets/app_skeleton.dart';
import 'package:grace_note/core/widgets/app_week_calendar.dart';
import 'package:grace_note/core/widgets/season_context_chip.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/core/utils/group_record_submission_status.dart';
import 'package:grace_note/core/utils/snack_bar_util.dart';
import 'package:grace_note/features/prayer/presentation/widgets/no_meeting_day_dialog.dart';

class PrayerListScreen extends ConsumerStatefulWidget {
  const PrayerListScreen({super.key});

  @override
  ConsumerState<PrayerListScreen> createState() => _PrayerListScreenState();
}

class _PrayerListScreenState extends ConsumerState<PrayerListScreen>
    with TickerProviderStateMixin {
  TabController? _tabController;
  List<Map<String, dynamic>> _allGroups = [
    {'id': 'all', 'name': '전체'}
  ];
  String _sortBy = 'name'; // 'name' 또는 'latest'
  String? _lastRouteWeek;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final requestedWeek = GoRouterState.of(context).uri.queryParameters['week'];
    if (requestedWeek == null || requestedWeek == _lastRouteWeek) return;
    _lastRouteWeek = requestedWeek;
    final parsed = DateTime.tryParse(requestedWeek);
    if (parsed == null) return;
    final sunday = DateTime(parsed.year, parsed.month, parsed.day)
        .subtract(Duration(days: parsed.weekday % 7));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(selectedWeekDateProvider.notifier).state = sunday;
    });
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void dispose() {
    _tabController?.dispose();
    super.dispose();
  }

  String _prayerWorkspaceCacheKey(AppRole? role) {
    final membership = ref.read(activeMembershipProvider);
    if (role == null || role == AppRole.member || membership == null) {
      return 'personal';
    }
    return '${membership.groupId}-${membership.roleInGroup}';
  }

  Future<void> _refreshDepartmentFeed(
    String departmentId,
    String churchId,
    String workspaceKey,
  ) async {
    final profileId = ref.read(userProfileProvider).valueOrNull?.id;
    if (profileId == null) return;
    final key = prayerFeedCacheKey(
      accountId: profileId,
      workspaceKey: workspaceKey,
      resourceId: departmentId,
      churchId: churchId,
      date: ref.read(selectedWeekDateProvider),
    );
    final provider = departmentPrayerFeedDataProvider(key);
    ref.invalidate(provider);
    await ref.read(provider.future);
  }

  Future<void> _refreshGroupFeed(
    String groupId,
    String churchId,
    String workspaceKey,
  ) async {
    final profileId = ref.read(userProfileProvider).valueOrNull?.id;
    if (profileId == null) return;
    final key = prayerFeedCacheKey(
      accountId: profileId,
      workspaceKey: workspaceKey,
      resourceId: groupId,
      churchId: churchId,
      date: ref.read(selectedWeekDateProvider),
    );
    final provider = weeklyPrayerFeedDataProvider(key);
    ref.invalidate(provider);
    await ref.read(provider.future);
  }

  // [NEW] 가상 주차 헬퍼 (DB에 없는 현재 주차도 포함)
  List<DateTime> _getDisplayWeeks(List<DateTime> dbWeeks) {
    if (dbWeeks.isEmpty) return [];

    final now = DateTime.now();
    // 가장 최근의 일요일 계산 (오늘이 일요일이면 오늘)
    final thisSunday = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: now.weekday % 7));

    // DB에 있는 최신 주차 확인
    final latestDbDate = dbWeeks.first;

    // 만약 '이번 주 일요일'이 DB 최신 주차보다 미래라면, 리스트 맨 앞에 추가 (가상 주차)
    // 시간까지 고려하지 않고 날짜만 비교
    if (thisSunday.isAfter(latestDbDate)) {
      return [thisSunday, ...dbWeeks];
    }

    return dbWeeks;
  }

  // [FIX] 유효한 주차(DB + 가상 주차)로만 이동
  void _moveWeek(int direction) {
    final profile = ref.read(userProfileProvider).value;
    if (profile?.churchId == null) return;

    final weeksAsync = ref.read(availableWeeksProvider(profile!.churchId!));

    weeksAsync.whenData((dbWeeks) {
      // dbWeeks: 원본 데이터
      final weeks = _getDisplayWeeks(dbWeeks); // [FIX] 가상 주차 포함
      if (weeks.isEmpty) return;

      final current = ref.read(selectedWeekDateProvider);
      // week_date와 current가 시,분,초 차이로 다를 수 있으므로 날짜만 비교
      final currentDateOnly =
          DateTime(current.year, current.month, current.day);

      // weeks는 내림차순(최신순) 정렬되어 있음 -> [2024-02-11, 2024-02-04, ...]
      // currentIndex 찾기
      int currentIndex = -1;
      for (int i = 0; i < weeks.length; i++) {
        final w = weeks[i];
        if (w.year == currentDateOnly.year &&
            w.month == currentDateOnly.month &&
            w.day == currentDateOnly.day) {
          currentIndex = i;
          break;
        }
      }

      // 현재 날짜가 리스트에 없다면(예: 생성되지 않은 이번주) 리스트에 임시 추가해서 위치 계산
      if (currentIndex == -1) {
        // 예외 처리: 현재 날짜가 유효 목록에 없으면 가장 최신(0번)으로 이동
        ref.read(selectedWeekDateProvider.notifier).state = weeks.first;
        return;
      }

      int nextIndex;
      if (direction < 0) {
        // 과거로 이동 (인덱스 증가)
        nextIndex = currentIndex + 1;
      } else {
        // 미래로 이동 (인덱스 감소)
        nextIndex = currentIndex - 1;
      }

      if (nextIndex >= 0 && nextIndex < weeks.length) {
        ref.read(selectedWeekDateProvider.notifier).state = weeks[nextIndex];
      }
    });
  }

  Widget _buildWeekNavigator(DateTime date) {
    final int weekNumber = ((date.day - 1) / 7).floor() + 1;
    final String weekStr = '${date.month}월 ${weekNumber}주차';

    final profile = ref.watch(userProfileProvider).value;
    final weeksAsync = profile?.churchId != null
        ? ref.watch(availableWeeksProvider(profile!.churchId!))
        : const AsyncValue.data(<DateTime>[]);

    return weeksAsync.maybeWhen(
      data: (dbWeeks) {
        final weeks = _getDisplayWeeks(dbWeeks);
        if (weeks.isEmpty) return const SizedBox.shrink();

        final currentDateOnly = DateTime(date.year, date.month, date.day);
        int currentIndex = -1;
        for (int i = 0; i < weeks.length; i++) {
          final w = weeks[i];
          if (w.year == currentDateOnly.year &&
              w.month == currentDateOnly.month &&
              w.day == currentDateOnly.day) {
            currentIndex = i;
            break;
          }
        }

        final bool canGoPrev =
            currentIndex != -1 && currentIndex < weeks.length - 1;
        final bool canGoNext = currentIndex != -1 && currentIndex > 0;

        return _buildNavigatorUI(
          weekStr: weekStr,
          canGoPrev: canGoPrev,
          canGoNext: canGoNext,
          weeks: weeks,
          date: date,
        );
      },
      orElse: () => _buildNavigatorUI(
        weekStr: weekStr,
        canGoPrev: false,
        canGoNext: false,
        weeks: [],
        date: date,
      ),
    );
  }

  Widget _buildNavigatorUI({
    required String weekStr,
    required bool canGoPrev,
    required bool canGoNext,
    required List<DateTime> weeks,
    required DateTime date,
  }) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            onPressed: canGoPrev ? () => _moveWeek(-1) : null,
            icon: Icon(lucide.LucideIcons.chevronLeft,
                color: canGoPrev ? AppTheme.textSub : AppTheme.border,
                size: 18),
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: weeks.isEmpty
                ? null
                : () {
                    showAppDialog(
                      context: context,
                      builder: (dialogContext) {
                        var visibleMonth = DateTime(date.year, date.month, 1);
                        return StatefulBuilder(
                          builder: (dialogContext, setDialogState) {
                            return AppDialogSurface(
                              maxWidth: 340,
                              padding: EdgeInsets.zero,
                              child: Container(
                                width: 340,
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Padding(
                                      padding:
                                          EdgeInsets.symmetric(vertical: 8),
                                      child: Text(
                                        '주차 선택 (일요일)',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                          color: AppTheme.textMain,
                                          fontFamily: 'Pretendard',
                                        ),
                                      ),
                                    ),
                                    const Divider(height: 24),
                                    AppWeekCalendar(
                                      visibleMonth: visibleMonth,
                                      selectedDate: date,
                                      isSelectable: (day) => weeks.any((week) =>
                                          week.year == day.year &&
                                          week.month == day.month &&
                                          week.day == day.day),
                                      onPreviousMonth: () {
                                        setDialogState(() {
                                          visibleMonth = DateTime(
                                            visibleMonth.year,
                                            visibleMonth.month - 1,
                                          );
                                        });
                                      },
                                      onNextMonth: () {
                                        setDialogState(() {
                                          visibleMonth = DateTime(
                                            visibleMonth.year,
                                            visibleMonth.month + 1,
                                          );
                                        });
                                      },
                                      onDateSelected: (newDate) {
                                        ref
                                            .read(selectedWeekDateProvider
                                                .notifier)
                                            .state = newDate;
                                        Navigator.pop(dialogContext);
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        );
                      },
                    );
                  },
            borderRadius: BorderRadius.circular(24),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Text(
                weekStr,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF1E293B),
                  fontFamily: 'Pretendard',
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            onPressed: canGoNext ? () => _moveWeek(1) : null,
            icon: Icon(lucide.LucideIcons.chevronRight,
                color: canGoNext ? AppTheme.textSub : AppTheme.border,
                size: 18),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userProfileAsync = ref.watch(userProfileProvider);
    final selectedDate = ref.watch(selectedWeekDateProvider);
    final activeRole = ref.watch(activeRoleProvider);

    // userGroups variable removed because it's shadowed in .when() below

    String appBarTitle = '기도소식';

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        toolbarHeight: 52,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 8),
            PopupMenuButton<String>(
              icon: Icon(lucide.LucideIcons.listFilter,
                  color: AppTheme.brandInk, size: 20),
              onSelected: (value) {
                setState(() {
                  _sortBy = value;
                });
              },
              offset: const Offset(0, 40),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'name',
                  child: Row(
                    children: [
                      Icon(lucide.LucideIcons.list, size: 18),
                      SizedBox(width: 8),
                      Text('조 이름순', style: TextStyle(fontSize: 14)),
                    ],
                  ),
                ),
                const PopupMenuItem(
                  value: 'latest',
                  child: Row(
                    children: [
                      Icon(lucide.LucideIcons.clock, size: 18),
                      SizedBox(width: 8),
                      Text('조 활동순', style: TextStyle(fontSize: 14)),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        title: Text(appBarTitle,
            style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: AppTheme.textMain,
                fontSize: 18)),
        centerTitle: true,
        backgroundColor: Colors.white,
        elevation: 0,
        actions: [
          ...userProfileAsync.maybeWhen(
            data: (profile) {
              final deptId = profile?.departmentId ?? '';
              if (deptId.isEmpty) return const <Widget>[];
              return [
                SeasonContextChip(
                  departmentId: deptId,
                  weekDate: selectedDate,
                  iconOnly: true,
                  margin: const EdgeInsets.only(right: 4),
                ),
              ];
            },
            orElse: () => const <Widget>[],
          ),
          IconButton(
            onPressed: () => context.push('/prayer/search'),
            icon: Icon(lucide.LucideIcons.search,
                color: AppTheme.brandInk, size: 20),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: Column(
        children: [
          _buildWeekNavigator(selectedDate),
          Expanded(
            child: userProfileAsync.maybeWhen(
              skipLoadingOnRefresh: true,
              skipError: true,
              data: (profile) {
                if (profile == null)
                  return const Center(child: Text('로그인이 필요합니다.'));
                if (activeRole == null) return _buildSkeletonList();
                final workspaceKey = _prayerWorkspaceCacheKey(activeRole);

                return ref.watch(userGroupsProvider).maybeWhen(
                      skipLoadingOnRefresh: true,
                      skipError: true,
                      data: (userGroups) {
                        // ... (data handling)
                        final bool isLeaderOrAdmin =
                            activeRole == AppRole.admin ||
                                activeRole == AppRole.leader;

                        if (isLeaderOrAdmin) {
                          final deptId = profile.departmentId;
                          if (deptId == null || deptId.isEmpty) {
                            return const Center(child: Text('소속 부서 정보가 없습니다.'));
                          }

                          final feedKey = prayerFeedCacheKey(
                            accountId: profile.id,
                            workspaceKey: workspaceKey,
                            resourceId: deptId,
                            churchId: profile.churchId ?? '',
                            date: selectedDate,
                          );
                          return ref
                              .watch(departmentPrayerFeedDataProvider(feedKey))
                              .maybeWhen(
                                skipLoadingOnRefresh: true,
                                skipError: true,
                                data: (weeklyData) {
                                  final deptGroups =
                                      List<Map<String, dynamic>>.from(
                                          weeklyData['groups'] ?? []);
                                  if (deptGroups.isEmpty)
                                    return _buildTabLayout(profile, userGroups,
                                        activeRole, workspaceKey);
                                  return _buildTabLayout(profile, deptGroups,
                                      activeRole, workspaceKey);
                                },
                                loading: () => _buildSkeletonList(),
                                orElse: () => _buildSkeletonList(),
                              );
                        } else {
                          final groupsToUse =
                              personalSpaceGroups(userGroups, selectedDate);
                          if (groupsToUse.isEmpty) {
                            return const Center(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Text(
                                    '이 주차에 소속된 조가 없습니다.\n나의 공간에서 개인 기도와 말씀 메모를 이어가세요.',
                                    textAlign: TextAlign.center),
                              ),
                            );
                          }
                          return _buildTabLayout(
                              profile, groupsToUse, activeRole, workspaceKey);
                        }
                      },
                      loading: () => _buildSkeletonList(),
                      orElse: () => _buildSkeletonList(),
                    );
              },
              loading: () => _buildSkeletonList(),
              orElse: () => _buildSkeletonList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabLayout(
      ProfileModel profile,
      List<Map<String, dynamic>> groups,
      AppRole activeRole,
      String workspaceKey) {
    final churchId = profile.churchId ?? '';
    final departmentId = profile.departmentId ?? '';
    final bool isLeaderOrAdmin =
        activeRole == AppRole.admin || activeRole == AppRole.leader;

    final List<Map<String, dynamic>> unifiedGroups = groups
        .map((g) => {
              ...g,
              'id': (g['id'] ?? g['group_id']).toString(),
              'name': (g['name'] ?? g['group_name'] ?? '').toString(),
              'color_hex': g['color_hex'], // [NEW] 색상 정보 전달
              'role_in_group': g['role_in_group'],
            })
        .toList();

    if (isLeaderOrAdmin) {
      _allGroups = [
        {'id': 'all', 'name': '전체'},
        ...unifiedGroups
      ];
    } else {
      _allGroups = unifiedGroups;
    }

    final tabCount = _allGroups.length;
    final weekKey = prayerWeekCacheKey(ref.watch(selectedWeekDateProvider));

    if (_tabController == null || _tabController!.length != tabCount) {
      _tabController?.dispose();
      _tabController = TabController(length: tabCount, vsync: this);
    }

    return Column(
      children: [
        if (tabCount > 1)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(
                bottom: BorderSide(color: Color(0xFFE2E8F0), width: 1),
              ),
            ),
            child: TabBar(
              controller: _tabController,
              isScrollable: true,
              indicator: BoxDecoration(
                color: AppTheme.brandWeak,
                borderRadius: BorderRadius.circular(12),
              ),
              indicatorSize: TabBarIndicatorSize.tab,
              indicatorPadding:
                  const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              labelColor: AppTheme.brandSolid,
              unselectedLabelColor: const Color(0xFF64748B),
              labelStyle: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  fontFamily: 'Pretendard'),
              unselectedLabelStyle: const TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                  fontFamily: 'Pretendard'),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              tabAlignment: TabAlignment.start,
              dividerColor: Colors.transparent,
              tabs: _allGroups
                  .map((g) => Tab(
                        height: 40,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Text((g['name'] ?? '').toString()),
                        ),
                      ))
                  .toList(),
            ),
          ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: _allGroups.asMap().entries.map((entry) {
              final index = entry.key;
              final group = entry.value;
              return _PrayerTabPage(
                key: ValueKey(
                    '${profile.id}:$workspaceKey:$weekKey:${group['id']}'),
                controller: _tabController!,
                index: index,
                builder: (pageRef) => _buildPrayerListContainer(
                  group['id'] as String,
                  churchId,
                  departmentId,
                  profile.id,
                  workspaceKey,
                  pageRef,
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildPrayerListContainer(
      String groupId,
      String churchId,
      String departmentId,
      String profileId,
      String workspaceKey,
      WidgetRef pageRef) {
    if (groupId == 'all') {
      return _buildAllTabExpandedView(
          departmentId, churchId, profileId, workspaceKey, pageRef);
    }
    return _buildSingleGroupView(
        groupId, churchId, profileId, workspaceKey, pageRef);
  }

// [FIX] ListView 스크롤 시 아코디언 상태 초기화 방지
  final Map<String, bool> _expandedStates = {};

  // ... (existing code)

  Widget _buildAllTabExpandedView(
    String departmentId,
    String churchId,
    String profileId,
    String workspaceKey,
    WidgetRef pageRef,
  ) {
    if (departmentId.isEmpty || churchId.isEmpty) {
      return const Center(child: Text('소속 정보가 누락되었습니다.'));
    }
    final activeRole = pageRef.watch(activeRoleProvider);
    final selectedDate = pageRef.watch(selectedWeekDateProvider);
    final weekStr =
        '${selectedDate.year}-${selectedDate.month.toString().padLeft(2, '0')}-${selectedDate.day.toString().padLeft(2, '0')}';
    final noMeeting = departmentId.isNotEmpty
        ? pageRef.watch(noMeetingDayProvider('$departmentId:$weekStr')).value
        : null;

    final feedKey = prayerFeedCacheKey(
      accountId: profileId,
      workspaceKey: workspaceKey,
      resourceId: departmentId,
      churchId: churchId,
      date: selectedDate,
    );
    return pageRef.watch(departmentPrayerFeedDataProvider(feedKey)).when(
          skipLoadingOnRefresh: true,
          data: (data) {
            final groups = List<Map<String, dynamic>>.from(data['groups']);
            final allPrayers = List<Map<String, dynamic>>.from(data['prayers']);
            final noMeetingGroupIds = groups
                .where((group) => isRecordNoMeetingSubmission(
                      group,
                      RecordSubmissionKind.prayer,
                    ))
                .map((group) => (group['id'] ?? '').toString())
                .where((id) => id.isNotEmpty)
                .toSet();

            if (allPrayers.isEmpty && noMeetingGroupIds.isEmpty) {
              return RefreshIndicator(
                onRefresh: () => _refreshDepartmentFeed(
                    departmentId, churchId, workspaceKey),
                color: AppTheme.brandInk,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    const SizedBox(height: 24),
                    if (noMeeting != null)
                      _buildNoMeetingCardInFeed(
                          noMeeting, departmentId, selectedDate,
                          showCancelButton: activeRole == AppRole.admin)
                    else if (activeRole == AppRole.admin &&
                        departmentId.isNotEmpty)
                      _buildEmptyWithDesignateButton(departmentId, selectedDate)
                    else
                      const Center(child: Text('등록된 기도제목이 없습니다.')),
                  ],
                ),
              );
            }

            // [SORT] 부부형이면 marriage key(부부묶음+가나다), 아니면 이름순
            final userGroups = ref.read(userGroupsProvider).value ?? [];
            final isCoupleMode = userGroups.isNotEmpty &&
                userGroups.first['profile_mode'] == 'couple';

            allPrayers.sort((a, b) {
              final m1 = a['member_directory'] ?? {};
              final m2 = b['member_directory'] ?? {};
              final n1 = (m1['full_name'] as String?)?.trim() ?? '';
              final n2 = (m2['full_name'] as String?)?.trim() ?? '';

              if (!isCoupleMode) return n1.compareTo(n2);

              String getMarriageKey(Map<String, dynamic> m) {
                final name = (m['full_name'] as String?)?.trim() ?? '';
                final spouse = (m['spouse_name'] as String?)?.trim() ?? '';
                if (spouse.isEmpty) return name;
                final list = [name, spouse];
                list.sort();
                return list.join('_');
              }

              final k1 = getMarriageKey(m1);
              final k2 = getMarriageKey(m2);
              if (k1 != k2) return k1.compareTo(k2);
              return n1.compareTo(n2);
            });

            // [SORT] 전체 부서의 조(Group) 목록 정렬
            if (_sortBy == 'name') {
              groups
                  .sort((a, b) => (a['name'] ?? '').compareTo(b['name'] ?? ''));
            } else if (_sortBy == 'latest') {
              groups.sort((a, b) {
                final gIdA = (a['id'] ?? '').toString();
                final gIdB = (b['id'] ?? '').toString();

                // 각 조별 가장 최신 기도제목의 시간 찾기
                final latestA = allPrayers
                    .where((p) => p['group_id'] == gIdA)
                    .map((p) => DateTime.parse(p['created_at'] ?? '2000-01-01'))
                    .fold(DateTime(2000),
                        (prev, curr) => curr.isAfter(prev) ? curr : prev);

                final latestB = allPrayers
                    .where((p) => p['group_id'] == gIdB)
                    .map((p) => DateTime.parse(p['created_at'] ?? '2000-01-01'))
                    .fold(DateTime(2000),
                        (prev, curr) => curr.isAfter(prev) ? curr : prev);

                return latestB.compareTo(latestA); // 최신이 위로
              });
            }

            // Separate groups into those with prayers and those without
            final groupsWithPrayers = <Map<String, dynamic>>[];
            final groupsWithNoMeeting = <Map<String, dynamic>>[];
            final groupsWithoutPrayers = <Map<String, dynamic>>[];
            for (final group in groups) {
              final gId = (group['id'] ?? '').toString();
              final hasPrayers = allPrayers.any((p) => p['group_id'] == gId);
              if (hasPrayers) {
                groupsWithPrayers.add(group);
              } else if (noMeetingGroupIds.contains(gId)) {
                groupsWithNoMeeting.add(group);
              } else {
                groupsWithoutPrayers.add(group);
              }
            }
            final totalGroups = groups.length;
            final completedGroups =
                groupsWithPrayers.length + groupsWithNoMeeting.length;
            final allComplete = completedGroups == totalGroups;

            // itemCount: 1 (progress bar) + groupsWithPrayers + (empty section if needed)
            final hasEmptySection = groupsWithoutPrayers.isNotEmpty;
            final totalItems = 1 +
                groupsWithPrayers.length +
                groupsWithNoMeeting.length +
                (hasEmptySection ? 1 : 0);

            return RefreshIndicator(
              onRefresh: () =>
                  _refreshDepartmentFeed(departmentId, churchId, workspaceKey),
              color: AppTheme.brandInk,
              child: ListView.builder(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.zero,
                itemCount: totalItems,
                itemBuilder: (context, index) {
                  // --- Item 0: Progress bar ---
                  if (index == 0) {
                    return Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 24, vertical: 14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border(
                          bottom: BorderSide(
                              color: AppTheme.divider.withOpacity(0.5),
                              width: 1),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            allComplete
                                ? Icons.check_circle_rounded
                                : Icons.edit_note_rounded,
                            size: 18,
                            color: allComplete
                                ? AppTheme.brandInk
                                : const Color(0xFFF59E0B),
                          ),
                          const SizedBox(width: 8),
                          Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '$completedGroups',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 14,
                                    color: allComplete
                                        ? AppTheme.brandInk
                                        : const Color(0xFFF59E0B),
                                    fontFamily: 'Pretendard',
                                  ),
                                ),
                                TextSpan(
                                  text: '/$totalGroups조 작성 완료',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                    color: AppTheme.textSub,
                                    fontFamily: 'Pretendard',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: totalGroups > 0
                                    ? completedGroups / totalGroups
                                    : 0,
                                minHeight: 6,
                                backgroundColor:
                                    AppTheme.divider.withOpacity(0.4),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  allComplete
                                      ? AppTheme.brandInk
                                      : const Color(0xFFF59E0B),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  // --- Groups with prayers ---
                  final groupIndex = index - 1;
                  if (groupIndex < groupsWithPrayers.length) {
                    final group = groupsWithPrayers[groupIndex];
                    final gId = (group['id'] ?? '').toString();
                    final gName = group['name'];
                    final gColor = _parseColor(group['color_hex']);
                    final groupPrayers =
                        allPrayers.where((p) => p['group_id'] == gId).toList();

                    // [SORT] 조 내부 정렬 (Marriage Key Sort)
                    groupPrayers.sort((a, b) {
                      final m1 = a['member_directory'] ?? {};
                      final m2 = b['member_directory'] ?? {};

                      String getMarriageKey(Map<String, dynamic> m) {
                        final name = (m['full_name'] as String?)?.trim() ?? '';
                        final spouse =
                            (m['spouse_name'] as String?)?.trim() ?? '';
                        if (spouse.isEmpty) return name;
                        final list = [name, spouse];
                        list.sort();
                        return list.join('_');
                      }

                      final k1 = getMarriageKey(m1);
                      final k2 = getMarriageKey(m2);

                      if (k1 != k2) return k1.compareTo(k2);

                      final n1 = (m1['full_name'] as String?)?.trim() ?? '';
                      final n2 = (m2['full_name'] as String?)?.trim() ?? '';
                      return n1.compareTo(n2);
                    });

                    final isExpanded = _expandedStates[gId] ?? true;

                    return Padding(
                      padding: groupIndex == 0
                          ? const EdgeInsets.only(top: 12)
                          : EdgeInsets.zero,
                      child: Theme(
                        data: Theme.of(context)
                            .copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          key: PageStorageKey('group_expansion_$gId'),
                          initiallyExpanded: isExpanded,
                          onExpansionChanged: (expanded) {
                            _expandedStates[gId] = expanded;
                          },
                          iconColor: AppTheme.chartAccent,
                          collapsedIconColor: AppTheme.chartAccent,
                          tilePadding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 8),
                          title: Text('$gName (${groupPrayers.length})',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: AppTheme.chartAccent,
                                  fontSize: 16)),
                          childrenPadding:
                              const EdgeInsets.symmetric(horizontal: 20),
                          children: [
                            const SizedBox(height: 12),
                            ...groupPrayers.map((prayer) {
                              return _buildPrayerItemInList(prayer, gId, gName,
                                  groupColor: gColor,
                                  pageRef: pageRef,
                                  weekDate: selectedDate);
                            }),
                          ],
                        ),
                      ),
                    );
                  }

                  final noMeetingIndex = groupIndex - groupsWithPrayers.length;
                  if (noMeetingIndex < groupsWithNoMeeting.length) {
                    final group = groupsWithNoMeeting[noMeetingIndex];
                    final gId = (group['id'] ?? '').toString();
                    final gName = group['name'] ?? '';
                    final gColor = _parseColor(group['color_hex']);
                    final isExpanded = _expandedStates[gId] ?? true;

                    return Padding(
                      padding: groupIndex == 0
                          ? const EdgeInsets.only(top: 12)
                          : EdgeInsets.zero,
                      child: Theme(
                        data: Theme.of(context)
                            .copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          key: PageStorageKey('group_no_meeting_$gId'),
                          initiallyExpanded: isExpanded,
                          onExpansionChanged: (expanded) {
                            _expandedStates[gId] = expanded;
                          },
                          iconColor: AppTheme.chartAccent,
                          collapsedIconColor: AppTheme.chartAccent,
                          tilePadding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 8),
                          title: Text('$gName (1)',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: AppTheme.chartAccent,
                                  fontSize: 16)),
                          childrenPadding:
                              const EdgeInsets.symmetric(horizontal: 20),
                          children: [
                            const SizedBox(height: 12),
                            _buildNoMeetingPrayerItemInList(gName,
                                groupColor: gColor),
                          ],
                        ),
                      ),
                    );
                  }

                  // --- Empty groups section (at the bottom) ---
                  return Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 24, vertical: 12),
                          child: Row(
                            children: [
                              Container(
                                width: 4,
                                height: 16,
                                decoration: BoxDecoration(
                                  color: AppTheme.textSub.withOpacity(0.3),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '미작성 (${groupsWithoutPrayers.length}조)',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: AppTheme.textSub.withOpacity(0.7),
                                  fontFamily: 'Pretendard',
                                ),
                              ),
                            ],
                          ),
                        ),
                        ...groupsWithoutPrayers.map((group) {
                          final gName = group['name'] ?? '';
                          return Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 20, vertical: 2),
                            child: ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 4),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              tileColor: AppTheme.divider.withOpacity(0.15),
                              leading: Icon(
                                Icons.hourglass_empty_rounded,
                                size: 18,
                                color: AppTheme.textSub.withOpacity(0.5),
                              ),
                              title: Text(
                                gName,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                  color: AppTheme.textSub.withOpacity(0.7),
                                  fontFamily: 'Pretendard',
                                ),
                              ),
                              trailing: Text(
                                '대기중',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: AppTheme.textSub.withOpacity(0.5),
                                  fontFamily: 'Pretendard',
                                ),
                              ),
                            ),
                          );
                        }),
                      ],
                    ),
                  );
                },
              ),
            );
          },
          loading: () => _buildSkeletonList(),
          error: (e, s) {
            // [FIX] Transient 여부와 상관없이 모든 에러 상황에 스켈레톤 표시 (사용자 경험 개선)
            return _buildSkeletonList();
          },
        );
  }

  Widget _buildSingleGroupView(
    String groupId,
    String churchId,
    String profileId,
    String workspaceKey,
    WidgetRef pageRef,
  ) {
    final activeRole = pageRef.watch(activeRoleProvider);
    final profile = pageRef.watch(userProfileProvider).value;
    final deptId = profile?.departmentId ?? '';
    final selectedDate = pageRef.watch(selectedWeekDateProvider);
    final groupInfo = _allGroups.firstWhere(
        (g) => (g['id'] ?? g['group_id']) == groupId,
        orElse: () => {});
    final gName = groupInfo['name'] ?? groupInfo['group_name'] ?? '';
    final gColor = _parseColor(groupInfo['color_hex']);
    final weekStr =
        '${selectedDate.year}-${selectedDate.month.toString().padLeft(2, '0')}-${selectedDate.day.toString().padLeft(2, '0')}';
    final noMeeting = deptId.isNotEmpty
        ? pageRef.watch(noMeetingDayProvider('$deptId:$weekStr')).value
        : null;

    final bool useDepartmentFeed =
        activeRole == AppRole.admin || activeRole == AppRole.leader;
    final AsyncValue<Map<String, dynamic>> weeklyDataAsync;
    if (useDepartmentFeed && deptId.isNotEmpty) {
      final departmentKey = prayerFeedCacheKey(
        accountId: profileId,
        workspaceKey: workspaceKey,
        resourceId: deptId,
        churchId: churchId,
        date: selectedDate,
      );
      weeklyDataAsync = pageRef
          .watch(departmentPrayerFeedDataProvider(departmentKey))
          .whenData((departmentData) {
        final departmentGroups =
            List<Map<String, dynamic>>.from(departmentData['groups'] ?? []);
        final sourceGroup = departmentGroups.firstWhere(
          (group) => (group['id'] ?? group['group_id']) == groupId,
          orElse: () => groupInfo,
        );
        final prayers = List<Map<String, dynamic>>.from(
          (departmentData['prayers'] as List? ?? const []).where((prayer) =>
              (prayer['group_id'] ?? '').toString() == groupId ||
              (prayer['recorded_group_id'] ?? '').toString() == groupId),
        )..sort((a, b) => (a['created_at']?.toString() ?? '')
            .compareTo(b['created_at']?.toString() ?? ''));
        return {
          'prayers': prayers,
          'record_submission': {
            'prayer_submitted_at': sourceGroup['prayer_submitted_at'],
            'prayer_submission_kind': sourceGroup['prayer_submission_kind'],
            'submission_note': sourceGroup['submission_note'],
          },
        };
      });
    } else {
      final groupKey = prayerFeedCacheKey(
        accountId: profileId,
        workspaceKey: workspaceKey,
        resourceId: groupId,
        churchId: churchId,
        date: selectedDate,
      );
      weeklyDataAsync = pageRef.watch(weeklyPrayerFeedDataProvider(groupKey));
    }

    return weeklyDataAsync.when(
      skipLoadingOnRefresh: true,
      data: (weeklyData) {
        final prayers = List<Map<String, dynamic>>.from(weeklyData['prayers']);
        final publishedPrayers =
            prayers.where((p) => p['status'] == 'published').toList();
        final recordSubmission = weeklyData['record_submission'] is Map
            ? Map<String, dynamic>.from(weeklyData['record_submission'])
            : <String, dynamic>{};
        final isGroupNoMeeting = isRecordNoMeetingSubmission(
          recordSubmission,
          RecordSubmissionKind.prayer,
        );

        if (publishedPrayers.isEmpty) {
          return RefreshIndicator(
            onRefresh: () => useDepartmentFeed && deptId.isNotEmpty
                ? _refreshDepartmentFeed(deptId, churchId, workspaceKey)
                : _refreshGroupFeed(groupId, churchId, workspaceKey),
            color: AppTheme.brandInk,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const SizedBox(height: 24),
                if (noMeeting != null)
                  _buildNoMeetingCardInFeed(noMeeting, deptId, selectedDate,
                      showCancelButton: activeRole == AppRole.admin)
                else if (isGroupNoMeeting)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: _buildNoMeetingPrayerItemInList(gName,
                        groupColor: gColor),
                  )
                else
                  const Center(child: Text('아직 등록된 기도제목이 없습니다.')),
              ],
            ),
          );
        }

        // [SORT] 이름순(부부순) 정렬 (Marriage Key Sort)
        publishedPrayers.sort((a, b) {
          final m1 = a['member_directory'] ?? {};
          final m2 = b['member_directory'] ?? {};

          String getMarriageKey(Map<String, dynamic> m) {
            final name = (m['full_name'] as String?)?.trim() ?? '';
            final spouse = (m['spouse_name'] as String?)?.trim() ?? '';
            if (spouse.isEmpty) return name;
            final list = [name, spouse];
            list.sort();
            return list.join('_');
          }

          final k1 = getMarriageKey(m1);
          final k2 = getMarriageKey(m2);

          if (k1 != k2) return k1.compareTo(k2);

          final n1 = (m1['full_name'] as String?)?.trim() ?? '';
          final n2 = (m2['full_name'] as String?)?.trim() ?? '';
          return n1.compareTo(n2);
        });

        return RefreshIndicator(
          onRefresh: () => useDepartmentFeed && deptId.isNotEmpty
              ? _refreshDepartmentFeed(deptId, churchId, workspaceKey)
              : _refreshGroupFeed(groupId, churchId, workspaceKey),
          color: AppTheme.brandInk,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 40),
            itemCount: publishedPrayers.length,
            itemBuilder: (context, index) {
              final gColor =
                  _parseColor(groupInfo['color_hex']); // [NEW] 단일 조 뷰에서도 색상 적용
              return _buildPrayerItemInList(
                  publishedPrayers[index], groupId, gName,
                  groupColor: gColor, pageRef: pageRef, weekDate: selectedDate);
            },
          ),
        );
      },
      loading: () => _buildSkeletonList(),
      error: (e, s) {
        // [FIX] 모든 에러 텍스트 표시 대신 스켈레톤
        return _buildSkeletonList();
      },
    );
  }

  Color? _parseColor(String? hexString) {
    if (hexString == null || hexString.isEmpty) return null;
    try {
      final buffer = StringBuffer();
      if (hexString.length == 6 || hexString.length == 7) buffer.write('ff');
      buffer.write(hexString.replaceFirst('#', ''));
      return AppTheme.displayGroupColor(
          Color(int.parse(buffer.toString(), radix: 16)));
    } catch (_) {
      return null;
    }
  }

  Widget _buildPrayerItemInList(
      Map<String, dynamic> prayer, String groupId, String groupName,
      {Color? groupColor,
      required WidgetRef pageRef,
      required DateTime weekDate}) {
    final prayerMemberDirectory =
        Map<String, dynamic>.from((prayer['member_directory'] as Map?) ?? {});
    final canonicalName = prayerMemberDirectory['full_name'] ??
        prayerMemberDirectory['display_name'];
    final canonicalProfileId =
        prayerMemberDirectory['profile_id']?.toString().trim();
    if (canonicalName is String &&
        canonicalName.trim().isNotEmpty &&
        canonicalProfileId != null &&
        canonicalProfileId.isNotEmpty) {
      return _buildPrayerCardFromMemberInfo(
        prayer,
        groupId,
        groupName,
        weekDate,
        prayerMemberDirectory,
        groupColor: groupColor,
      );
    }

    return pageRef.watch(groupMembersProvider(groupId)).when(
          data: (members) {
            final dirId = prayer['directory_member_id'];
            final memberInfo = members.firstWhere((m) => m['id'] == dirId,
                orElse: () => prayerMemberDirectory.isNotEmpty
                    ? prayerMemberDirectory
                    : {'full_name': '알 수 없음'});
            return _buildPrayerCardFromMemberInfo(
              prayer,
              groupId,
              groupName,
              weekDate,
              Map<String, dynamic>.from(memberInfo),
              groupColor: groupColor,
            );
          },
          loading: () => const PrayerCardSkeleton(),
          error: (e, s) {
            // [FIX] 에러 발생 시 카드 스켈레톤 유지
            return const PrayerCardSkeleton();
          },
        );
  }

  Widget _buildPrayerCardFromMemberInfo(
    Map<String, dynamic> prayer,
    String groupId,
    String groupName,
    DateTime weekDate,
    Map<String, dynamic> memberInfo, {
    Color? groupColor,
  }) {
    final prayerMemberDirectory =
        Map<String, dynamic>.from((prayer['member_directory'] as Map?) ?? {});
    final memberProfile = memberInfo['profiles'];
    final avatarUrl = memberInfo['avatar_url']?.toString() ??
        (memberProfile is Map ? memberProfile['avatar_url']?.toString() : null);
    final displayGroupName = (prayer['recorded_group_name'] ??
            prayerMemberDirectory['recorded_group_name'] ??
            groupName)
        .toString();

    return PrayerCard(
      key: ValueKey(prayer['id']?.toString() ?? 'unknown_${prayer.hashCode}'),
      prayerId: (prayer['id'] ?? '').toString(),
      profileId: (memberInfo['profile_id'] ?? '').toString(),
      name: (memberInfo['full_name'] ?? memberInfo['display_name'] ?? '알 수 없음')
          .toString(),
      groupName: displayGroupName,
      content: (prayer['content'] ?? '').toString(),
      avatarUrl: avatarUrl,
      isDraft: prayer['status'] != 'published',
      togetherCount: prayer['together_count'] ?? 0,
      groupColor: groupColor,
      onPrayerUpdated: () => _invalidatePrayerFeedForItem(groupId, weekDate),
    );
  }

  void _invalidatePrayerFeedForItem(String groupId, DateTime weekDate) {
    final profile = ref.read(userProfileProvider).valueOrNull;
    if (profile == null) return;
    final role = ref.read(activeRoleProvider);
    final workspaceKey = _prayerWorkspaceCacheKey(role);
    final isDepartmentRole = role == AppRole.admin || role == AppRole.leader;
    final departmentId = profile.departmentId;
    final churchId = profile.churchId ?? '';
    if (isDepartmentRole && departmentId != null && departmentId.isNotEmpty) {
      final key = prayerFeedCacheKey(
        accountId: profile.id,
        workspaceKey: workspaceKey,
        resourceId: departmentId,
        churchId: churchId,
        date: weekDate,
      );
      ref.invalidate(departmentPrayerFeedDataProvider(key));
      return;
    }
    final key = prayerFeedCacheKey(
      accountId: profile.id,
      workspaceKey: workspaceKey,
      resourceId: groupId,
      churchId: churchId,
      date: weekDate,
    );
    ref.invalidate(weeklyPrayerFeedDataProvider(key));
  }

  Widget _buildNoMeetingPrayerItemInList(String groupName,
      {Color? groupColor}) {
    final accent = groupColor ?? AppTheme.brandInk;
    final displayGroupName = groupName.isEmpty ? '새가족 조' : groupName;

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppTheme.divider),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.03),
            blurRadius: 15,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: accent.withOpacity(0.1),
                  child:
                      Icon(Icons.event_busy_rounded, size: 18, color: accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '새가족 모임 없음',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                          color: AppTheme.textMain,
                          fontFamily: 'Pretendard',
                        ),
                      ),
                      Container(
                        margin: const EdgeInsets.only(top: 4),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: accent.withOpacity(0.08),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: accent.withOpacity(0.1)),
                        ),
                        child: Text(
                          displayGroupName,
                          style: TextStyle(
                            color: accent,
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            fontFamily: 'Pretendard',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Text(
              '이번 주 새가족 조모임은 진행하지 않았습니다.',
              style: TextStyle(
                fontSize: 14.5,
                height: 1.6,
                color: AppTheme.textMain,
                fontFamily: 'Pretendard',
              ),
            ),
          ),
          const Divider(height: 1, color: Color(0xFFF1F5F9)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, size: 18, color: accent),
                const SizedBox(width: 8),
                Text(
                  '모임 없음 제출 완료',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: accent,
                    fontWeight: FontWeight.w700,
                    fontFamily: 'Pretendard',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSkeletonList() {
    return ListView.builder(
      padding: const EdgeInsets.all(20),
      itemCount: 3,
      itemBuilder: (context, index) => const PrayerCardSkeleton(),
    );
  }

  // 빈 피드 상태 + 모임없는 날 지정 버튼 (전체 탭, 관리자 전용)
  Widget _buildEmptyWithDesignateButton(String deptId, DateTime selectedWeek) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: const Icon(lucide.LucideIcons.bookOpen,
                size: 24, color: AppTheme.textSub),
          ),
          const SizedBox(height: 12),
          const Text(
            '등록된 기도제목이 없습니다.',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: AppTheme.textSub,
              fontFamily: 'Pretendard',
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '이번 주 모임이 없나요?',
            style: TextStyle(
                fontSize: 13,
                color: AppTheme.textSub,
                fontFamily: 'Pretendard'),
          ),
          const SizedBox(height: 20),
          OutlinedButton.icon(
            onPressed: () => _showNoMeetingDialog(deptId, selectedWeek),
            icon: const Icon(Icons.event_busy_rounded,
                size: 16, color: Color(0xFFF97316)),
            label: const Text(
              '모임없는 날로 지정하기',
              style: TextStyle(
                  color: Color(0xFFF97316),
                  fontWeight: FontWeight.w600,
                  fontFamily: 'Pretendard'),
            ),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: Color(0xFFFB923C)),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            ),
          ),
        ],
      ),
    );
  }

  // 빈 피드 안에 표시하는 모임없는 날 안내 카드 (이미 지정된 경우)
  Widget _buildNoMeetingCardInFeed(
      NoMeetingDayModel noMeeting, String deptId, DateTime selectedWeek,
      {bool showCancelButton = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppTheme.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: AppTheme.brandWeak,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.event_busy_rounded,
                  color: Color(0xFFF97316), size: 20),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '이번 주는 모임이 없습니다',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppTheme.textMain,
                      fontSize: 15,
                      fontFamily: 'Pretendard',
                      letterSpacing: -0.3,
                    ),
                  ),
                  if (noMeeting.reason.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      noMeeting.reason,
                      style: const TextStyle(
                        color: AppTheme.textSub,
                        fontSize: 13,
                        fontFamily: 'Pretendard',
                        height: 1.4,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (showCancelButton) ...[
              const SizedBox(width: 8),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _cancelNoMeetingDay(deptId, selectedWeek),
                  borderRadius: BorderRadius.circular(8),
                  splashColor: const Color(0xFFF97316).withOpacity(0.12),
                  highlightColor: AppTheme.brandWeak,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: const [
                        Icon(Icons.close_rounded,
                            color: Color(0xFFF97316), size: 14),
                        SizedBox(width: 4),
                        Text(
                          '취소',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFFF97316),
                            fontFamily: 'Pretendard',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _showNoMeetingDialog(
      String deptId, DateTime selectedWeek) async {
    final reason = await showAppDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const NoMeetingDayDialog(),
    );

    if (reason == null || !mounted) return;
    await _designateNoMeetingDay(deptId, selectedWeek, reason);
  }

  Future<void> _designateNoMeetingDay(
      String deptId, DateTime selectedWeek, String reason) async {
    final profile = ref.read(userProfileProvider).value;
    if (profile == null) return;
    try {
      await ref.read(repositoryProvider).setNoMeetingDay(
            departmentId: deptId,
            weekDate: selectedWeek,
            reason: reason,
            createdBy: profile.id,
          );
      ref.invalidate(noMeetingDayProvider);
      ref.invalidate(noMeetingDaysInMonthProvider);
      if (mounted)
        SnackBarUtil.showSnackBar(context, message: '모임없는 날로 지정했습니다.');
    } catch (e) {
      if (mounted)
        SnackBarUtil.showSnackBar(context,
            message: '지정에 실패했습니다.', isError: true);
    }
  }

  Future<void> _cancelNoMeetingDay(String deptId, DateTime selectedWeek) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AppDialogSurface(
        padding: EdgeInsets.zero,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 48),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF3CD),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(lucide.LucideIcons.alertTriangle,
                        size: 18, color: Color(0xFFF59E0B)),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      '지정 취소',
                      style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                          color: AppTheme.textMain,
                          fontFamily: 'Pretendard',
                          letterSpacing: -0.5),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                '모임없는 날 지정을 취소하시겠습니까?\n취소 후에는 다시 지정할 수 있습니다.',
                style: TextStyle(
                    fontSize: 14,
                    color: AppTheme.textSub,
                    fontFamily: 'Pretendard',
                    height: 1.6),
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 48),
                        foregroundColor: AppTheme.textSub,
                        side: const BorderSide(color: AppTheme.border),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('아니오',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              fontFamily: 'Pretendard')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 48),
                        backgroundColor: const Color(0xFFF97316),
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      child: const Text('취소하기',
                          style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              fontFamily: 'Pretendard')),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(repositoryProvider)
          .cancelNoMeetingDay(deptId, selectedWeek);
      ref.invalidate(noMeetingDayProvider);
      ref.invalidate(noMeetingDaysInMonthProvider);
      if (mounted) SnackBarUtil.showSnackBar(context, message: '지정이 취소되었습니다.');
    } catch (e) {
      if (mounted)
        SnackBarUtil.showSnackBar(context,
            message: '취소에 실패했습니다.', isError: true);
    }
  }
}

class _PrayerTabPage extends ConsumerStatefulWidget {
  final TabController controller;
  final int index;
  final Widget Function(WidgetRef ref) builder;

  const _PrayerTabPage({
    required this.controller,
    required this.index,
    required this.builder,
    super.key,
  });

  @override
  ConsumerState<_PrayerTabPage> createState() => _PrayerTabPageState();
}

class _PrayerTabPageState extends ConsumerState<_PrayerTabPage> {
  bool _hasBeenSelected = false;

  @override
  void initState() {
    super.initState();
    _hasBeenSelected = widget.controller.index == widget.index;
    widget.controller.addListener(_handleSelectionChange);
  }

  @override
  void didUpdateWidget(covariant _PrayerTabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleSelectionChange);
      _hasBeenSelected = widget.controller.index == widget.index;
      widget.controller.addListener(_handleSelectionChange);
    }
  }

  void _handleSelectionChange() {
    if (!mounted ||
        widget.controller.index != widget.index ||
        _hasBeenSelected) {
      return;
    }
    setState(() => _hasBeenSelected = true);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleSelectionChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.controller.index == widget.index) _hasBeenSelected = true;
    if (!_hasBeenSelected) return const SizedBox.shrink();
    return widget.builder(ref);
  }
}

class PrayerCardSkeleton extends StatelessWidget {
  const PrayerCardSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.symmetric(
          horizontal: 20,
          vertical: 16), // [FIX] Slightly reduced vertical padding
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppTheme.divider),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min, // [FIX] Use minimum space
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const AppSkeleton(
                width: 40,
                height: 40,
                borderRadius: BorderRadius.all(Radius.circular(20)),
              ),
              const SizedBox(width: 12),
              Column(
                mainAxisSize: MainAxisSize.min, // [FIX]
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  AppSkeleton(
                    width: 80,
                    height: 14,
                  ),
                  SizedBox(height: 6),
                  AppSkeleton(
                    width: 120,
                    height: 10,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          const AppSkeleton(
            width: double.infinity,
            height: 14,
          ),
          const SizedBox(height: 8),
          const AppSkeleton(
            width: 200,
            height: 14,
          ),
        ],
      ),
    );
  }
}
