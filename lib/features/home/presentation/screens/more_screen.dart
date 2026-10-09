import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/constants/app_constants.dart';
import 'package:grace_note/features/auth/presentation/screens/login_screen.dart';
import 'package:grace_note/core/providers/user_role_provider.dart';
import 'package:grace_note/core/widgets/app_skeleton.dart';
import 'package:grace_note/core/widgets/completed_bottom_sheet.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/core/widgets/groo_avatar.dart';
import 'package:lucide_icons/lucide_icons.dart' as lucide;
import 'package:grace_note/core/utils/snack_bar_util.dart';
import 'package:grace_note/core/services/web_update_runtime.dart';

class MoreScreen extends ConsumerStatefulWidget {
  const MoreScreen({super.key});

  @override
  ConsumerState<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends ConsumerState<MoreScreen> {
  bool _spaceSheetOpen = false;
  void _reloadApp() {
    if (kIsWeb) {
      reloadBrowserWindow();
      return;
    }
    ref.invalidate(userGroupsProvider);
    ref.invalidate(userProfileProvider);
    ref.invalidate(unreadInquiryCountProvider);
    SnackBarUtil.showSnackBar(context, message: '계정과 소속 정보를 다시 불러옵니다.');
  }

  @override
  void initState() {
    super.initState();
    // [SYNC FIX] 화면 진입 시 소속 정보 및 관련 데이터 강제 갱신
    // 마이크로오스크로 실행하여 빌드 단계와 분리
    Future.microtask(() {
      ref.invalidate(userGroupsProvider);
      ref.invalidate(userProfileProvider);
      ref.invalidate(unreadInquiryCountProvider);
    });
  }

  @override
  Widget build(BuildContext context) {
    final groupsAsync = ref.watch(userGroupsProvider);
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: const Text('더보기',
            style: TextStyle(
                fontWeight: FontWeight.w800,
                color: AppTheme.textMain,
                fontSize: 17,
                fontFamily: 'Pretendard',
                letterSpacing: -0.5)),
        centerTitle: true,
        backgroundColor: Colors.white,
        elevation: 0,
        shape:
            const Border(bottom: BorderSide(color: AppTheme.border, width: 1)),
      ),
      body: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: Column(
          children: [
            const SizedBox(height: 16),
            _buildProfileCard(context, ref),
            const SizedBox(height: 24),
            _buildMenuSection(
              context: context,
              title: '즐겨찾기',
              items: [
                _MenuItem(
                    icon: lucide.LucideIcons.bookmark,
                    label: '저장된 기도제목',
                    onTap: () => context.push('/more/saved-prayers')),
              ],
            ),
            const SizedBox(height: 20),
            groupsAsync.when(
              skipLoadingOnReload: true,
              skipError: true,
              data: (groups) {
                final activeRole = ref.watch(activeRoleProvider);
                final isLeaderMode = activeRole == AppRole.leader;

                return Column(
                  children: [
                    if (isLeaderMode) ...[
                      _buildMenuSection(
                        context: context,
                        title: '사역 관리',
                        items: [
                          _MenuItem(
                              icon: lucide.LucideIcons.users,
                              label: '조원 관리',
                              onTap: () {
                                final activeMembership =
                                    ref.read(activeMembershipProvider);
                                if (activeMembership == null) {
                                  SnackBarUtil.showSnackBar(context,
                                      message: '활성화된 소속 정보가 없습니다.',
                                      isError: true);
                                  return;
                                }

                                final group = groups.firstWhere(
                                  (g) =>
                                      g['group_id'] == activeMembership.groupId,
                                  orElse: () => <String, dynamic>{},
                                );

                                if (group.isEmpty) {
                                  SnackBarUtil.showSnackBar(context,
                                      message: '관리할 수 있는 조가 없습니다.',
                                      isError: true);
                                  return;
                                }

                                context.push('/more/group-admin', extra: {
                                  'groupId': group['group_id'],
                                  'groupName': group['group_name'],
                                });
                              }),
                        ],
                      ),
                      const SizedBox(height: 20),
                    ],
                    _buildMenuSection(
                      context: context,
                      title: '설정',
                      items: [
                        if (isLeaderMode)
                          _MenuItem(
                              icon: lucide.LucideIcons.sparkles,
                              label: 'AI 스타일 설정',
                              onTap: () {
                                context.push('/more/ai-settings');
                              }),
                        _MenuItem(
                            icon: lucide.LucideIcons.user,
                            label: '프로필 및 계정 관리',
                            onTap: () {
                              context.push('/more/profile');
                            }),
                        _MenuItem(
                            icon: lucide.LucideIcons.bell,
                            label: '알림 설정',
                            onTap: () {
                              context.push('/more/notifications');
                            }),
                      ],
                    ),
                    const SizedBox(height: 20),
                  ],
                );
              },
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
            ),
            _buildMenuSection(
              context: context,
              title: '고객지원',
              items: [
                _MenuItem(
                    icon: lucide.LucideIcons.megaphone,
                    label: '공지사항',
                    showBadge:
                        ref.watch(hasNewNoticesProvider).valueOrNull ?? false,
                    onTap: () {
                      context.push('/more/notices');
                    }),
                _MenuItem(
                    icon: lucide.LucideIcons.messageSquare,
                    label: '1:1 문의하기',
                    showBadge:
                        (ref.watch(unreadInquiryCountProvider).valueOrNull ??
                                0) >
                            0,
                    onTap: () {
                      context.push('/more/inquiry');
                    }),
                _MenuItem(
                    icon: lucide.LucideIcons.bookOpen,
                    label: '서비스 가이드 및 FAQ',
                    onTap: () {
                      context.push('/more/guide');
                    }),
                _MenuItem(
                    icon: lucide.LucideIcons.settings,
                    label: '이용 동의 설정',
                    onTap: () => context.push('/consent-settings')),
                _MenuItem(
                    icon: lucide.LucideIcons.fileText,
                    label: '이용약관',
                    onTap: () => context.push('/legal/terms')),
                _MenuItem(
                    icon: lucide.LucideIcons.fileText,
                    label: '개인정보처리방침',
                    onTap: () => context.push('/legal/privacy')),
                _MenuItem(
                    icon: lucide.LucideIcons.fileText,
                    label: '계정 삭제 안내',
                    onTap: () => context.push('/legal/deletion')),
                _MenuItem(
                    icon: lucide.LucideIcons.user,
                    label: '계정 삭제 요청',
                    onTap: () => context.push('/account-deletion')),
                _MenuItem(
                    icon: lucide.LucideIcons.bookOpen,
                    label: '오픈소스 라이선스',
                    onTap: () {
                      context.push('/more/licenses');
                    }),
              ],
            ),
            const SizedBox(height: 48),
            // Refresh & Logout section - same card style as other menu sections
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: AppTheme.border, width: 1.0),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.03),
                      blurRadius: 20,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  children: [
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryViolet.withOpacity(0.07),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(lucide.LucideIcons.refreshCw,
                            size: 20, color: AppTheme.primaryViolet),
                      ),
                      title: const Text('앱 새로고침',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textMain,
                              fontFamily: 'Pretendard',
                              letterSpacing: -0.5)),
                      trailing: Icon(lucide.LucideIcons.chevronRight,
                          color: AppTheme.textSub, size: 16),
                      onTap: _reloadApp,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 8),
                      shape: const RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.vertical(top: Radius.circular(24)),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Divider(
                          height: 1, color: AppTheme.divider.withOpacity(0.5)),
                    ),
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: AppTheme.error.withOpacity(0.07),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.logout_rounded,
                            size: 20, color: AppTheme.error),
                      ),
                      title: const Text('로그아웃',
                          style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.error,
                              fontFamily: 'Pretendard',
                              letterSpacing: -0.5)),
                      trailing: Icon(lucide.LucideIcons.chevronRight,
                          color: AppTheme.textSub, size: 16),
                      onTap: () async {
                        final confirm = await showAppDialog<bool>(
                          context: context,
                          builder: (context) => AppAlertDialog(
                            backgroundColor: Colors.white,
                            surfaceTintColor: Colors.white,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(24)),
                            title: const Text('로그아웃',
                                style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontFamily: 'Pretendard')),
                            content: const Text('정말 로그아웃 하시겠습니까?',
                                style: TextStyle(
                                    fontWeight: FontWeight.w500,
                                    fontFamily: 'Pretendard')),
                            actions: [
                              TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('취소',
                                      style: TextStyle(
                                          color: AppTheme.textSub,
                                          fontWeight: FontWeight.w700))),
                              TextButton(
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('로그아웃',
                                      style: TextStyle(
                                          color: AppTheme.error,
                                          fontWeight: FontWeight.w900))),
                            ],
                          ),
                        );

                        if (confirm == true) {
                          await ref.read(repositoryProvider).signOut();
                          ref.invalidate(userProfileProvider);
                          ref.invalidate(userProfileFutureProvider);
                          ref.invalidate(userGroupsProvider);
                          ref.invalidate(prayerInteractionsProvider);
                          ref.invalidate(savedPrayersProvider);
                          ref.invalidate(weeklyDataProvider);
                          ref.invalidate(departmentWeeklyDataProvider);
                          ref.invalidate(weekIdProvider);
                          ref.invalidate(selectedWeekDateProvider);
                          ref.invalidate(attendanceSelectedWeekProvider);
                          ref.invalidate(memberPrayerHistoryProvider);
                          ref.read(activeMembershipProvider.notifier).reset();

                          if (context.mounted) {
                            Navigator.pushAndRemoveUntil(
                                context,
                                MaterialPageRoute(
                                    builder: (context) => const LoginScreen()),
                                (route) => false);
                          }
                        }
                      },
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 8),
                      shape: const RoundedRectangleBorder(
                        borderRadius:
                            BorderRadius.vertical(bottom: Radius.circular(24)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 24),
            Center(
              child: Text(
                'v${AppConstants.appVersion}',
                style: const TextStyle(
                    color: AppTheme.textSub,
                    fontSize: 13,
                    fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(height: 60),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileCard(BuildContext context, WidgetRef ref) {
    final profileAsync = ref.watch(userProfileProvider);
    final groupsAsync = ref.watch(userGroupsProvider);
    final unreadInquiryCount =
        ref.watch(unreadInquiryCountProvider).valueOrNull ?? 0;
    final hasNewNotices = ref.watch(hasNewNoticesProvider).valueOrNull ?? false;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppTheme.border, width: 1.0),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        children: [
          Stack(
            alignment: Alignment.bottomRight,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.08),
                      blurRadius: 15,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(44),
                  child: profileAsync.when(
                    skipLoadingOnReload: true,
                    skipError: true,
                    data: (profile) => GrooAvatar(
                      imageUrl: profile?.avatarUrl,
                      radius: 44,
                      backgroundColor: AppTheme.accentViolet,
                    ),
                    loading: () => const GrooAvatar(
                      radius: 44,
                      backgroundColor: AppTheme.accentViolet,
                    ),
                    error: (_, __) => const GrooAvatar(
                      radius: 44,
                      backgroundColor: AppTheme.accentViolet,
                    ),
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: AppTheme.success,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2),
                ),
                child: Icon(lucide.LucideIcons.check,
                    color: Colors.white, size: 10),
              ),
            ],
          ),
          const SizedBox(height: 20),
          profileAsync.when(
            skipLoadingOnRefresh: true,
            skipLoadingOnReload: true,
            skipError: true,
            data: (profile) => Text('${profile?.fullName ?? "성도"}님',
                style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.textMain,
                    fontFamily: 'Pretendard')),
            loading: () => const AppSkeleton(width: 80, height: 28),
            error: (_, __) => const AppSkeleton(width: 80, height: 28),
          ),
          const SizedBox(height: 8),
          const SizedBox(height: 8),
          groupsAsync.when(
            skipLoadingOnRefresh: true,
            skipLoadingOnReload: true,
            skipError: true,
            data: (groups) {
              // [FIX] UI 렌더링 전 데이터 준비
              UserMembership? activeMembership =
                  ref.watch(activeMembershipProvider);
              final availableMemberships =
                  ref.watch(availableMembershipsProvider);
              final workMemberships = availableMemberships
                  .where((membership) =>
                      membership.roleInGroup == 'leader' ||
                      membership.roleInGroup == 'admin')
                  .toList();

              final label = activeMembership == null
                  ? '나의 공간'
                  : activeMembership.groupId == 'global_admin'
                      ? '관리자 공간'
                      : '${activeMembership.groupName} · ${activeMembership.roleLabel}';
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Material(
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: const BorderSide(color: AppTheme.border)),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: workMemberships.isEmpty
                        ? null
                        : () => _showRoleSelectionSheet(context, ref),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(children: [
                        Icon(
                            activeMembership == null
                                ? Icons.person_outline
                                : Icons.groups_outlined,
                            color: AppTheme.textMain),
                        const SizedBox(width: 12),
                        Expanded(
                            child: Text(label,
                                style: const TextStyle(
                                    color: AppTheme.textMain,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700))),
                        if (workMemberships.isNotEmpty) ...[
                          const Text('전환',
                              style: TextStyle(
                                  color: AppTheme.textMain, fontSize: 13)),
                          const SizedBox(width: 4),
                          const Icon(Icons.unfold_more_rounded,
                              color: AppTheme.textMain, size: 20),
                        ],
                      ]),
                    ),
                  ),
                ),
              );
            },
            loading: () => const AppSkeleton(
                width: 120,
                height: 20,
                borderRadius: BorderRadius.all(Radius.circular(10))),
            error: (_, __) => const AppSkeleton(
                width: 120,
                height: 20,
                borderRadius: BorderRadius.all(Radius.circular(10))),
          ),
        ],
      ),
    );
  }

  Widget _buildBadge(String text, Color bgColor, Color textColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: textColor.withOpacity(0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: TextStyle(
                color: textColor,
                fontSize: 12,
                fontWeight: FontWeight.w800,
                fontFamily: 'Pretendard'),
          ),
          const SizedBox(width: 4),
          Icon(Icons.keyboard_arrow_down_rounded, size: 14, color: textColor),
        ],
      ),
    );
  }

  Widget _buildMenuSection(
      {required BuildContext context,
      required String title,
      required List<_MenuItem> items}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(title,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.textSub,
                    fontFamily: 'Pretendard',
                    letterSpacing: -0.3)),
          ),
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: AppTheme.border, width: 1.0),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.03),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              children: items.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                final isLast = index == items.length - 1;
                final accent = title.contains('고객') || title.contains('서비스')
                    ? AppTheme.chartAccent
                    : AppTheme.brandInk;

                return Column(
                  children: [
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: accent.withOpacity(0.09),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(item.icon, size: 20, color: accent),
                      ),
                      title: Text(item.label,
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.textMain,
                              fontFamily: 'Pretendard',
                              letterSpacing: -0.5)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (item.showBadge)
                            Container(
                              margin: const EdgeInsets.only(right: 8),
                              width: 8,
                              height: 8,
                              decoration: const BoxDecoration(
                                  color: Colors.red, shape: BoxShape.circle),
                            ),
                          Icon(lucide.LucideIcons.chevronRight,
                              color: AppTheme.textSub, size: 16),
                        ],
                      ),
                      onTap: item.onTap,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20, vertical: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.vertical(
                          top: index == 0
                              ? const Radius.circular(24)
                              : Radius.zero,
                          bottom:
                              isLast ? const Radius.circular(24) : Radius.zero,
                        ),
                      ),
                    ),
                    if (!isLast)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20),
                        child: Divider(
                            height: 1,
                            color: AppTheme.divider.withOpacity(0.5)),
                      ),
                  ],
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}

