import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:grace_note/core/utils/prayer_entry_public_projection.dart';

import '../domain/weekly_joint_group.dart';

class WeeklyJointGroupRecordSet {
  const WeeklyJointGroupRecordSet({
    required this.attendance,
    required this.prayers,
  });

  final List<JointGroupJson> attendance;
  final List<JointGroupJson> prayers;
}

/// Supabase boundary for the joint-week candidate contract.
///
/// Existing attendance/prayer repositories intentionally remain untouched.
/// The SQL RPC is the authority for source-group ownership, membership identity, and the
/// church/department/week scope; this class only validates transport shape.
class WeeklyJointGroupGateway {
  const WeeklyJointGroupGateway(this._client);

  final SupabaseClient _client;

  /// Returns the one agreement that [groupId] participates in this week.
  /// Both group leaders may read the agreement, but the screen presents the
  /// delegated editor only to the acting group.
  Future<WeeklyJointGroup?> findForGroupWeek({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String groupId,
  }) async {
    _requireId(churchId, 'churchId');
    _requireId(departmentId, 'departmentId');
    _requireId(weekId, 'weekId');
    _requireId(groupId, 'groupId');

    final response = await _client
        .from('weekly_joint_groups')
        .select()
        .eq('church_id', churchId)
        .eq('department_id', departmentId)
        .eq('week_id', weekId)
        .or('acting_group_id.eq.$groupId,source_group_id.eq.$groupId')
        .limit(2);
    final rows = _rows(response);
    if (rows.length > 1) {
      throw const FormatException(
        '선택한 조의 주차 합조가 여러 건이라 기록을 한 번에 표시할 수 없습니다.',
      );
    }
    if (rows.isEmpty) return null;
    return WeeklyJointGroup.fromJson(rows.single);
  }

  /// Lists same church/department groups that are active during the selected
  /// service week. The create RPC rechecks this scope server-side.
  Future<List<JointGroupJson>> loadSourceGroupOptions({
    required String churchId,
    required String departmentId,
    required String actingGroupId,
    required DateTime weekDate,
  }) async {
    _requireId(churchId, 'churchId');
    _requireId(departmentId, 'departmentId');
    _requireId(actingGroupId, 'actingGroupId');

    final response = await _client
        .from('groups')
        .select(
            'id, name, church_id, department_id, is_active, active_from, ended_at')
        .eq('church_id', churchId)
        .eq('department_id', departmentId)
        .eq('is_active', true)
        .order('name');

    final weekStart = DateTime(weekDate.year, weekDate.month, weekDate.day);
    final weekEnd = weekStart.add(const Duration(days: 7));
    return _rows(response)
        .where((row) => row['id']?.toString() != actingGroupId)
        .where((row) => _isActiveForWeek(row, weekStart, weekEnd))
        .toList(growable: false);
  }

  Future<String?> loadGroupName(String groupId) async {
    _requireId(groupId, 'groupId');
    final response = await _client
        .from('groups')
        .select('name')
        .eq('id', groupId)
        .maybeSingle();
    if (response == null) return null;
    return response['name']?.toString();
  }

  Future<WeeklyJointGroup> create({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String actingGroupId,
    required String sourceGroupId,
  }) async {
    _requireId(churchId, 'churchId');
    _requireId(departmentId, 'departmentId');
    _requireId(weekId, 'weekId');
    _requireId(actingGroupId, 'actingGroupId');
    _requireId(sourceGroupId, 'sourceGroupId');
    if (actingGroupId == sourceGroupId) {
      throw const FormatException('합조에는 서로 다른 두 조가 필요합니다.');
    }

    final response = await _client.rpc(
      'create_weekly_joint_group',
      params: {
        'p_church_id': churchId,
        'p_department_id': departmentId,
        'p_week_id': weekId,
        'p_acting_group_id': actingGroupId,
        'p_source_group_id': sourceGroupId,
      },
    );
    return WeeklyJointGroup.fromJson(_firstRow(response));
  }

