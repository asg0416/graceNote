typedef JointGroupJson = Map<String, dynamic>;

const jointAttendanceStatuses = <String>{
  'present',
  'absent',
  'late',
  'excused',
};

const jointPrayerStatuses = <String>{'draft', 'published'};

String _requiredJointString(JointGroupJson json, String key) {
  final value = json[key]?.toString().trim();
  if (value == null || value.isEmpty) {
    throw FormatException('합조 응답에 $key 값이 없습니다.');
  }
  return value;
}

String? _optionalJointString(JointGroupJson json, String key) {
  final value = json[key]?.toString().trim();
  return value == null || value.isEmpty ? null : value;
}

DateTime? _optionalJointDateTime(JointGroupJson json, String key) {
  final raw = json[key]?.toString();
  return raw == null ? null : DateTime.tryParse(raw);
}

/// One explicit cross-group agreement for one service week.
class WeeklyJointGroup {
  const WeeklyJointGroup({
    required this.id,
    required this.churchId,
    required this.departmentId,
    required this.weekId,
    required this.actingGroupId,
    required this.sourceGroupId,
    this.createdBy,
    this.createdAt,
  });

  final String id;
  final String churchId;
  final String departmentId;
  final String weekId;
  final String actingGroupId;
  final String sourceGroupId;
  final String? createdBy;
  final DateTime? createdAt;

  factory WeeklyJointGroup.fromJson(JointGroupJson json) {
    return WeeklyJointGroup(
      id: _requiredJointString(json, 'id'),
      churchId: _requiredJointString(json, 'church_id'),
      departmentId: _requiredJointString(json, 'department_id'),
      weekId: _requiredJointString(json, 'week_id'),
      actingGroupId: _requiredJointString(json, 'acting_group_id'),
      sourceGroupId: _requiredJointString(json, 'source_group_id'),
      createdBy: _optionalJointString(json, 'created_by'),
      createdAt: _optionalJointDateTime(json, 'created_at'),
    );
  }

  JointGroupJson toJson() => {
        'id': id,
        'church_id': churchId,
        'department_id': departmentId,
        'week_id': weekId,
        'acting_group_id': actingGroupId,
        'source_group_id': sourceGroupId,
        if (createdBy != null) 'created_by': createdBy,
        if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
      };
}

/// A source-group membership returned by the week-scoped roster RPC.
class WeeklyJointRosterMember {
  const WeeklyJointRosterMember({
    required this.personId,
    required this.membershipId,
    required this.directoryMemberId,
    required this.displayName,
    this.profileId,
    this.role = 'member',
    this.attendanceStatus = 'absent',
    this.prayerContent = '',
  });

  final String personId;
  final String membershipId;
  final String? directoryMemberId;
  final String displayName;
  final String? profileId;
  final String role;
  final String attendanceStatus;
  final String prayerContent;

  factory WeeklyJointRosterMember.fromJson(JointGroupJson json) {
    return WeeklyJointRosterMember(
      personId: _requiredJointString(json, 'person_id'),
      membershipId: _requiredJointString(json, 'membership_id'),
      directoryMemberId: _optionalJointString(json, 'directory_member_id'),
      displayName: _optionalJointString(json, 'display_name') ?? '이름 없음',
      profileId: _optionalJointString(json, 'profile_id'),
      role: _optionalJointString(json, 'role') ?? 'member',
      attendanceStatus:
          _optionalJointString(json, 'attendance_status') ?? 'absent',
      prayerContent: json['prayer_content']?.toString() ?? '',
    );
  }

  WeeklyJointRosterMember copyWith({
    String? attendanceStatus,
    String? prayerContent,
  }) {
    return WeeklyJointRosterMember(
      personId: personId,
      membershipId: membershipId,
      directoryMemberId: directoryMemberId,
      displayName: displayName,
      profileId: profileId,
      role: role,
      attendanceStatus: attendanceStatus ?? this.attendanceStatus,
      prayerContent: prayerContent ?? this.prayerContent,
    );
  }

  JointGroupJson toAttendancePayload(WeeklyJointGroup jointGroup) => {
        'directory_member_id': directoryMemberId,
        'person_id': personId,
        'membership_id': membershipId,
        'status': attendanceStatus,
        // These values are redundant transport hints. The SQL RPC ignores
        // caller-supplied context and binds every row to the source group.
        'week_id': jointGroup.weekId,
        'group_id': jointGroup.sourceGroupId,
        'recorded_group_id': jointGroup.sourceGroupId,
        'recorded_department_id': jointGroup.departmentId,
        'weekly_joint_group_id': jointGroup.id,
      };