class _MenuItem {
  final IconData icon;
  final String label;
  final bool showBadge;
  final VoidCallback onTap;
  _MenuItem(
      {required this.icon,
      required this.label,
      required this.onTap,
      this.showBadge = false});
}

extension MoreScreenRoleExtension on _MoreScreenState {
  void _resetRecordContext(WidgetRef ref) {
    ref.invalidate(selectedWeekDateProvider);
    ref.invalidate(attendanceSelectedWeekProvider);
    ref.read(shouldAutoOpenAttendanceCheckProvider.notifier).state = false;
    ref.read(attendanceActionProvider.notifier).state = null;
  }

  Future<void> _selectSpace({
    required BuildContext routeContext,
    required WidgetRef ref,
    UserMembership? membership,
  }) async {
    final notifier = ref.read(activeMembershipProvider.notifier);
    if (membership == null) {
      await notifier.setPersonalSpace();
    } else {
      await notifier.setMembership(membership);
    }
    _resetRecordContext(ref);

    if (!mounted) return;
    if (routeContext.mounted) routeContext.go('/record');
  }

  Future<void> _showRoleSelectionSheet(
      BuildContext context, WidgetRef ref) async {
    if (_spaceSheetOpen) return;
    _spaceSheetOpen = true;
    final memberships = ref
        .read(availableMembershipsProvider)
        .where((membership) =>
            membership.roleInGroup == 'leader' ||
            membership.roleInGroup == 'admin')
        .toList();
    final activeMembership = ref.read(activeMembershipProvider);
    final today = DateTime.now();
    final currentMemberships = memberships
        .where((membership) =>
            membership.groupId == 'global_admin' ||
            membership.isActiveOnWeek(today))
        .toList();
    final pastMemberships = memberships
        .where((membership) =>
            membership.groupId != 'global_admin' &&
            !membership.isActiveOnWeek(today))
        .toList();

    Widget buildSpaceTile({
      required String label,
      required bool isSelected,
      required IconData icon,
      required String description,
      required VoidCallback onTap,
    }) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
            decoration: BoxDecoration(
              color: AppTheme.background,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: isSelected ? AppTheme.chartAccent : AppTheme.border,
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Padding(
                    padding: const EdgeInsets.only(right: 14),
                    child: Icon(icon,
                        color: isSelected
                            ? AppTheme.chartAccent
                            : AppTheme.chartAccent)),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight:
                                isSelected ? FontWeight.w900 : FontWeight.w700,
                            color: isSelected
                                ? AppTheme.chartAccent
                                : AppTheme.textMain,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(description,
                            style: const TextStyle(
                                fontSize: 12, color: AppTheme.textSub)),
                      ]),
                ),
                if (isSelected)
                  const Icon(Icons.check_circle_rounded,
                      color: AppTheme.chartAccent, size: 24),
              ],
            ),
          ),
        ),
      );
    }

    Widget buildPersonalTile(BuildContext sheetContext) {
      return buildSpaceTile(
        label: '나의 공간',
        icon: Icons.person_outline,
        description: '내 기도 히스토리와 개인 기도·예배 기록',
        isSelected: activeMembership == null,
        onTap: () => Navigator.of(sheetContext).pop(const _SpaceChoice()),
      );
    }

    Widget buildMembershipTile(
        BuildContext sheetContext, UserMembership membership) {
      final isSelected = activeMembership == membership;
      final String label = membership.groupId == 'global_admin'
          ? '관리자 공간'
          : '${membership.groupName} · 조장';

      return buildSpaceTile(
        label: label,
        icon: Icons.groups_outlined,
        description: membership.groupId == 'global_admin'
            ? '교회·부서와 구성원 관리'
            : '조원 출석과 기도제목 관리',
        isSelected: isSelected,
        onTap: () => Navigator.of(sheetContext).pop(_SpaceChoice(membership)),
      );
    }

    try {
      final choice = await showCompletedBottomSheet<_SpaceChoice>(
        context: context,
        backgroundColor: Colors.transparent,
        isScrollControlled: true,
        builder: (sheetContext) => Container(
          padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 24),
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppTheme.divider,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                '공간 선택',
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w900,
                    color: AppTheme.textMain),
              ),
              const SizedBox(height: 8),
              const Text(
                '개인 기록과 맡은 조의 업무를 나누어 이용해요.',
                style: TextStyle(fontSize: 14, color: AppTheme.textSub),
              ),
              const SizedBox(height: 24),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    buildPersonalTile(sheetContext),
                    ...currentMemberships.map((membership) =>
                        buildMembershipTile(sheetContext, membership)),
                    if (pastMemberships.isNotEmpty)
                      Theme(
                        data: Theme.of(sheetContext)
                            .copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          childrenPadding: EdgeInsets.zero,
                          initiallyExpanded: pastMemberships.any(
                              (membership) => membership == activeMembership),
                          title: const Text(
                            '과거 업무공간 보기',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.textSub,
                            ),
                          ),
                          subtitle: const Text(
                            '이전 주차 기록을 확인하거나 보정할 때만 선택하세요.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSub,
                            ),
                          ),
                          children: pastMemberships
                              .map((membership) =>
                                  buildMembershipTile(sheetContext, membership))
                              .toList(),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      );
      if (choice != null && mounted && context.mounted) {
        await _selectSpace(
            routeContext: context, ref: ref, membership: choice.membership);
      }
    } finally {
      _spaceSheetOpen = false;
    }
  }

  Widget _buildRoleSelector(BuildContext context, WidgetRef ref) {
    return const SizedBox.shrink();
  }
}

class _SpaceChoice {
  const _SpaceChoice([this.membership]);
  final UserMembership? membership;
}