  Future<List<WeeklyJointRosterMember>> loadRoster(
    String jointGroupId,
  ) async {
    _requireId(jointGroupId, 'jointGroupId');
    final response = await _client.rpc(
      'get_weekly_joint_group_roster',
      params: {'p_joint_group_id': jointGroupId},
    );
    return _rows(response)
        .map(WeeklyJointRosterMember.fromJson)
        .toList(growable: false);
  }

  Future<WeeklyJointGroupSaveResult> save(
    WeeklyJointGroupRecordDraft draft,
  ) async {
    final params = draft.toRpcParams();
    final response = await _client.rpc(
      'save_weekly_joint_group_records',
      params: params,
    );
    return WeeklyJointGroupSaveResult.fromJson(_firstRow(response));
  }

  /// Reads rows by immutable joint id. RLS decides whether the current acting
  /// or source group leader can access them.
  Future<WeeklyJointGroupRecordSet> loadRecords(
    String jointGroupId,
  ) async {
    _requireId(jointGroupId, 'jointGroupId');
    final responses = await Future.wait<List<JointGroupJson>>([
      _client
          .from('attendance')
          .select('*')
          .eq('weekly_joint_group_id', jointGroupId),
      _client
          .from('prayer_entries')
          .select(prayerEntryPublicSelectColumns)
          .eq('weekly_joint_group_id', jointGroupId),
    ]);
    final prayers = await mergePrayerPendingDrafts(_client, responses[1]);
    return WeeklyJointGroupRecordSet(
      attendance: responses[0],
      prayers: prayers,
    );
  }

  /// The update goes through ordinary table RLS. The candidate trigger keeps
  /// the existing source group/membership context attached to a joint row.
  Future<void> updateAttendance({
    required String recordId,
    required String status,
  }) async {
    _requireId(recordId, 'recordId');
    if (!jointAttendanceStatuses.contains(status)) {
      throw FormatException('지원하지 않는 출석 상태입니다: $status');
    }
    await _client
        .from('attendance')
        .update({'status': status}).eq('id', recordId);
  }

  Future<void> updatePrayer({
    required String recordId,
    required String content,
    required String status,
  }) async {
    _requireId(recordId, 'recordId');
    if (!jointPrayerStatuses.contains(status)) {
      throw FormatException('지원하지 않는 기도 상태입니다: $status');
    }
    if (content.trim().isEmpty) {
      throw const FormatException('기도 제목을 입력해 주세요.');
    }
    await _client.from('prayer_entries').update({
      'content': content.trim(),
      'status': status,
    }).eq('id', recordId);
  }
}

bool _isActiveForWeek(
  JointGroupJson row,
  DateTime weekStart,
  DateTime weekEnd,
) {
  DateTime? parse(dynamic value) {
    if (value == null) return null;
    final parsed = DateTime.tryParse(value.toString());
    if (parsed == null) return null;
    final local = parsed.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  final activeFrom = parse(row['active_from']);
  final endedAt = parse(row['ended_at']);
  if (activeFrom != null && !activeFrom.isBefore(weekEnd)) return false;
  if (endedAt != null && endedAt.isBefore(weekStart)) return false;
  return true;
}

void _requireId(String value, String name) {
  if (value.trim().isEmpty) {
    throw FormatException('$name 값이 필요합니다.');
  }
}

List<JointGroupJson> _rows(dynamic response) {
  if (response is! List) {
    throw const FormatException('합조 응답이 목록 형식이 아닙니다.');
  }
  return response
      .map((row) => Map<String, dynamic>.from(row as Map))
      .toList(growable: false);
}

JointGroupJson _firstRow(dynamic response) {
  if (response is Map) {
    return Map<String, dynamic>.from(response);
  }
  final rows = _rows(response);
  if (rows.isEmpty) {
    throw const FormatException('합조 응답이 비어 있습니다.');
  }
  return rows.first;
}
