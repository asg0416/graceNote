import 'weekly_joint_group.dart';

/// Pure client checks mirroring the narrower SQL scope predicates.
class WeeklyJointGroupPolicy {
  const WeeklyJointGroupPolicy._();

  static DateTime serviceWeekStart(DateTime date) {
    final day = DateTime(date.year, date.month, date.day);
    return day.subtract(Duration(days: day.weekday % 7));
  }

  static bool isSameServiceWeek(DateTime first, DateTime second) {
    final firstStart = serviceWeekStart(first);
    final secondStart = serviceWeekStart(second);
    return firstStart.year == secondStart.year &&
        firstStart.month == secondStart.month &&
        firstStart.day == secondStart.day;
  }

  static String? validateScope({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String actingGroupId,
    required String sourceGroupId,
    DateTime? selectedDate,
    DateTime? weekStart,
  }) {
    if ([
      churchId,
      departmentId,
      weekId,
      actingGroupId,
      sourceGroupId,
    ].any((value) => value.trim().isEmpty)) {
      return '교회·부서·주차·두 조의 식별자가 모두 필요합니다.';
    }
    if (actingGroupId == sourceGroupId) {
      return '합조에는 서로 다른 두 조가 필요합니다.';
    }
    if (selectedDate != null &&
        weekStart != null &&
        !isSameServiceWeek(selectedDate, weekStart)) {
      return '합조는 선택한 서비스 주차 안에서만 할 수 있습니다.';
    }
    return null;
  }

  static bool canAct({
    required bool isMaster,
    required bool isApprovedAdmin,
    required bool isActingGroupLeader,
  }) {
    return isMaster || isApprovedAdmin || isActingGroupLeader;
  }

  static bool canRead({
    required bool isMaster,
    required bool isApprovedAdmin,
    required bool isActingGroupLeader,
    required bool isSourceGroupLeader,
  }) {
    return isMaster ||
        isApprovedAdmin ||
        isActingGroupLeader ||
        isSourceGroupLeader;
  }

  /// A row can be edited through a joint agreement only when all historical
  /// ownership fields still point at the source group for that scope.
  static bool canWriteRecord({
    required WeeklyJointGroup jointGroup,
    required String weekId,
    required String groupId,
    required String recordedGroupId,
    required String recordedDepartmentId,
    required bool isMaster,
    required bool isApprovedAdmin,
    required bool isActingGroupLeader,
    required bool isSourceGroupLeader,
  }) {
    return canRead(
          isMaster: isMaster,
          isApprovedAdmin: isApprovedAdmin,
          isActingGroupLeader: isActingGroupLeader,
          isSourceGroupLeader: isSourceGroupLeader,
        ) &&
        weekId == jointGroup.weekId &&
        groupId == jointGroup.sourceGroupId &&
        recordedGroupId == jointGroup.sourceGroupId &&
        recordedDepartmentId == jointGroup.departmentId;
  }

  static void assertSourceRecordContext({
    required WeeklyJointGroup jointGroup,
    required String weekId,
    required String groupId,
    required String recordedGroupId,
    required String recordedDepartmentId,
  }) {
    if (!canWriteRecord(
      jointGroup: jointGroup,
      weekId: weekId,
      groupId: groupId,
      recordedGroupId: recordedGroupId,
      recordedDepartmentId: recordedDepartmentId,
      isMaster: true,
      isApprovedAdmin: false,
      isActingGroupLeader: false,
      isSourceGroupLeader: false,
    )) {
      throw const FormatException('합조 기록은 대상 조의 주차·부서 소유를 유지해야 합니다.');
    }
  }
}
