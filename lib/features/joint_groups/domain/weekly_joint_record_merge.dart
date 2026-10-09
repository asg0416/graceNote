import '../../../core/utils/prayer_entry_draft_state.dart';
import 'weekly_joint_group.dart';

/// Records are already scoped to a single joint agreement by the gateway.
/// Match canonical people; an explicit conflicting membership fails closed.
List<WeeklyJointRosterMember> mergeWeeklyJointRecords({
  required List<WeeklyJointRosterMember> roster,
  required List<JointGroupJson> attendance,
  required List<JointGroupJson> prayers,
}) {
  Map<String, JointGroupJson> index(List<JointGroupJson> rows) {
    final result = <String, JointGroupJson>{};
    for (final row in rows) {
      final personId = row['person_id']?.toString();
      if (personId == null || personId.isEmpty) {
        throw const FormatException('합조 기록의 사람 정보가 없습니다.');
      }
      if (result.containsKey(personId)) {
        throw const FormatException('같은 사람의 합조 기록이 중복되었습니다.');
      }
      result[personId] = row;
    }
    return result;
  }

  final attendanceByPerson = index(attendance);
  final prayerByPerson = index(prayers);
  return roster.map((member) {
    final attendanceRow = attendanceByPerson[member.personId];
    final prayer = prayerByPerson[member.personId];
    for (final row in [attendanceRow, prayer]) {
      final membership = row?['membership_id']?.toString();
      if (membership != null && membership != member.membershipId) {
        throw const FormatException('합조 기록의 소속 정보가 명단과 다릅니다.');
      }
    }
    final status = attendanceRow?['status']?.toString();
    return member.copyWith(
      attendanceStatus: jointAttendanceStatuses.contains(status)
          ? status
          : member.attendanceStatus,
      prayerContent: prayer == null
          ? member.prayerContent
          : resolveEditablePrayerContent(prayer),
    );
  }).toList(growable: false);
}
