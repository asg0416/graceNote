import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group_policy.dart';

void main() {
  const joint = WeeklyJointGroup(
    id: 'joint-1',
    churchId: 'church-1',
    departmentId: 'department-1',
    weekId: 'week-1',
    actingGroupId: 'group-a',
    sourceGroupId: 'group-b',
  );

  test('person 전용 조원 여러 명은 옛 명부 ID 없이 해석하고 저장한다', () {
    final members = [
      for (var i = 0; i < 2; i++)
        WeeklyJointRosterMember.fromJson({
          'person_id': 'person-$i',
          'membership_id': 'membership-$i',
          'directory_member_id': null,
          'display_name': '가상조원$i',
        }).copyWith(attendanceStatus: 'present', prayerContent: '가상 기도')
    ];
    final payload =
        WeeklyJointGroupRecordDraft(jointGroup: joint, members: members)
            .toRpcParams();
    expect((payload['p_attendance'] as List).length, 2);
    expect((payload['p_prayers'] as List).first['directory_member_id'], isNull);
    expect((payload['p_prayers'] as List).first['person_id'], 'person-0');
  });

  test('서비스 주차는 일요일부터 토요일까지다', () {
    expect(
      WeeklyJointGroupPolicy.isSameServiceWeek(
        DateTime(2026, 9, 6),
        DateTime(2026, 9, 12, 23, 59),
      ),
      isTrue,
    );
    expect(
      WeeklyJointGroupPolicy.isSameServiceWeek(
        DateTime(2026, 9, 6),
        DateTime(2026, 9, 13),
      ),
      isFalse,
    );
  });

  test('scope validation rejects same group and different service week', () {
    expect(
      WeeklyJointGroupPolicy.validateScope(
        churchId: 'church-1',
        departmentId: 'department-1',
        weekId: 'week-1',
        actingGroupId: 'group-a',
        sourceGroupId: 'group-a',
      ),
      isNotNull,
    );
    expect(
      WeeklyJointGroupPolicy.validateScope(
        churchId: 'church-1',
        departmentId: 'department-1',
        weekId: 'week-1',
        actingGroupId: 'group-a',
        sourceGroupId: 'group-b',
        selectedDate: DateTime(2026, 9, 13),
        weekStart: DateTime(2026, 9, 6),
      ),
      contains('주차'),
    );
  });

  test('only an acting leader, admin, or master may create agreement', () {
    expect(
      WeeklyJointGroupPolicy.canAct(
        isMaster: false,
        isApprovedAdmin: false,
        isActingGroupLeader: true,
      ),
      isTrue,
    );
    expect(
      WeeklyJointGroupPolicy.canAct(
        isMaster: false,
        isApprovedAdmin: false,
        isActingGroupLeader: false,
      ),
      isFalse,
    );
  });

  test('draft payload keeps every historical ownership field on B', () {
    const draft = WeeklyJointGroupRecordDraft(
      jointGroup: joint,
      members: [
        WeeklyJointRosterMember(
          personId: 'person-b-1',
          membershipId: 'membership-b-1',
          directoryMemberId: 'directory-b-1',
          displayName: 'B 성도',
          attendanceStatus: 'present',
          prayerContent: '가족을 위해 기도합니다.',
        ),
      ],
    );

    final attendance = draft.attendancePayloads.single;
    final prayer = draft.prayerPayloads.single;
    expect(attendance['group_id'], 'group-b');
    expect(attendance['recorded_group_id'], 'group-b');
    expect(attendance['recorded_department_id'], 'department-1');
    expect(attendance['membership_id'], 'membership-b-1');
    expect(prayer['group_id'], 'group-b');
    expect(prayer['recorded_group_id'], 'group-b');
    expect(prayer['weekly_joint_group_id'], 'joint-1');
    expect(prayer['status'], 'published');
  });

  test('duplicate source identities are rejected before transport', () {
    const draft = WeeklyJointGroupRecordDraft(
      jointGroup: joint,
      members: [
        WeeklyJointRosterMember(
          personId: 'person-b-1',
          membershipId: 'membership-b-1',
          directoryMemberId: 'directory-b-1',
          displayName: 'B 성도 1',
        ),
        WeeklyJointRosterMember(
          personId: 'person-b-1',
          membershipId: 'membership-b-2',
          directoryMemberId: 'directory-b-2',
          displayName: 'B 성도 2',
        ),
      ],
    );

    expect(draft.validate, throwsA(isA<FormatException>()));
  });

  test('write access requires the B context and either leader', () {
    expect(
      WeeklyJointGroupPolicy.canWriteRecord(
        jointGroup: joint,
        weekId: 'week-1',
        groupId: 'group-b',
        recordedGroupId: 'group-b',
        recordedDepartmentId: 'department-1',
        isMaster: false,
        isApprovedAdmin: false,
        isActingGroupLeader: true,
        isSourceGroupLeader: false,
      ),
      isTrue,
    );
    expect(
      WeeklyJointGroupPolicy.canWriteRecord(
        jointGroup: joint,
        weekId: 'week-2',
        groupId: 'group-b',
        recordedGroupId: 'group-b',
        recordedDepartmentId: 'department-1',
        isMaster: false,
        isApprovedAdmin: false,
        isActingGroupLeader: true,
        isSourceGroupLeader: false,
      ),
      isFalse,
    );
    expect(
      WeeklyJointGroupPolicy.canWriteRecord(
        jointGroup: joint,
        weekId: 'week-1',
        groupId: 'group-a',
        recordedGroupId: 'group-a',
        recordedDepartmentId: 'department-1',
        isMaster: false,
        isApprovedAdmin: false,
        isActingGroupLeader: true,
        isSourceGroupLeader: false,
      ),
      isFalse,
    );
  });
}
