import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_record_merge.dart';

void main() {
  const roster = [
    WeeklyJointRosterMember(
        personId: 'person-a',
        membershipId: 'membership-a',
        directoryMemberId: null,
        displayName: '가상하늘'),
    WeeklyJointRosterMember(
        personId: 'person-b',
        membershipId: 'membership-b',
        directoryMemberId: null,
        displayName: '가상바다'),
  ];
  test(
      'person-only records restore attendance and latest editable prayer to the correct card',
      () {
    final result = mergeWeeklyJointRecords(roster: roster, attendance: [
      {
        'person_id': 'person-a',
        'membership_id': 'membership-a',
        'directory_member_id': null,
        'status': 'present'
      },
    ], prayers: [
      {
        'person_id': 'person-a',
        'membership_id': 'membership-a',
        'directory_member_id': null,
        'content': '원래 조장의 수정',
        'status': 'published',
        'draft_content': '저장된 초안'
      },
    ]);
    expect(result.first.attendanceStatus, 'present');
    expect(result.first.prayerContent, '저장된 초안');
    expect(result.last.attendanceStatus, 'absent');
    expect(result.last.prayerContent, isEmpty);
  });
  test('conflicting membership cannot populate another season', () {
    expect(
        () => mergeWeeklyJointRecords(roster: roster, attendance: [
              {
                'person_id': 'person-a',
                'membership_id': 'other-season',
                'status': 'present'
              },
            ], prayers: []),
        throwsFormatException);
  });
  test('duplicate person records fail visibly instead of overwriting silently',
      () {
    expect(
        () => mergeWeeklyJointRecords(roster: roster, attendance: [
              {'person_id': 'person-a', 'status': 'present'},
              {'person_id': 'person-a', 'status': 'absent'},
            ], prayers: []),
        throwsFormatException);
  });
}