  JointGroupJson toPrayerPayload(
    WeeklyJointGroup jointGroup, {
    String status = 'published',
  }) =>
      {
        'directory_member_id': directoryMemberId,
        'person_id': personId,
        'membership_id': membershipId,
        'content': prayerContent.trim(),
        'status': status,
        // Keep the source-group ownership contract visible to callers that
        // log or test the transport, while the RPC remains the final authority.
        'week_id': jointGroup.weekId,
        'group_id': jointGroup.sourceGroupId,
        'recorded_group_id': jointGroup.sourceGroupId,
        'recorded_department_id': jointGroup.departmentId,
        'weekly_joint_group_id': jointGroup.id,
      };
}

/// Client-side draft for the atomic weekly joint recording RPC.
class WeeklyJointGroupRecordDraft {
  const WeeklyJointGroupRecordDraft({
    required this.jointGroup,
    required this.members,
    this.prayerStatus = 'published',
  });

  final WeeklyJointGroup jointGroup;
  final List<WeeklyJointRosterMember> members;
  final String prayerStatus;

  List<JointGroupJson> get attendancePayloads => [
        for (final member in members) member.toAttendancePayload(jointGroup),
      ];

  List<JointGroupJson> get prayerPayloads => [
        for (final member in members)
          if (member.prayerContent.trim().isNotEmpty)
            member.toPrayerPayload(jointGroup, status: prayerStatus),
      ];

  JointGroupJson toRpcParams() {
    validate();
    return {
      'p_joint_group_id': jointGroup.id,
      'p_attendance': attendancePayloads,
      'p_prayers': prayerPayloads,
    };
  }

  void validate() {
    if (jointGroup.id.isEmpty ||
        jointGroup.churchId.isEmpty ||
        jointGroup.departmentId.isEmpty ||
        jointGroup.weekId.isEmpty ||
        jointGroup.actingGroupId.isEmpty ||
        jointGroup.sourceGroupId.isEmpty) {
      throw const FormatException('합조 범위 식별자가 비어 있습니다.');
    }
    if (jointGroup.actingGroupId == jointGroup.sourceGroupId) {
      throw const FormatException('합조에는 서로 다른 두 조가 필요합니다.');
    }
    if (members.isEmpty) {
      throw const FormatException('합조 기록에는 대상 조의 명단이 필요합니다.');
    }
    if (!jointPrayerStatuses.contains(prayerStatus)) {
      throw FormatException('지원하지 않는 기도 상태입니다: $prayerStatus');
    }

    final personIds = <String>{};
    final membershipIds = <String>{};
    final directoryIds = <String>{};
    for (final member in members) {
      if (member.personId.isEmpty || member.membershipId.isEmpty) {
        throw const FormatException('합조 명단의 사람·소속 ID가 필요합니다.');
      }
      if (!personIds.add(member.personId) ||
          !membershipIds.add(member.membershipId) ||
          (member.directoryMemberId != null &&
              !directoryIds.add(member.directoryMemberId!))) {
        throw const FormatException('합조 명단에 중복된 사람 또는 소속이 있습니다.');
      }
      if (!jointAttendanceStatuses.contains(member.attendanceStatus)) {
        throw FormatException('지원하지 않는 출석 상태입니다: ${member.attendanceStatus}');
      }
    }
  }
}

class WeeklyJointGroupSaveResult {
  const WeeklyJointGroupSaveResult({
    required this.jointGroupId,
    required this.attendanceCount,
    required this.prayerCount,
  });

  final String jointGroupId;
  final int attendanceCount;
  final int prayerCount;

  factory WeeklyJointGroupSaveResult.fromJson(JointGroupJson json) {
    return WeeklyJointGroupSaveResult(
      jointGroupId: _requiredJointString(json, 'joint_group_id'),
      attendanceCount: _asInt(json['attendance_count']),
      prayerCount: _asInt(json['prayer_count']),
    );
  }
}

int _asInt(dynamic value) {
  if (value is int) return value;
  return int.tryParse(value?.toString() ?? '') ?? 0;
}
