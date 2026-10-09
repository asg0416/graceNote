import 'dart:convert';
import 'roster_account_links.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../error/exceptions.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/utils/attendance_summary.dart';
import 'package:grace_note/core/utils/group_record_submission_status.dart';
import 'package:grace_note/core/utils/prayer_entry_draft_state.dart';
import 'package:grace_note/core/utils/prayer_entry_public_projection.dart';
import 'package:grace_note/core/utils/record_completion_status.dart';
import 'package:grace_note/core/utils/service_week.dart';
import 'package:grace_note/core/services/push_notification_service.dart';
import 'package:flutter/foundation.dart';

class _SeasonPlanMembersResult {
  final bool applies;
  final List<Map<String, dynamic>> members;

  const _SeasonPlanMembersResult._({
    required this.applies,
    required this.members,
  });

  const _SeasonPlanMembersResult.notApplicable()
      : this._(applies: false, members: const []);

  const _SeasonPlanMembersResult.applied(List<Map<String, dynamic>> members)
      : this._(applies: true, members: members);
}

class _SeasonPlanGroupsResult {
  final bool applies;
  final List<Map<String, dynamic>> groups;

  const _SeasonPlanGroupsResult._({
    required this.applies,
    required this.groups,
  });

  const _SeasonPlanGroupsResult.notApplicable()
      : this._(applies: false, groups: const []);

  const _SeasonPlanGroupsResult.applied(List<Map<String, dynamic>> groups)
      : this._(applies: true, groups: groups);
}

class GraceNoteRepository {
  final SupabaseClient _supabase;
  final Future<void> Function() _removePushToken;

  GraceNoteRepository({
    SupabaseClient? client,
    @visibleForTesting Future<void> Function()? removePushToken,
  })  : _supabase = client ?? Supabase.instance.client,
        _removePushToken =
            removePushToken ?? PushNotificationService().removeToken;

  Future<DateTime?> _getWeekDate(String weekId) async {
    try {
      final week = await _supabase
          .from('weeks')
          .select('week_date')
          .eq('id', weekId)
          .maybeSingle();
      final rawDate = week?['week_date']?.toString();
      if (rawDate == null || rawDate.isEmpty) return null;
      return DateTime.tryParse(rawDate);
    } catch (e) {
      debugPrint('GraceNoteRepository: Failed to fetch week date: $e');
      return null;
    }
  }

  bool _groupWasInUseOnWeek(
    Map<String, dynamic> group,
    DateTime? weekDate,
  ) {
    if (weekDate == null) return group['is_active'] == true;

    final weekStart = serviceWeekStartUtc(weekDate);
    final weekEnd = weekStart.add(const Duration(days: 7));
    final activeFrom = parseServiceDate(group['active_from']) ??
        parseServiceDate(group['created_at']);
    final endedAt = parseServiceDate(group['ended_at']);

    if (activeFrom != null && !activeFrom.isBefore(weekEnd)) return false;
    if (endedAt != null && endedAt.isBefore(weekStart)) return false;
    return true;
  }

  bool _membershipWasInUseOnWeek(
    Map<String, dynamic> membership,
    DateTime? weekDate,
  ) {
    if (weekDate == null) return membership['status'] == 'active';

    final weekStart = serviceWeekStartUtc(weekDate);
    final weekEnd = weekStart.add(const Duration(days: 7));
    final group = membership['groups'] is Map<String, dynamic>
        ? membership['groups'] as Map<String, dynamic>
        : <String, dynamic>{};

    final startsAt = parseServiceDate(membership['starts_at']) ??
        parseServiceDate(group['active_from']);
    final endsAt = parseServiceDate(membership['ends_at']);
    final groupActiveFrom = parseServiceDate(group['active_from']);
    final groupEndedAt = parseServiceDate(group['ended_at']);

    if (startsAt != null && !startsAt.isBefore(weekEnd)) return false;
    if (groupActiveFrom != null && !groupActiveFrom.isBefore(weekEnd)) {
      return false;
    }
    if (endsAt != null && endsAt.isBefore(weekStart)) return false;
    if (groupEndedAt != null && groupEndedAt.isBefore(weekStart)) return false;
    return true;
  }

  List<Map<String, dynamic>> _groupsForWeekWithLastKnownFallback(
    List<Map<String, dynamic>> allGroups,
    DateTime? weekDate, {
    Set<String> recordGroupIds = const {},
  }) {
    final groupsForWeek = allGroups
        .where((group) =>
            _groupWasInUseOnWeek(group, weekDate) ||
            recordGroupIds.contains(group['id']?.toString()))
        .toList();

    if (groupsForWeek.isNotEmpty || weekDate == null) return groupsForWeek;

    final weekEnd = DateTime(weekDate.year, weekDate.month, weekDate.day)
        .add(const Duration(days: 1));
    DateTime? latestKnownBoundary;

    for (final group in allGroups) {
      final activeFrom =
          DateTime.tryParse(group['active_from']?.toString() ?? '') ??
              DateTime.tryParse(group['created_at']?.toString() ?? '');
      if (activeFrom != null && !activeFrom.isBefore(weekEnd)) continue;

      final endedAt = DateTime.tryParse(group['ended_at']?.toString() ?? '');
      final boundary = endedAt ?? activeFrom;
      if (boundary == null) continue;

      if (latestKnownBoundary == null ||
          boundary.isAfter(latestKnownBoundary)) {
        latestKnownBoundary = boundary;
      }
    }

    if (latestKnownBoundary == null) return groupsForWeek;

    return allGroups.where((group) {
      final activeFrom =
          DateTime.tryParse(group['active_from']?.toString() ?? '') ??
              DateTime.tryParse(group['created_at']?.toString() ?? '');
      if (activeFrom != null && !activeFrom.isBefore(weekEnd)) return false;

      final endedAt = DateTime.tryParse(group['ended_at']?.toString() ?? '');
      final boundary = endedAt ?? activeFrom;
      return boundary != null &&
          boundary.year == latestKnownBoundary!.year &&
          boundary.month == latestKnownBoundary.month &&
          boundary.day == latestKnownBoundary.day;
    }).toList();
  }

  Future<List<Map<String, dynamic>>> _overlayCurrentSeasonGroupPeriods(
    String departmentId,
    DateTime? weekDate,
    List<Map<String, dynamic>> allGroups,
  ) async {
    if (weekDate == null || departmentId.isEmpty || allGroups.isEmpty) {
      return allGroups;
    }

    try {
      final weekText = _snapToSundayStr(weekDate);

      final seasons = await _supabase
          .from('regrouping_seasons')
          .select('id')
          .eq('department_id', departmentId)
          .eq('status', 'applied')
          .lte('effective_week_date', weekText)
          .or('end_week_date.is.null,end_week_date.gte.$weekText')
          .order('effective_week_date', ascending: false)
          .limit(1);

      final seasonRows = List<Map<String, dynamic>>.from(seasons);
      if (seasonRows.isEmpty) return allGroups;

      final seasonId = seasonRows.first['id']?.toString();
      if (seasonId == null || seasonId.isEmpty) return allGroups;

      final planRows = await _supabase
          .from('regrouping_plan_groups')
          .select(
              'source_group_id, name, starts_week_date, ends_week_date, plan_status')
          .eq('season_id', seasonId);

      final planBySourceGroupId = {
        for (final row in List<Map<String, dynamic>>.from(planRows))
          if (row['source_group_id'] != null)
            row['source_group_id'].toString(): row,
      };
      final newPlanByName = {
        for (final row in List<Map<String, dynamic>>.from(planRows))
          if (row['source_group_id'] == null && row['name'] != null)
            row['name'].toString(): row,
      };

      if (planBySourceGroupId.isEmpty && newPlanByName.isEmpty) {
        return allGroups;
      }

      return allGroups.map((group) {
        final groupId = group['id']?.toString();
        final groupName = group['name']?.toString();
        final plan = groupId == null
            ? null
            : planBySourceGroupId[groupId] ??
                (groupName == null ? null : newPlanByName[groupName]);
        if (plan == null) return group;

        return {
          ...group,
          'active_from':
              plan['starts_week_date']?.toString() ?? group['active_from'],
          'ended_at': plan['ends_week_date']?.toString() ?? group['ended_at'],
          // Historical week filtering below uses active_from/ended_at. Keep
          // is_active as a current-state hint only so ended groups still appear
          // on weeks inside their corrected period.
          'is_active':
              plan['plan_status'] == 'ended' ? false : group['is_active'],
        };
      }).toList();
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: Failed to overlay season group periods: $e');
      return allGroups;
    }
  }

  Future<_SeasonPlanGroupsResult> _getSeasonPlanGroupsForWeek(
    String departmentId,
    DateTime? weekDate,
    List<Map<String, dynamic>> allGroups, {
    Set<String> recordGroupIds = const {},
  }) async {
    if (weekDate == null || departmentId.isEmpty) {
      return const _SeasonPlanGroupsResult.notApplicable();
    }

    try {
      final weekText = _snapToSundayStr(weekDate);
      final snappedWeekDate = DateTime.parse(weekText);

      final seasons = await _supabase
          .from('regrouping_seasons')
          .select('id')
          .eq('department_id', departmentId)
          .eq('status', 'applied')
          .lte('effective_week_date', weekText)
          .or('end_week_date.is.null,end_week_date.gte.$weekText')
          .order('effective_week_date', ascending: false)
          .limit(1);

      final seasonRows = List<Map<String, dynamic>>.from(seasons);
      if (seasonRows.isEmpty) {
        return const _SeasonPlanGroupsResult.notApplicable();
      }

      final seasonId = seasonRows.first['id']?.toString();
      if (seasonId == null || seasonId.isEmpty) {
        return const _SeasonPlanGroupsResult.notApplicable();
      }

      final planRowsResponse = await _supabase
          .from('regrouping_plan_groups')
          .select(
              'id, source_group_id, name, color_hex, is_new_member_group, climbing_threshold, starts_week_date, ends_week_date, plan_status, sort_order')
          .eq('season_id', seasonId)
          .order('sort_order')
          .order('name');

      final liveGroupById = {
        for (final group in allGroups)
          if (group['id'] != null) group['id'].toString(): group,
      };
      final planGroups = <Map<String, dynamic>>[];
      final includedGroupIds = <String>{};
      final plannedSourceGroupIds = <String>{};

      for (final row in List<Map<String, dynamic>>.from(planRowsResponse)) {
        final sourceGroupId = row['source_group_id']?.toString();
        if (sourceGroupId == null || sourceGroupId.isEmpty) {
          // 앱 출석/기도 기록은 아직 실제 groups.id를 기준으로 저장된다.
          // 적용 시즌에 source_group_id가 없는 조는 live 반영 전 초안 성격이므로
          // 앱의 주차별 조 목록에는 포함하지 않는다.
          continue;
        }
        plannedSourceGroupIds.add(sourceGroupId);

        final planGroupForWeek = _membershipWasInUseOnWeek({
          'starts_at': row['starts_week_date'],
          'ends_at': row['ends_week_date'],
          'groups': {
            'active_from': row['starts_week_date'],
            'ended_at': row['ends_week_date'],
          },
        }, snappedWeekDate);

        if (!planGroupForWeek && !recordGroupIds.contains(sourceGroupId)) {
          continue;
        }

        final liveGroup = liveGroupById[sourceGroupId] ?? <String, dynamic>{};
        includedGroupIds.add(sourceGroupId);
        planGroups.add({
          ...liveGroup,
          'id': sourceGroupId,
          'name': row['name'] ?? liveGroup['name'],
          'color_hex': row['color_hex'] ?? liveGroup['color_hex'],
          'is_new_member_group':
              row['is_new_member_group'] ?? liveGroup['is_new_member_group'],
          'climbing_threshold':
              row['climbing_threshold'] ?? liveGroup['climbing_threshold'],
          'is_active': row['plan_status'] == 'ended' ? false : true,
          'active_from': row['starts_week_date'] ?? liveGroup['active_from'],
          'ended_at': row['ends_week_date'] ?? liveGroup['ended_at'],
          'season_plan_group_id': row['id'],
          'season_plan_source': 'regrouping_plan_groups',
        });
      }

      for (final recordGroupId in recordGroupIds) {
        if (includedGroupIds.contains(recordGroupId)) continue;
        final recordGroup = liveGroupById[recordGroupId];
        if (recordGroup != null) {
          includedGroupIds.add(recordGroupId);
          planGroups.add(recordGroup);
        }
      }

      // A live group can be created or restored after the current season was
      // applied. Keep it visible for its real active period until the next
      // season sync adds a source_group_id plan row. This matches the personal
      // membership path, which already reads the canonical live membership.
      for (final liveGroup in allGroups) {
        final groupId = liveGroup['id']?.toString();
        if (groupId == null ||
            groupId.isEmpty ||
            includedGroupIds.contains(groupId) ||
            plannedSourceGroupIds.contains(groupId) ||
            !_groupWasInUseOnWeek(liveGroup, weekDate)) {
          continue;
        }
        includedGroupIds.add(groupId);
        planGroups.add(liveGroup);
      }

      return _SeasonPlanGroupsResult.applied(planGroups);
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: season plan group list read failed, using live groups fallback: $e');
      return const _SeasonPlanGroupsResult.notApplicable();
    }
  }

  Future<Set<String>?> _getSeasonPlanTargetPersonKeysForWeek(
    String departmentId,
    DateTime? weekDate,
  ) async {
    if (weekDate == null || departmentId.isEmpty) return null;

    try {
      final weekText = _snapToSundayStr(weekDate);
      final snappedWeekDate = DateTime.parse(weekText);

      final seasons = await _supabase
          .from('regrouping_seasons')
          .select('id')
          .eq('department_id', departmentId)
          .eq('status', 'applied')
          .lte('effective_week_date', weekText)
          .or('end_week_date.is.null,end_week_date.gte.$weekText')
          .order('effective_week_date', ascending: false)
          .limit(1);

      final seasonRows = List<Map<String, dynamic>>.from(seasons);
      if (seasonRows.isEmpty) return null;

      final seasonId = seasonRows.first['id']?.toString();
      if (seasonId == null || seasonId.isEmpty) return null;

      final planGroupsResponse = await _supabase
          .from('regrouping_plan_groups')
          .select('id, starts_week_date, ends_week_date, plan_status')
          .eq('season_id', seasonId);

      final activePlanGroupIds = List<Map<String, dynamic>>.from(
        planGroupsResponse,
      )
          .where((row) => _membershipWasInUseOnWeek({
                'starts_at': row['starts_week_date'],
                'ends_at': row['ends_week_date'],
                'groups': {
                  'active_from': row['starts_week_date'],
                  'ended_at': row['ends_week_date'],
                },
              }, snappedWeekDate))
          .map((row) => row['id']?.toString())
          .whereType<String>()
          .toList();

      if (activePlanGroupIds.isEmpty) return <String>{};

      final assignmentsResponse = await _supabase
          .from('regrouping_plan_assignments')
          .select(
              'person_id, source_member_directory_id, starts_week_date, ends_week_date, plan_group_id')
          .eq('season_id', seasonId)
          .inFilter('plan_group_id', activePlanGroupIds);

      final keys = <String>{};
      for (final assignment
          in List<Map<String, dynamic>>.from(assignmentsResponse)) {
        final activeOnWeek = _membershipWasInUseOnWeek({
          'starts_at': assignment['starts_week_date'],
          'ends_at': assignment['ends_week_date'],
          'groups': {
            'active_from': weekText,
            'ended_at': null,
          },
        }, snappedWeekDate);
        if (!activeOnWeek) continue;

        final key = attendancePersonKey({
          'person_id': assignment['person_id'],
          'id': assignment['source_member_directory_id'],
        });
        if (key != null) keys.add(key);
      }

      return keys;
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: season plan target summary failed, using legacy fallback: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> getRegroupingSeasonForWeek(
    String departmentId,
    DateTime weekDate,
  ) async {
    if (departmentId.isEmpty) return null;

    try {
      final weekText = _snapToSundayStr(weekDate);
      final seasons = await _supabase
          .from('regrouping_seasons')
          .select('id, title, effective_week_date, end_week_date, status')
          .eq('department_id', departmentId)
          .eq('status', 'applied')
          .lte('effective_week_date', weekText)
          .or('end_week_date.is.null,end_week_date.gte.$weekText')
          .order('effective_week_date', ascending: false)
          .limit(1);

      final rows = List<Map<String, dynamic>>.from(seasons);
      return rows.isEmpty ? null : rows.first;
    } catch (e) {
      debugPrint('GraceNoteRepository: Failed to read regrouping season: $e');
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> _enrichPrayerRowsWithPhase2MemberInfo(
      List<Map<String, dynamic>> rows) async {
    String? normalizeId(dynamic value) {
      final normalized = value?.toString().trim();
      return normalized == null || normalized.isEmpty ? null : normalized;
    }

    final membershipIds = rows
        .map((row) => normalizeId(row['membership_id']))
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final directoryIds = rows
        .where((row) => normalizeId(row['membership_id']) == null)
        .map((row) => normalizeId(row['directory_member_id']))
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final personIds = rows
        .where((row) =>
            normalizeId(row['membership_id']) == null &&
            normalizeId(row['directory_member_id']) == null)
        .map((row) => normalizeId(row['person_id']))
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final recordedGroupIds = rows
        .map((row) =>
            normalizeId(row['recorded_group_id']) ??
            normalizeId(row['group_id']))
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();

    if (directoryIds.isEmpty &&
        personIds.isEmpty &&
        membershipIds.isEmpty &&
        recordedGroupIds.isEmpty) {
      return rows;
    }

    try {
      // The view is one row per canonical membership. Query it by each
      // already-known identity instead of loading a department-wide result.
      // This keeps a legacy directory id opaque and prevents selecting a
      // person's unrelated historical department as the display context.
      const canonicalSelect =
          'membership_id, legacy_member_directory_id, person_id, '
          'church_id, department_id, department_name, group_id, group_name, '
          'profile_id, display_name, full_name, role, role_in_group, status, '
          'membership_state, is_active, starts_at, ends_at, family_name, '
          'spouse_name, children_info, notes, birth_date, '
          'wedding_anniversary, avatar_url';

      Future<List<Map<String, dynamic>>> readCanonicalRows(
          String column, List<String> ids) async {
        if (ids.isEmpty) return const <Map<String, dynamic>>[];
        final response = await _supabase
            .from('person_department_directory_read')
            .select(canonicalSelect)
            .inFilter(column, ids);
        return List<Map<String, dynamic>>.from(response);
      }

      // The group labels and identity rows are independent network reads.
      final lookups = <Future<List<Map<String, dynamic>>>>[
        readCanonicalRows('membership_id', membershipIds),
        readCanonicalRows('legacy_member_directory_id', directoryIds),
        readCanonicalRows('person_id', personIds),
        recordedGroupIds.isEmpty
            ? Future.value(const <Map<String, dynamic>>[])
            : _supabase
                .from('groups')
                .select('id, name, color_hex')
                .inFilter('id', recordedGroupIds)
                .then((rows) => List<Map<String, dynamic>>.from(rows)),
      ];
      final results = await Future.wait(lookups);
      final canonicalRows = <Map<String, dynamic>>[];
      for (final result in results.take(3)) {
        canonicalRows.addAll(result);
      }
      final groupById = <String, Map<String, dynamic>>{
        for (final group in results[3])
          if (group['id'] != null) group['id'].toString(): group,
      };

      // The same row can be returned by more than one identity lookup.
      final canonicalByKey = <String, Map<String, dynamic>>{};
      for (final canonical in canonicalRows) {
        final key = canonical['membership_id']?.toString() ??
            '${canonical['person_id']}:${canonical['department_id']}:'
                '${canonical['group_id']}:${canonical['starts_at']}';
        canonicalByKey[key] = canonical;
      }

      final canonicalByMembershipId = <String, List<Map<String, dynamic>>>{};
      final canonicalByDirectoryId = <String, List<Map<String, dynamic>>>{};
      final canonicalByPersonId = <String, List<Map<String, dynamic>>>{};
      for (final canonical in canonicalByKey.values) {
        void addToIndex(
            Map<String, List<Map<String, dynamic>>> index, dynamic value) {
          final key = value?.toString();
          if (key == null || key.isEmpty) return;
          (index[key] ??= <Map<String, dynamic>>[]).add(canonical);
        }

        addToIndex(canonicalByMembershipId, canonical['membership_id']);
        addToIndex(
            canonicalByDirectoryId, canonical['legacy_member_directory_id']);
        addToIndex(canonicalByPersonId, canonical['person_id']);
      }

      ({Map<String, dynamic> row, bool uniqueContext})? canonicalForRow(
          Map<String, dynamic> row) {
        final membershipId = normalizeId(row['membership_id']);
        final directoryId = normalizeId(row['directory_member_id']);
        final personId = normalizeId(row['person_id']);
        final departmentId = normalizeId(row['recorded_department_id']);
        final groupId = normalizeId(row['recorded_group_id']) ??
            normalizeId(row['group_id']);

        // An explicit membership snapshot is authoritative. Do not replace
        // it with another period when RLS hides the requested membership.
        var candidates = membershipId == null
            ? <Map<String, dynamic>>[]
            : List<Map<String, dynamic>>.from(
                canonicalByMembershipId[membershipId] ?? const []);
        if (membershipId == null) {
          candidates = directoryId != null
              ? List<Map<String, dynamic>>.from(
                  canonicalByDirectoryId[directoryId] ?? const [])
              : personId != null
                  ? List<Map<String, dynamic>>.from(
                      canonicalByPersonId[personId] ?? const [])
                  : <Map<String, dynamic>>[];
        }

        if (personId != null) {
          candidates = candidates
              .where(
                  (candidate) => candidate['person_id']?.toString() == personId)
              .toList();
        }
        if (departmentId != null) {
          candidates = candidates
              .where((candidate) =>
                  candidate['department_id']?.toString() == departmentId)
              .toList();
        }
        if (groupId != null) {
          candidates = candidates
              .where(
                  (candidate) => candidate['group_id']?.toString() == groupId)
              .toList();
        }
        if (candidates.isEmpty) return null;

        // Periods sharing one legacy id are allowed. A record without a
        // membership snapshot may use their canonical identity for the name,
        // but only a uniquely matching context can supply role/detail fields.
        candidates.sort((a, b) {
          final aStarts = DateTime.tryParse(a['starts_at']?.toString() ?? '');
          final bStarts = DateTime.tryParse(b['starts_at']?.toString() ?? '');
          if (aStarts == null && bStarts == null) return 0;
          if (aStarts == null) return 1;
          if (bStarts == null) return -1;
          return bStarts.compareTo(aStarts);
        });
        return (
          row: candidates.first,
          uniqueContext: membershipId != null || candidates.length == 1,
        );
      }

      return rows.map((row) {
        final directoryId = normalizeId(row['directory_member_id']);
        final recordedGroupId = normalizeId(row['recorded_group_id']) ??
            normalizeId(row['group_id']);
        final recordedGroup =
            recordedGroupId == null ? null : groupById[recordedGroupId];

        final canonicalMatch = canonicalForRow(row);
        final canonical = canonicalMatch?.row;
        final canonicalDepartmentId = canonical?['department_id']?.toString();
        final recordedDepartmentId = normalizeId(row['recorded_department_id']);
        final canonicalGroupId = canonical?['group_id']?.toString();
        final canonicalContextMatches = canonicalMatch != null &&
            (row['membership_id']?.toString() ==
                    canonical!['membership_id']?.toString() ||
                (canonicalMatch.uniqueContext &&
                    ((recordedDepartmentId != null &&
                            canonicalDepartmentId == recordedDepartmentId &&
                            (recordedGroupId == null ||
                                canonicalGroupId == recordedGroupId)) ||
                        (recordedDepartmentId == null &&
                            recordedGroupId != null &&
                            canonicalGroupId == recordedGroupId))));
        final detailsMatch = canonical != null &&
            recordedDepartmentId != null &&
            canonicalDepartmentId == recordedDepartmentId;
        final hasMemberIdentity = directoryId != null ||
            normalizeId(row['person_id']) != null ||
            normalizeId(row['membership_id']) != null ||
            canonical != null;

        if (!hasMemberIdentity) {
          return {
            ...row,
            if (recordedGroup?['name'] != null)
              'recorded_group_name': recordedGroup!['name'],
            if (recordedGroup?['color_hex'] != null)
              'recorded_group_color_hex': recordedGroup!['color_hex'],
          };
        }

        // Do not carry family fields from an old embedded alias. If the
        // canonical detail row is hidden by RLS, the fields remain empty.
        final enrichedMemberDirectory = <String, dynamic>{
          if (directoryId != null) 'id': directoryId,
          if (row['person_id'] != null) 'person_id': row['person_id'],
          if (row['membership_id'] != null)
            'membership_id': row['membership_id'],
          if (canonical?['person_id'] != null)
            'person_id': canonical!['person_id'],
          if (canonical?['profile_id'] != null)
            'profile_id': canonical!['profile_id'],
          if (canonical?['display_name'] != null)
            'display_name': canonical!['display_name'],
          if (canonical?['display_name'] != null)
            'full_name': canonical!['display_name'],
          if (canonical?['birth_date'] != null)
            'birth_date': canonical!['birth_date'],
          if (canonical?['wedding_anniversary'] != null)
            'wedding_anniversary': canonical!['wedding_anniversary'],
          if (canonical?['avatar_url'] != null)
            'avatar_url': canonical!['avatar_url'],
          if (detailsMatch) ...{
            'family_name': canonical['family_name'],
            'spouse_name': canonical['spouse_name'],
            'children_info': canonical['children_info'],
            'notes': canonical['notes'],
          },
          if (canonicalContextMatches && canonical['group_name'] != null)
            'group_name': canonical['group_name'],
          if (canonicalContextMatches && canonical['role_in_group'] != null)
            'role_in_group': canonical['role_in_group'],
          if (canonicalContextMatches && canonical['status'] != null)
            'membership_status': canonical['status'],
          if (recordedGroup?['name'] != null)
            'recorded_group_name': recordedGroup!['name'],
          if (recordedGroup?['color_hex'] != null)
            'recorded_group_color_hex': recordedGroup!['color_hex'],
          'phase2_member_source': 'person_department_directory_read',
        };

        if (enrichedMemberDirectory.isEmpty && recordedGroup == null) {
          return row;
        }

        return {
          ...row,
          if (recordedGroup?['name'] != null)
            'recorded_group_name': recordedGroup!['name'],
          if (recordedGroup?['color_hex'] != null)
            'recorded_group_color_hex': recordedGroup!['color_hex'],
          'member_directory': enrichedMemberDirectory,
          // Some older app screens read the alias `member` instead of
          // `member_directory`; keep both display aliases in sync.
          'member': enrichedMemberDirectory,
        };
      }).toList();
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: Phase 2 prayer member enrichment failed: $e');
      return rows;
    }
  }

  // 특정 날짜의 Week ID 조회 또는 생성
  // 특정 날짜의 Week ID 조회 또는 생성
  Future<String?> getOrCreateWeek(String churchId, DateTime weekDate,
      {bool createIfMissing = true}) async {
    if (churchId.isEmpty) return null;
    // Snap to the preceding Sunday
    final sunday = weekDate.subtract(Duration(days: weekDate.weekday % 7));
    final dateStr = sunday.toIso8601String().split('T')[0];

    final existing = await _supabase
        .from('weeks')
        .select('id, is_active')
        .eq('church_id', churchId)
        .eq('week_date', dateStr)
        .maybeSingle();

    if (existing != null) {
      if (existing['is_active'] == false && createIfMissing) {
        await _supabase
            .from('weeks')
            .update({'is_active': true}).eq('id', existing['id']);
      }
      return existing['id'];
    }
    if (!createIfMissing) return null;

    try {
      // [FIX] RLS 권한 문제 해결을 위해 RPC 함수 사용 (Security Definer)
      final res = await _supabase.rpc('ensure_week_exists', params: {
        'p_church_id': churchId,
        'p_week_date': dateStr,
      });
      return res as String;
    } catch (e) {
      debugPrint('GraceNoteRepository: Error in getOrCreateWeek: $e');
      return null;
    }
  }

  Future<Map<String, Map<String, dynamic>>>
      _resolvePhase3SnapshotsForDirectoryMembers({
    required Set<String> directoryMemberIds,
    required Set<String> groupIds,
  }) async {
    final result = <String, Map<String, dynamic>>{};
    final ids = directoryMemberIds.where((id) => id.isNotEmpty).toList();
    final groups = groupIds.where((id) => id.isNotEmpty).toList();
    if (ids.isEmpty || groups.isEmpty) return result;

    try {
      final membershipResponse = await _supabase
          .from('memberships')
          .select(
              'id, person_id, group_id, department_id, status, legacy_member_directory_id, updated_at')
          .inFilter('legacy_member_directory_id', ids)
          .inFilter('group_id', groups)
          .order('updated_at', ascending: false);

      final membershipRows =
          List<Map<String, dynamic>>.from(membershipResponse);
      for (final row in membershipRows) {
        final groupId = row['group_id']?.toString();
        final directoryId = row['legacy_member_directory_id']?.toString();
        if (groupId == null || directoryId == null) continue;

        final key = '$groupId:$directoryId';
        final existing = result[key];
        if (existing != null && existing['status'] == 'active') continue;
        if (existing != null && row['status'] != 'active') continue;

        result[key] = {
          'person_id': row['person_id'],
          'membership_id': row['id'],
          'recorded_group_id': row['group_id'] ?? groupId,
          if (row['department_id'] != null)
            'recorded_department_id': row['department_id'],
          'status': row['status'],
        };
      }

      final missingDirectoryIds = ids
          .where((directoryId) => !groups
              .any((groupId) => result.containsKey('$groupId:$directoryId')))
          .toList();
      if (missingDirectoryIds.isEmpty) return result;

      final canonicalRows =
          await _readCanonicalRowsForLegacyOrMembershipIds(missingDirectoryIds);
      final rowsByDirectoryAndGroup = <String, List<Map<String, dynamic>>>{};
      for (final row in canonicalRows) {
        final groupId = row['group_id']?.toString();
        if (groupId == null || groupId.isEmpty) continue;
        for (final directoryId in {
          row['legacy_member_directory_id']?.toString(),
          row['membership_id']?.toString(),
        }) {
          if (directoryId != null && directoryId.isNotEmpty) {
            (rowsByDirectoryAndGroup['$groupId:$directoryId'] ??=
                    <Map<String, dynamic>>[])
                .add(row);
          }
        }
      }

      final groupResponse = await _supabase
          .from('groups')
          .select('id, department_id')
          .inFilter('id', groups);
      final departmentByGroupId = {
        for (final row in List<Map<String, dynamic>>.from(groupResponse))
          if (row['id'] != null) row['id'].toString(): row['department_id']
      };

      for (final directoryId in missingDirectoryIds) {
        for (final groupId in groups) {
          final key = '$groupId:$directoryId';
          final selected = _selectCanonicalDirectoryRow(
            rowsByDirectoryAndGroup[key] ?? const <Map<String, dynamic>>[],
            groupId: groupId,
          );
          result.putIfAbsent(
              key,
              () => {
                    if (selected?['person_id'] != null)
                      'person_id': selected!['person_id'],
                    if (selected?['membership_id'] != null)
                      'membership_id': selected!['membership_id'],
                    'recorded_group_id': groupId,
                    if (selected?['department_id'] != null)
                      'recorded_department_id': selected!['department_id']
                    else if (departmentByGroupId[groupId] != null)
                      'recorded_department_id': departmentByGroupId[groupId],
                  });
        }
      }
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: Phase 3 bulk snapshot lookup failed: $e');
    }

    return result;
  }

  Future<List<Map<String, dynamic>>> _buildPhase3PrayerPayloads(
    List<PrayerEntryModel> prayerList, {
    Map<String, Map<String, dynamic>>? preloadedSnapshots,
  }) async {
    final payloads = <Map<String, dynamic>>[];
    final snapshots = preloadedSnapshots ??
        await _resolvePhase3SnapshotsForDirectoryMembers(
          directoryMemberIds:
              prayerList.map((prayer) => prayer.directoryMemberId).toSet(),
          groupIds: prayerList.map((prayer) => prayer.groupId).toSet(),
        );

    for (final prayer in prayerList) {
      final payload = prayer.toJson();
      final cacheKey = '${prayer.groupId}:${prayer.directoryMemberId}';
      final snapshot = snapshots[cacheKey];

      if (snapshot != null) {
        payload.addAll({
          if (payload['person_id'] == null && snapshot['person_id'] != null)
            'person_id': snapshot['person_id'],
          if (payload['membership_id'] == null &&
              snapshot['membership_id'] != null)
            'membership_id': snapshot['membership_id'],
          if (payload['recorded_group_id'] == null &&
              snapshot['recorded_group_id'] != null)
            'recorded_group_id': snapshot['recorded_group_id'],
          if (payload['recorded_department_id'] == null &&
              snapshot['recorded_department_id'] != null)
            'recorded_department_id': snapshot['recorded_department_id'],
        });
      }

      payloads.add(payload);
    }

    return payloads;
  }

  Future<List<Map<String, dynamic>>> _buildPhase3AttendancePayloads(
    List<AttendanceModel> attendanceList, {
    Map<String, Map<String, dynamic>>? preloadedSnapshots,
  }) async {
    final payloads = <Map<String, dynamic>>[];
    final attendanceWithGroup = attendanceList
        .where((attendance) =>
            attendance.groupId != null && attendance.groupId!.isNotEmpty)
        .toList();
    final snapshots = preloadedSnapshots ??
        await _resolvePhase3SnapshotsForDirectoryMembers(
          directoryMemberIds: attendanceWithGroup
              .map((attendance) => attendance.directoryMemberId)
              .toSet(),
          groupIds: attendanceWithGroup
              .map((attendance) => attendance.groupId!)
              .toSet(),
        );

    for (final attendance in attendanceList) {
      final payload = attendance.toJson();
      final groupId = attendance.groupId;

      if (groupId == null || groupId.isEmpty) {
        payloads.add(payload);
        continue;
      }

      final cacheKey = '$groupId:${attendance.directoryMemberId}';
      final snapshot = snapshots[cacheKey];

      if (snapshot != null) {
        payload.addAll({
          if (payload['person_id'] == null && snapshot['person_id'] != null)
            'person_id': snapshot['person_id'],
          if (payload['membership_id'] == null &&
              snapshot['membership_id'] != null)
            'membership_id': snapshot['membership_id'],
          if (payload['recorded_group_id'] == null &&
              snapshot['recorded_group_id'] != null)
            'recorded_group_id': snapshot['recorded_group_id'],
          if (payload['recorded_department_id'] == null &&
              snapshot['recorded_department_id'] != null)
            'recorded_department_id': snapshot['recorded_department_id'],
        });
      }

      payloads.add(payload);
    }

    return payloads;
  }

  String _recordIdentityKey(Map<String, dynamic> payload) {
    return '${payload['week_id']}:${payload['person_id']}:${payload['recorded_group_id']}';
  }

  void _assertRecordIdentity(
    Map<String, dynamic> payload, {
    required String recordType,
    required int index,
  }) {
    final weekId = payload['week_id']?.toString().trim();
    final personId = payload['person_id']?.toString().trim();
    final recordedGroupId = payload['recorded_group_id']?.toString().trim();
    if (weekId == null ||
        weekId.isEmpty ||
        personId == null ||
        personId.isEmpty ||
        recordedGroupId == null ||
        recordedGroupId.isEmpty) {
      throw StateError('$recordType ${index + 1}번째 기록을 저장할 수 없습니다: '
          'week_id, person_id, recorded_group_id가 확정되지 않았습니다.');
    }
  }

  void _assertRecordIdentities(
    List<Map<String, dynamic>> payloads, {
    required String recordType,
  }) {
    for (var index = 0; index < payloads.length; index++) {
      _assertRecordIdentity(
        payloads[index],
        recordType: recordType,
        index: index,
      );
    }
  }

  Future<void> saveAttendanceAndPrayers({
    required List<AttendanceModel> attendanceList,
    required List<PrayerEntryModel> prayerList,
  }) async {
    final snapshotDirectoryIds = <String>{};
    final snapshotGroupIds = <String>{};

    for (final attendance in attendanceList) {
      final groupId = attendance.groupId;
      if (groupId == null || groupId.isEmpty) continue;
      snapshotDirectoryIds.add(attendance.directoryMemberId);
      snapshotGroupIds.add(groupId);
    }

    for (final prayer in prayerList) {
      if (prayer.groupId.isEmpty) continue;
      snapshotDirectoryIds.add(prayer.directoryMemberId);
      snapshotGroupIds.add(prayer.groupId);
    }

    final snapshots = await _resolvePhase3SnapshotsForDirectoryMembers(
      directoryMemberIds: snapshotDirectoryIds,
      groupIds: snapshotGroupIds,
    );

    // Build and validate every record before the first write. The directory id
    // is a display/link field; it must never be guessed as the record person.
    final attendancePayloads = attendanceList.isEmpty
        ? <Map<String, dynamic>>[]
        : await _buildPhase3AttendancePayloads(
            attendanceList,
            preloadedSnapshots: snapshots,
          );
    final prayerPayloads = prayerList.isEmpty
        ? <Map<String, dynamic>>[]
        : await _buildPhase3PrayerPayloads(
            prayerList,
            preloadedSnapshots: snapshots,
          );
    _assertRecordIdentities(attendancePayloads, recordType: '출석');
    _assertRecordIdentities(prayerPayloads, recordType: '기도');

    // 1. Attendance Upsert (person + recorded group scoped for multi-membership weeks)
    if (attendancePayloads.isNotEmpty) {
      await _supabase.from('attendance').upsert(
            attendancePayloads,
            onConflict: 'week_id,person_id,recorded_group_id',
          );
    }

    // 2. Prayer Entries Upsert (person + recorded group scoped)
    if (prayerPayloads.isNotEmpty) {
      final existingRowsByKey = <String, Map<String, dynamic>>{};
      final weekIds = prayerPayloads
          .map((payload) => payload['week_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      final personIds = prayerPayloads
          .map((payload) => payload['person_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      final recordedGroupIds = prayerPayloads
          .map((payload) => payload['recorded_group_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();

      if (weekIds.isNotEmpty &&
          personIds.isNotEmpty &&
          recordedGroupIds.isNotEmpty) {
        final existingRows = await _supabase
            .from('prayer_entries')
            .select(prayerEntryPublicSelectColumns)
            .inFilter('week_id', weekIds)
            .inFilter('person_id', personIds)
            .inFilter('recorded_group_id', recordedGroupIds);
        for (final row in List<Map<String, dynamic>>.from(existingRows)) {
          final key = _recordIdentityKey(row);
          existingRowsByKey[key] = row;
        }
      }

      final upsertPayloads = <Map<String, dynamic>>[];
      final draftUpdates = <Map<String, dynamic>>[];
      final now = DateTime.now().toUtc().toIso8601String();

      for (final payload in prayerPayloads) {
        final key = _recordIdentityKey(payload);
        final existing = existingRowsByKey[key];
        final requestedStatus = payload['status']?.toString() ?? 'draft';

        if (shouldWriteDraftBesidePublished(
          requestedStatus: requestedStatus,
          existingStatus: existing?['status']?.toString(),
        )) {
          draftUpdates.add({
            'id': existing!['id'],
            'draft_content': payload['content'],
            'draft_updated_at': now,
          });
          continue;
        }

        final nextPayload = Map<String, dynamic>.from(payload);
        // Draft columns are editor-only. Autosave beside an existing
        // published row is handled above; every upsert stays on the public
        // record path and lets the publication trigger clear stale drafts.
        nextPayload.remove('draft_content');
        nextPayload.remove('draft_updated_at');
        upsertPayloads.add(nextPayload);
      }

      if (upsertPayloads.isNotEmpty) {
        await _supabase.from('prayer_entries').upsert(
              upsertPayloads,
              onConflict: 'week_id,person_id,recorded_group_id',
            );
      }

      for (final draftUpdate in draftUpdates) {
        final id = draftUpdate.remove('id');
        await _supabase.from('prayer_entries').update(draftUpdate).eq('id', id);
      }
    }
  }

  Future<void> markGroupWeekRecordSubmitted({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String groupId,
    required String kind,
    String source = 'app',
  }) async {
    if (churchId.isEmpty ||
        departmentId.isEmpty ||
        weekId.isEmpty ||
        groupId.isEmpty) {
      return;
    }

    final submittedAt = DateTime.now().toUtc().toIso8601String();
    final userId = _supabase.auth.currentUser?.id;
    final payload = <String, dynamic>{
      'church_id': churchId,
      'department_id': departmentId,
      'week_id': weekId,
      'group_id': groupId,
    };

    if (kind == 'attendance') {
      payload.addAll({
        'attendance_submitted_at': submittedAt,
        'attendance_submitted_by': userId,
        'attendance_source': source,
        'attendance_submission_kind': 'records',
      });
    } else if (kind == 'prayer') {
      payload.addAll({
        'prayer_submitted_at': submittedAt,
        'prayer_submitted_by': userId,
        'prayer_source': source,
        'prayer_submission_kind': 'records',
      });
    } else {
      throw ArgumentError.value(kind, 'kind', 'Unsupported record kind');
    }

    await _supabase.from('group_week_record_submissions').upsert(
          payload,
          onConflict: 'week_id,group_id',
        );
  }

  Future<Map<String, dynamic>?> markNewMemberGroupNoMeeting({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String groupId,
    String reason = '새가족 모임 없음',
  }) async {
    if (churchId.isEmpty ||
        departmentId.isEmpty ||
        weekId.isEmpty ||
        groupId.isEmpty) {
      return null;
    }

    final response = await _supabase.rpc(
      'mark_new_member_group_no_meeting',
      params: {
        'p_church_id': churchId,
        'p_department_id': departmentId,
        'p_week_id': weekId,
        'p_group_id': groupId,
        'p_reason': reason,
      },
    );

    final rows = response is List
        ? List<Map<String, dynamic>>.from(response)
        : <Map<String, dynamic>>[];
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, dynamic>?> cancelNewMemberGroupNoMeeting({
    required String churchId,
    required String departmentId,
    required String weekId,
    required String groupId,
  }) async {
    if (churchId.isEmpty ||
        departmentId.isEmpty ||
        weekId.isEmpty ||
        groupId.isEmpty) {
      return null;
    }

    final response = await _supabase.rpc(
      'cancel_new_member_group_no_meeting',
      params: {
        'p_church_id': churchId,
        'p_department_id': departmentId,
        'p_week_id': weekId,
        'p_group_id': groupId,
      },
    );

    final rows = response is List
        ? List<Map<String, dynamic>>.from(response)
        : <Map<String, dynamic>>[];
    return rows.isEmpty ? null : rows.first;
  }

  Future<Map<String, dynamic>> getWeeklyData(
    String groupId,
    String weekId, {
    bool includeDrafts = false,
    List<Map<String, dynamic>>? preloadedMembers,
  }) async {
    // The record screen has already loaded this week's roster. Avoid another
    // week lookup and roster request when that snapshot is supplied.
    final members = preloadedMembers ??
        await getGroupMembers(groupId, weekDate: await _getWeekDate(weekId));

    // 2. 출석 및 기도제목 데이터 별도 조회
    // Attendance: No Join (Safest)
    final attendanceTask = _supabase
        .from('attendance')
        .select()
        .eq('week_id', weekId)
        .eq('group_id', groupId);

    // Prayers: No Join (Safest)
    // 원래 Main 브랜치에서는 여기서 조인을 안 했음. 앱 내에서 별도로 매핑하거나 필요한 정보가 없었을 수 있음.
    // 하지만 UI에서 이름을 보여줘야 하므로, 여기서는 나중에 수동 매핑을 시도할 것임.
    var prayersQuery = _supabase
        .from('prayer_entries')
        .select(prayerEntryPublicSelectColumns)
        .eq('week_id', weekId)
        .or('group_id.eq.$groupId,recorded_group_id.eq.$groupId');
    if (!includeDrafts) {
      prayersQuery = prayersQuery.eq('status', 'published');
    }
    final prayersTask = prayersQuery.order('created_at', ascending: true);
    final submissionTask = () async {
      try {
        final submissionRows = await _supabase
            .from('group_week_record_submissions')
            .select(
                'attendance_submitted_at, attendance_submission_kind, prayer_submitted_at, prayer_submission_kind, submission_note')
            .eq('week_id', weekId)
            .eq('group_id', groupId)
            .limit(1);
        final rows = List<Map<String, dynamic>>.from(submissionRows);
        return rows.isEmpty ? null : rows.first;
      } catch (e) {
        debugPrint(
            'GraceNoteRepository: group week submission lookup failed: $e');
        return null;
      }
    }();

    final results = await Future.wait([attendanceTask, prayersTask]);
    final attendanceList = List<Map<String, dynamic>>.from(results[0]);
    var prayersList = List<Map<String, dynamic>>.from(results[1]);
    if (includeDrafts) {
      prayersList = await mergePrayerPendingDrafts(_supabase, prayersList);
    }

    // 3. 데이터 병합 (Attendance)
    final List<Map<String, dynamic>> attendanceWithInfo = [];

    // [FIX] 조장 화면에서도 미제출 시 빈 배열을 반환해야 "출석 등록하기" 버튼 노출 로직이 동작함
    if (attendanceList.isNotEmpty) {
      for (final att in attendanceList) {
        final dirId = att['directory_member_id'];

        // 1순위: 현재 멤버 리스트
        Map<String, dynamic>? memberInfo =
            members.cast<Map<String, dynamic>?>().firstWhere(
                  (m) => m?['id'] == dirId,
                  orElse: () => null,
                );

        attendanceWithInfo.add(<String, dynamic>{
          ...att,
          'member_directory':
              memberInfo ?? {'full_name': '이동/비활성 성도', 'id': dirId},
        });
      }
    }

    // 4. 데이터 병합 (Prayers)
    // Prayer 객체에도 member_directory 정보를 넣어줘야 UI에서 이름을 표시함
    final List<Map<String, dynamic>> prayersWithInfo = [];
    for (final prayer in prayersList) {
      final dirId = prayer['directory_member_id'];
      Map<String, dynamic>? memberInfo =
          members.cast<Map<String, dynamic>?>().firstWhere(
                (m) => m?['id'] == dirId,
                orElse: () => null,
              );
      prayersWithInfo.add({
        ...prayer,
        'member_directory': memberInfo ?? {'full_name': '알 수 없음', 'id': dirId},
      });
    }

    final combinedRows = <Map<String, dynamic>>[
      ...attendanceWithInfo,
      ...prayersWithInfo,
    ];
    final enrichedRows =
        await _enrichPrayerRowsWithPhase2MemberInfo(combinedRows);

    final submission = await submissionTask;

    return {
      'attendance': enrichedRows.take(attendanceWithInfo.length).toList(),
      'prayers': enrichedRows.skip(attendanceWithInfo.length).toList(),
      'record_submission': submission,
    };
  }

  /// Reads only the published prayers and prayer submission used by the
  /// prayer-news group page. Attendance screens keep using [getWeeklyData],
  /// which also resolves the historical roster.
  Future<Map<String, dynamic>> getPrayerWeeklyFeed(
    String groupId,
    String weekId,
  ) async {
    if (groupId.isEmpty || weekId.isEmpty) {
      return {'prayers': [], 'record_submission': null};
    }

    final results = await Future.wait<dynamic>([
      _supabase
          .from('prayer_entries')
          .select(prayerEntryPublicSelectColumns)
          .eq('week_id', weekId)
          .eq('status', 'published')
          .or('group_id.eq.$groupId,recorded_group_id.eq.$groupId')
          .order('created_at', ascending: true),
      _supabase
          .from('group_week_record_submissions')
          .select(
              'prayer_submitted_at, prayer_submission_kind, submission_note')
          .eq('week_id', weekId)
          .eq('group_id', groupId)
          .limit(1),
    ]);

    final prayers = await _enrichPrayerRowsWithPhase2MemberInfo(
      List<Map<String, dynamic>>.from(results[0]),
    );
    final submissions = List<Map<String, dynamic>>.from(results[1]);
    return {
      'prayers': prayers,
      'record_submission': submissions.isEmpty ? null : submissions.first,
    };
  }

  /// Reads only attendance rows for a flow that already owns its roster.
  /// Record screens that need both attendance and prayers keep using
  /// [getWeeklyData].
  Future<List<Map<String, dynamic>>> getGroupAttendanceForWeek(
    String groupId,
    String weekId,
  ) async {
    if (groupId.isEmpty || weekId.isEmpty) return const [];
    final response = await _supabase
        .from('attendance')
        .select('id, week_id, group_id, directory_member_id, status')
        .eq('week_id', weekId)
        .eq('group_id', groupId);
    return List<Map<String, dynamic>>.from(response);
  }

  Future<Map<String, RecordCompletionStatus>>
      getGroupRecordCompletionStatusesInRange({
    required String groupId,
    required String churchId,
    required String departmentId,
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    if (groupId.isEmpty || churchId.isEmpty) return {};

    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    var cursor = DateTime(startDate.year, startDate.month, startDate.day)
        .subtract(Duration(days: startDate.weekday % 7));
    var end = DateTime(endDate.year, endDate.month, endDate.day)
        .subtract(Duration(days: endDate.weekday % 7));
    final todayWeek = todayDate.subtract(Duration(days: todayDate.weekday % 7));
    if (end.isAfter(todayWeek)) end = todayWeek;
    if (cursor.isAfter(end)) return {};

    final startStr = _snapToSundayStr(cursor);
    final endStr = _snapToSundayStr(end);

    final weeksResponse = await _supabase
        .from('weeks')
        .select('id, week_date')
        .eq('church_id', churchId)
        .eq('is_active', true)
        .gte('week_date', startStr)
        .lte('week_date', endStr);

    final weekIdByDate = <String, String>{};
    for (final week in List<Map<String, dynamic>>.from(weeksResponse)) {
      final weekDate = DateTime.tryParse(week['week_date']?.toString() ?? '');
      final weekId = week['id']?.toString();
      if (weekDate == null || weekId == null) continue;
      weekIdByDate[_snapToSundayStr(weekDate)] = weekId;
    }

    final weekIds = weekIdByDate.values.toList();
    final submittedAttendanceCountByWeekId = <String, int>{};
    final publishedPrayerCountByWeekId = <String, int>{};
    final noMeetingDates = <String>{};

    if (departmentId.isNotEmpty) {
      final noMeetingResponse = await _supabase
          .from('no_meeting_days')
          .select('week_date')
          .eq('department_id', departmentId)
          .gte('week_date', startStr)
          .lte('week_date', endStr);
      for (final row in List<Map<String, dynamic>>.from(noMeetingResponse)) {
        final weekDate = DateTime.tryParse(row['week_date']?.toString() ?? '');
        if (weekDate != null) {
          noMeetingDates.add(_snapToSundayStr(weekDate));
        }
      }
    }

    if (weekIds.isNotEmpty) {
      final submissionResponse = await _supabase
          .from('group_week_record_submissions')
          .select('week_id, attendance_submitted_at, prayer_submitted_at')
          .inFilter('week_id', weekIds)
          .eq('group_id', groupId);
      for (final row in List<Map<String, dynamic>>.from(submissionResponse)) {
        final weekId = row['week_id']?.toString();
        if (weekId == null) continue;
        final attendanceSubmittedAt =
            row['attendance_submitted_at']?.toString();
        if (attendanceSubmittedAt != null && attendanceSubmittedAt.isNotEmpty) {
          submittedAttendanceCountByWeekId[weekId] = 1;
        }
        final prayerSubmittedAt = row['prayer_submitted_at']?.toString();
        if (prayerSubmittedAt != null && prayerSubmittedAt.isNotEmpty) {
          publishedPrayerCountByWeekId[weekId] = 1;
        }
      }
    }

    final statuses = <String, RecordCompletionStatus>{};
    while (!cursor.isAfter(end)) {
      final dateKey = _snapToSundayStr(cursor);
      final weekId = weekIdByDate[dateKey];
      final status = resolveRecordCompletionStatus(
        isActiveWeek: true,
        isNoMeetingWeek: noMeetingDates.contains(dateKey),
        isFutureWeek: cursor.isAfter(todayDate),
        submittedAttendanceCount: weekId == null
            ? 0
            : (submittedAttendanceCountByWeekId[weekId] ?? 0),
        publishedPrayerCount:
            weekId == null ? 0 : (publishedPrayerCountByWeekId[weekId] ?? 0),
      );
      if (status != RecordCompletionStatus.normal) {
        statuses[dateKey] = status;
      }
      cursor = cursor.add(const Duration(days: 7));
    }
    return statuses;
  }

  // 부서 전체의 특정 주차 데이터 가져오기 (전체 탭용)
  Future<Map<String, dynamic>> getDepartmentWeeklyData(
      String departmentId, String weekId) async {
    if (departmentId.isEmpty || weekId.isEmpty) {
      return {'groups': [], 'prayers': []};
    }
    // Week metadata and the department's groups do not depend on each other.
    final initial = await Future.wait<dynamic>([
      _getWeekDate(weekId),
      _supabase
          .from('groups')
          .select(
              'id, name, color_hex, is_new_member_group, climbing_threshold, is_active, created_at, active_from, ended_at')
          .eq('department_id', departmentId),
    ]);
    final weekDate = initial[0] as DateTime?;
    final groupsResponse = initial[1];

    final allGroups = List<Map<String, dynamic>>.from(groupsResponse);
    final groupIds = allGroups.map((g) => g['id'] as String).toList();
    if (groupIds.isEmpty) return {'groups': [], 'prayers': []};

    // 2. 모든 조의 기도제목 조회
    final weekRows = await Future.wait<dynamic>([
      _supabase
          .from('prayer_entries')
          .select(prayerEntryPublicSelectColumns)
          .eq('status', 'published')
          .eq('week_id', weekId)
          .or(
            [
              'group_id.in.(${groupIds.join(',')})',
              'recorded_group_id.in.(${groupIds.join(',')})',
            ].join(','),
          )
          .order('created_at', ascending: true),
      _supabase
          .from('group_week_record_submissions')
          .select(
              'group_id, attendance_submitted_at, attendance_submission_kind, prayer_submitted_at, prayer_submission_kind, submission_note')
          .eq('week_id', weekId)
          .inFilter('group_id', groupIds),
    ]);
    final prayersResponse = weekRows[0];
    final submissionResponse = weekRows[1];

    final enrichedPrayers = await _enrichPrayerRowsWithPhase2MemberInfo(
        List<Map<String, dynamic>>.from(prayersResponse));
    // The previous embedded legacy join sorted by family_name/full_name. Keep
    // that display order after enriching from the canonical view, while
    // retaining the prayer row order for equal display keys.
    enrichedPrayers.sort((a, b) {
      final memberA = a['member_directory'] is Map
          ? Map<String, dynamic>.from(a['member_directory'] as Map)
          : const <String, dynamic>{};
      final memberB = b['member_directory'] is Map
          ? Map<String, dynamic>.from(b['member_directory'] as Map)
          : const <String, dynamic>{};
      final familyA = memberA['family_name']?.toString().trim() ?? '';
      final familyB = memberB['family_name']?.toString().trim() ?? '';
      if (familyA.isEmpty != familyB.isEmpty) {
        return familyA.isEmpty ? 1 : -1;
      }
      final familyCompare = familyA.compareTo(familyB);
      if (familyCompare != 0) return familyCompare;
      final nameA = memberA['full_name']?.toString().trim() ?? '';
      final nameB = memberB['full_name']?.toString().trim() ?? '';
      return nameA.compareTo(nameB);
    });
    final prayerGroupIds = enrichedPrayers
        .map((prayer) =>
            prayer['recorded_group_id']?.toString() ??
            prayer['group_id']?.toString())
        .whereType<String>()
        .toSet();
    final seasonPlanGroups = await _getSeasonPlanGroupsForWeek(
      departmentId,
      weekDate,
      allGroups,
      recordGroupIds: prayerGroupIds,
    );
    final groups = seasonPlanGroups.applies
        ? seasonPlanGroups.groups
        : _groupsForWeekWithLastKnownFallback(
            await _overlayCurrentSeasonGroupPeriods(
              departmentId,
              weekDate,
              allGroups,
            ),
            weekDate,
            recordGroupIds: prayerGroupIds,
          );

    final groupIdsForWeek = groups
        .map((group) => group['id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();
    final groupIdsForWeekSet = groupIdsForWeek.toSet();
    final submissionByGroupId = <String, Map<String, dynamic>>{};
    for (final row in List<Map<String, dynamic>>.from(submissionResponse)) {
      final groupId = row['group_id']?.toString();
      if (groupId != null && groupIdsForWeekSet.contains(groupId)) {
        submissionByGroupId[groupId] = row;
      }
    }

    final groupsWithSubmissionState = groups.map((group) {
      final groupId = group['id']?.toString();
      final submission = groupId == null ? null : submissionByGroupId[groupId];
      return {
        ...group,
        'attendance_submitted_at': submission?['attendance_submitted_at'],
        'attendance_submission_kind':
            submission?['attendance_submission_kind'] ?? 'records',
        'prayer_submitted_at': submission?['prayer_submitted_at'],
        'prayer_submission_kind':
            submission?['prayer_submission_kind'] ?? 'records',
        'submission_note': submission?['submission_note'],
      };
    }).toList();

    return {
      'groups': groupsWithSubmissionState,
      'prayers': enrichedPrayers,
    };
  }

  // 부서 목록 가져오기
  Future<List<DepartmentModel>> getDepartments(String churchId) async {
    final response = await _supabase
        .from('departments')
        .select()
        .eq('church_id', churchId)
        .eq('is_active', true);
    return (response as List).map((e) => DepartmentModel.fromJson(e)).toList();
  }

  // 특정 부서의 모든 조 가져오기
  Future<List<Map<String, dynamic>>> getGroupsInDepartment(
      String departmentId) async {
    final response = await _supabase
        .from('groups')
        .select(
            'id, name, color_hex, is_new_member_group, climbing_threshold, is_active')
        .eq('department_id', departmentId)
        .eq('is_active', true)
        .order('name');

    return List<Map<String, dynamic>>.from(response)
        .map((e) => {
              'id': e['id'],
              'name': e['name'],
              'color_hex': e['color_hex'],
              'is_active': e['is_active'],
              'is_new_member_group': e['is_new_member_group'] ?? false,
              'climbing_threshold':
                  e['climbing_threshold'], // [REFINED] Remove default value
            })
        .toList();
  }

  // The server binds this query to auth.uid(); callers cannot supply another person.
  Future<List<Map<String, dynamic>>> getOwnPrayerHistory() async {
    final rows =
        await _supabase.rpc('get_own_person_prayer_history', params: const {});
    return List<Map<String, dynamic>>.from(rows as List);
  }

  // Canonical roster reads keep the old flat aliases consumed by attendance
  // screens, while membership_id remains the authoritative identity.
  static const _canonicalRosterSelect =
      'membership_id, legacy_member_directory_id, person_id, '
      'church_id, department_id, department_name, group_id, group_name, '
      'profile_id, display_name, full_name, phone, normalized_phone, role, '
      'role_in_group, status, membership_state, is_current, is_dormant, '
      'is_ended, is_scheduled, is_active, starts_at, ends_at, joined_at, '
      'left_at, created_at, updated_at, detail_created_at, family_name, '
      'spouse_name, children_info, notes, birth_date, wedding_anniversary, '
      'avatar_url, is_linked';

  Future<List<Map<String, dynamic>>> _readCanonicalRosterRows({
    Iterable<String> membershipIds = const <String>[],
    Iterable<String> personIds = const <String>[],
    Iterable<String> legacyDirectoryIds = const <String>[],
  }) async {
    final canonicalMembershipIds = membershipIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
    final canonicalPersonIds = personIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
    final canonicalLegacyIds = legacyDirectoryIds
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();

    Future<List<Map<String, dynamic>>> readBy(
        String column, List<String> values) async {
      if (values.isEmpty) return const <Map<String, dynamic>>[];
      final response = await _supabase
          .from('person_department_directory_read')
          .select(_canonicalRosterSelect)
          .inFilter(column, values);
      return List<Map<String, dynamic>>.from(response);
    }

    final results = await Future.wait(
      <Future<List<Map<String, dynamic>>>>[
        readBy('membership_id', canonicalMembershipIds),
        readBy('person_id', canonicalPersonIds),
        readBy('legacy_member_directory_id', canonicalLegacyIds),
      ],
    );

    final unique = <String, Map<String, dynamic>>{};
    for (final result in results) {
      for (final row in result) {
        final membershipId = row['membership_id']?.toString().trim();
        final key = membershipId == null || membershipId.isEmpty
            ? '${row['person_id']}:${row['department_id']}:${row['group_id']}:${row['starts_at']}'
            : membershipId;
        unique[key] = row;
      }
    }
    return unique.values.toList();
  }

  Future<List<Map<String, dynamic>>> _readCanonicalRowsForLegacyOrMembershipIds(
      Iterable<String> ids) async {
    final requestedIds = ids
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList();
    if (requestedIds.isEmpty) return const <Map<String, dynamic>>[];

    final legacyRows = await _readCanonicalRosterRows(
      legacyDirectoryIds: requestedIds,
    );
    final foundLegacyIds = legacyRows
        .map((row) => row['legacy_member_directory_id']?.toString())
        .whereType<String>()
        .toSet();
    final membershipFallbackIds =
        requestedIds.where((id) => !foundLegacyIds.contains(id)).toList();
    final membershipRows = await _readCanonicalRosterRows(
      membershipIds: membershipFallbackIds,
    );

    final unique = <String, Map<String, dynamic>>{};
    for (final row in [...legacyRows, ...membershipRows]) {
      final membershipId = row['membership_id']?.toString();
      final key = membershipId == null || membershipId.isEmpty
          ? '${row['person_id']}:${row['department_id']}:${row['group_id']}:${row['starts_at']}'
          : membershipId;
      unique[key] = row;
    }
    return unique.values.toList();
  }

  Future<List<Map<String, dynamic>>> _readCanonicalRowsForLegacyOrMembershipId(
      String id) {
    return _readCanonicalRowsForLegacyOrMembershipIds([id]);
  }

  // A legacy directory id can have more than one membership across seasons.
  // Select only an unambiguous current row; never guess a person or group from
  // names, phone numbers, or an arbitrary historical row.
  Map<String, dynamic>? _selectCanonicalDirectoryRow(
    Iterable<Map<String, dynamic>> rows, {
    String? departmentId,
    String? groupId,
  }) {
    var candidates = rows.where((row) {
      if (departmentId != null &&
          row['department_id']?.toString() != departmentId) {
        return false;
      }
      if (groupId != null && row['group_id']?.toString() != groupId) {
        return false;
      }
      return true;
    }).toList();
    if (candidates.isEmpty) return null;

    final personIds = candidates
        .map((row) => row['person_id']?.toString().trim())
        .whereType<String>()
        .where((value) => value.isNotEmpty)
        .toSet();
    if (personIds.length != 1) return null;

    final current = candidates
        .where((row) => row['is_current'] == true)
        .toList(growable: false);
    if (current.length == 1) return current.single;

    final active = candidates
        .where((row) => row['is_active'] == true)
        .toList(growable: false);
    if (active.length == 1) return active.single;
    if (candidates.length == 1) return candidates.single;

    // Multiple rows for the same historical membership are safe to collapse
    // only when their department/group context is identical.
    final contexts = candidates
        .map((row) =>
            '${row['department_id']?.toString()}:${row['group_id']?.toString()}')
        .toSet();
    if (contexts.length != 1) return null;

    DateTime? startsAt(Map<String, dynamic> row) =>
        DateTime.tryParse(row['starts_at']?.toString() ?? '');
    candidates.sort((a, b) {
      final aDate = startsAt(a);
      final bDate = startsAt(b);
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    return candidates.first;
  }

  Map<String, dynamic> _canonicalRosterMember({
    required Map<String, dynamic> canonical,
    Map<String, dynamic>? membership,
    String? roleInGroup,
    dynamic membershipStartsAt,
    dynamic membershipEndsAt,
    required String source,
  }) {
    final membershipId =
        canonical['membership_id']?.toString() ?? membership?['id']?.toString();
    final legacyDirectoryId =
        canonical['legacy_member_directory_id']?.toString() ??
            membership?['legacy_member_directory_id']?.toString();
    final personId = canonical['person_id']?.toString() ??
        membership?['person_id']?.toString();
    final displayName = canonical['display_name'] ?? canonical['full_name'];
    final compatibilityId = legacyDirectoryId ?? membershipId ?? personId;

    return <String, dynamic>{
      ...canonical,
      // Existing Flutter screens use id as a row key. Keep the legacy id when
      // present, and use the canonical membership id only when it is absent.
      'id': compatibilityId,
      'legacy_member_directory_id': legacyDirectoryId,
      if (legacyDirectoryId != null) 'directory_member_id': legacyDirectoryId,
      if (personId != null) 'person_id': personId,
      if (displayName != null) ...{
        'display_name': displayName,
        'full_name': displayName,
      },
      'role_in_group':
          roleInGroup ?? canonical['role_in_group'] ?? canonical['role'],
      if (membershipId != null) 'membership_id': membershipId,
      'membership_starts_at':
          (membershipStartsAt ?? canonical['starts_at'])?.toString(),
      'membership_ends_at':
          (membershipEndsAt ?? canonical['ends_at'])?.toString(),
      'phase2_membership_source': source,
    };
  }

  void _sortCanonicalRosterRows(List<Map<String, dynamic>> rows) {
    String? value(Map<String, dynamic> row, String key) {
      final text = row[key]?.toString().trim();
      return text == null || text.isEmpty ? null : text;
    }

    rows.sort((a, b) {
      final familyA = value(a, 'family_name');
      final familyB = value(b, 'family_name');
      if (familyA == null && familyB != null) return 1;
      if (familyA != null && familyB == null) return -1;
      if (familyA != null && familyB != null) {
        final familyCompare = familyA.compareTo(familyB);
        if (familyCompare != 0) return familyCompare;
      }

      final nameA = value(a, 'full_name') ?? value(a, 'display_name') ?? '';
      final nameB = value(b, 'full_name') ?? value(b, 'display_name') ?? '';
      final nameCompare = nameA.compareTo(nameB);
      if (nameCompare != 0) return nameCompare;
      return (a['id']?.toString() ?? '').compareTo(b['id']?.toString() ?? '');
    });
  }

  // 특정 조의 멤버 목록 가져오기. 주차 지정 시 시즌 plan이 source of
  // truth이고, 화면 표시 정보는 canonical memberships/view에서만 읽는다.
  Future<List<Map<String, dynamic>>> getGroupMembers(String groupId,
      {DateTime? weekDate}) async {
    final groupResponse = await _supabase
        .from('groups')
        .select(
            'id, church_id, department_id, name, is_new_member_group, climbing_threshold, is_active, created_at, active_from, ended_at')
        .eq('id', groupId)
        .single();

    final groupName = groupResponse['name'];
    final churchId = groupResponse['church_id'];
    final departmentId = groupResponse['department_id'];
    final seasonReads = await Future.wait<dynamic>([
      _overlayCurrentSeasonGroupPeriods(
        departmentId,
        weekDate,
        [Map<String, dynamic>.from(groupResponse)],
      ),
      weekDate == null
          ? Future<_SeasonPlanMembersResult>.value(
              const _SeasonPlanMembersResult.notApplicable())
          : _getGroupMembersFromSeasonPlanAssignments(
              groupId,
              weekDate: weekDate,
              groupName: groupName?.toString(),
              churchId: churchId,
              departmentId: departmentId,
            ),
    ]);
    final seasonAwareGroup =
        (seasonReads[0] as List<Map<String, dynamic>>).first;
    final seasonPlanMembers = seasonReads[1] as _SeasonPlanMembersResult;
    final members = seasonPlanMembers.applies
        ? seasonPlanMembers.members
        : await _getGroupMembersFromMemberships(
            groupId,
            weekDate: weekDate,
            churchId: churchId,
            departmentId: departmentId,
            groupPeriodOverride: seasonAwareGroup,
          );
    if (members.isEmpty) return [];

    final personIds = members
        .map((member) => member['person_id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    final accounts = <Map<String, dynamic>>[];
    if (personIds.isNotEmpty) {
      final response = await _supabase
          .from('profiles')
          .select('*, families(name)')
          .inFilter('person_id', personIds);
      accounts.addAll(List<Map<String, dynamic>>.from(response));
    }
    return attachVerifiedRosterAccounts(members, accounts);
  }

  Future<_SeasonPlanMembersResult> _getGroupMembersFromSeasonPlanAssignments(
      String groupId,
      {required DateTime weekDate,
      String? groupName,
      String? churchId,
      String? departmentId}) async {
    if (departmentId == null || departmentId.isEmpty) {
      return const _SeasonPlanMembersResult.notApplicable();
    }

    try {
      final weekText = _snapToSundayStr(weekDate);
      final snappedWeekDate = DateTime.parse(weekText);

      final seasons = await _supabase
          .from('regrouping_seasons')
          .select('id')
          .eq('department_id', departmentId)
          .eq('status', 'applied')
          .lte('effective_week_date', weekText)
          .or('end_week_date.is.null,end_week_date.gte.$weekText')
          .order('effective_week_date', ascending: false)
          .limit(1);
      final seasonRows = List<Map<String, dynamic>>.from(seasons);
      if (seasonRows.isEmpty) {
        return const _SeasonPlanMembersResult.notApplicable();
      }

      final seasonId = seasonRows.first['id']?.toString();
      if (seasonId == null || seasonId.isEmpty) {
        return const _SeasonPlanMembersResult.notApplicable();
      }

      final planGroups = await _supabase
          .from('regrouping_plan_groups')
          .select(
              'id, source_group_id, name, starts_week_date, ends_week_date, plan_status')
          .eq('season_id', seasonId);
      final planGroupRows = List<Map<String, dynamic>>.from(planGroups);
      final planGroup = planGroupRows.firstWhere(
        (row) => row['source_group_id']?.toString() == groupId,
        orElse: () => groupName == null
            ? <String, dynamic>{}
            : planGroupRows.firstWhere(
                (row) =>
                    row['source_group_id'] == null &&
                    row['name']?.toString() == groupName,
                orElse: () => <String, dynamic>{},
              ),
      );
      if (planGroup.isEmpty) {
        return const _SeasonPlanMembersResult.notApplicable();
      }

      final planGroupId = planGroup['id']?.toString();
      if (planGroupId == null || planGroupId.isEmpty) {
        return const _SeasonPlanMembersResult.notApplicable();
      }

      final planGroupForWeek = _membershipWasInUseOnWeek({
        'starts_at': planGroup['starts_week_date'],
        'ends_at': planGroup['ends_week_date'],
        'groups': {
          'active_from': planGroup['starts_week_date'],
          'ended_at': planGroup['ends_week_date'],
        },
      }, snappedWeekDate);
      if (!planGroupForWeek) {
        return const _SeasonPlanMembersResult.applied([]);
      }

      final assignmentsResponse = await _supabase
          .from('regrouping_plan_assignments')
          .select(
              'id, person_id, source_member_directory_id, role_in_group, starts_week_date, ends_week_date')
          .eq('season_id', seasonId)
          .eq('plan_group_id', planGroupId)
          .lte('starts_week_date', weekText)
          .or('ends_week_date.is.null,ends_week_date.gte.$weekText')
          .order('role_in_group', ascending: true);
      final assignments = List<Map<String, dynamic>>.from(assignmentsResponse);
      if (assignments.isEmpty) {
        return const _SeasonPlanMembersResult.applied([]);
      }

      final assignmentPersonIds = assignments
          .map((row) => row['person_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      final assignmentLegacyIds = assignments
          .map((row) => row['source_member_directory_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      final canonicalRows = await _readCanonicalRosterRows(
        personIds: assignmentPersonIds,
        legacyDirectoryIds: assignmentLegacyIds,
      );
      final canonicalByPersonId = <String, List<Map<String, dynamic>>>{};
      final canonicalByLegacyId = <String, List<Map<String, dynamic>>>{};
      for (final row in canonicalRows) {
        final personId = row['person_id']?.toString();
        if (personId != null && personId.isNotEmpty) {
          (canonicalByPersonId[personId] ??= <Map<String, dynamic>>[]).add(row);
        }
        final legacyId = row['legacy_member_directory_id']?.toString();
        if (legacyId != null && legacyId.isNotEmpty) {
          (canonicalByLegacyId[legacyId] ??= <Map<String, dynamic>>[]).add(row);
        }
      }

      Map<String, dynamic>? canonicalForAssignment(
          Map<String, dynamic> assignment) {
        final sourceLegacyId =
            assignment['source_member_directory_id']?.toString();
        final personId = assignment['person_id']?.toString();
        var candidates = sourceLegacyId == null
            ? <Map<String, dynamic>>[]
            : List<Map<String, dynamic>>.from(
                canonicalByLegacyId[sourceLegacyId] ?? const []);
        if (candidates.isEmpty && personId != null && personId.isNotEmpty) {
          candidates = List<Map<String, dynamic>>.from(
              canonicalByPersonId[personId] ?? const []);
        }
        candidates = candidates.where((row) {
          final rowChurchId = row['church_id']?.toString();
          final rowDepartmentId = row['department_id']?.toString();
          final rowGroupId = row['group_id']?.toString();
          return (churchId == null || rowChurchId == churchId) &&
              rowDepartmentId == departmentId &&
              rowGroupId == groupId;
        }).toList();
        if (candidates.isEmpty &&
            sourceLegacyId != null &&
            personId != null &&
            personId.isNotEmpty) {
          candidates = List<Map<String, dynamic>>.from(
              canonicalByPersonId[personId] ?? const [])
            ..removeWhere((row) {
              return (churchId != null &&
                      row['church_id']?.toString() != churchId) ||
                  row['department_id']?.toString() != departmentId ||
                  row['group_id']?.toString() != groupId;
            });
        }
        if (candidates.isEmpty) return null;

        candidates.sort((a, b) {
          bool inPlanWeek(Map<String, dynamic> row) {
            return _membershipWasInUseOnWeek({
              'status': row['status'] ?? 'active',
              'starts_at': row['starts_at'],
              'ends_at': row['ends_at'],
              'groups': {
                'active_from': planGroup['starts_week_date'],
                'ended_at': planGroup['ends_week_date'],
              },
            }, snappedWeekDate);
          }

          final aInWeek = inPlanWeek(a);
          final bInWeek = inPlanWeek(b);
          if (aInWeek != bInWeek) return aInWeek ? -1 : 1;
          final aStarts = parseServiceDate(a['starts_at']);
          final bStarts = parseServiceDate(b['starts_at']);
          if (aStarts == null && bStarts == null) return 0;
          if (aStarts == null) return 1;
          if (bStarts == null) return -1;
          return bStarts.compareTo(aStarts);
        });
        return candidates.first;
      }

      final seenPersonIds = <String>{};
      final rows = <Map<String, dynamic>>[];
      for (final assignment in assignments) {
        final canonical = canonicalForAssignment(assignment);
        if (canonical == null) continue;
        final personId = canonical['person_id']?.toString() ??
            assignment['person_id']?.toString();
        if (personId != null &&
            personId.isNotEmpty &&
            !seenPersonIds.add(personId)) {
          continue;
        }
        rows.add(_canonicalRosterMember(
          canonical: canonical,
          roleInGroup: assignment['role_in_group']?.toString(),
          membershipStartsAt: assignment['starts_week_date'],
          membershipEndsAt: assignment['ends_week_date'],
          source: 'regrouping_plan_assignments',
        ));
      }

      rows.sort((a, b) {
        final roleA = a['role_in_group']?.toString() == 'leader' ? 0 : 1;
        final roleB = b['role_in_group']?.toString() == 'leader' ? 0 : 1;
        if (roleA != roleB) return roleA.compareTo(roleB);
        return (a['full_name']?.toString() ?? '')
            .compareTo(b['full_name']?.toString() ?? '');
      });
      return _SeasonPlanMembersResult.applied(rows);
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: season plan group member read failed, using memberships fallback: $e');
      return const _SeasonPlanMembersResult.notApplicable();
    }
  }

  Future<List<Map<String, dynamic>>> _getGroupMembersFromMemberships(
      String groupId,
      {DateTime? weekDate,
      String? churchId,
      String? departmentId,
      Map<String, dynamic>? groupPeriodOverride}) async {
    try {
      final membershipsResponse = await _supabase
          .from('memberships')
          .select(
              'id, person_id, legacy_member_directory_id, role, status, starts_at, ends_at, groups!memberships_group_id_fkey(active_from, ended_at)')
          .eq('group_id', groupId)
          .inFilter('status', ['active', 'ended']);

      final rawMemberships =
          List<Map<String, dynamic>>.from(membershipsResponse);
      final memberships = rawMemberships
          .map((membership) {
            if (groupPeriodOverride == null) return membership;
            final nestedGroup = membership['groups'] is Map
                ? Map<String, dynamic>.from(membership['groups'] as Map)
                : <String, dynamic>{};
            return <String, dynamic>{
              ...membership,
              'groups': {
                ...nestedGroup,
                'active_from': groupPeriodOverride['active_from'],
                'ended_at': groupPeriodOverride['ended_at'],
              },
            };
          })
          .where((membership) => _membershipWasInUseOnWeek(
                membership,
                weekDate,
              ))
          .toList();
      if (memberships.isEmpty) return [];

      final membershipIds = memberships
          .map((membership) => membership['id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet();
      if (membershipIds.isEmpty) return [];

      final canonicalRows = await _readCanonicalRosterRows(
        membershipIds: membershipIds,
      );
      final canonicalByMembershipId = <String, Map<String, dynamic>>{
        for (final row in canonicalRows)
          if (row['membership_id'] != null)
            row['membership_id'].toString(): row,
      };

      // Prefer an active/latest period when malformed data exposes overlapping
      // rows for one person. The week filter above still controls inclusion.
      memberships.sort((a, b) {
        final aStatus = a['status']?.toString() == 'active' ? 0 : 1;
        final bStatus = b['status']?.toString() == 'active' ? 0 : 1;
        if (aStatus != bStatus) return aStatus.compareTo(bStatus);
        final aStarts = parseServiceDate(a['starts_at']);
        final bStarts = parseServiceDate(b['starts_at']);
        if (aStarts == null && bStarts == null) return 0;
        if (aStarts == null) return 1;
        if (bStarts == null) return -1;
        return bStarts.compareTo(aStarts);
      });

      final seenPersonIds = <String>{};
      final rows = <Map<String, dynamic>>[];
      for (final membership in memberships) {
        final membershipId = membership['id']?.toString();
        if (membershipId == null || membershipId.isEmpty) continue;
        final canonical = canonicalByMembershipId[membershipId];
        // A view row can be hidden by source-table RLS. Do not revive the row
        // from member_directory or infer a replacement identity.
        if (canonical == null) continue;

        if (canonical['group_id']?.toString() != groupId) continue;
        if (churchId != null &&
            canonical['church_id']?.toString() != churchId) {
          continue;
        }
        if (departmentId != null &&
            canonical['department_id']?.toString() != departmentId) {
          continue;
        }
        if (weekDate == null &&
            canonical.containsKey('is_active') &&
            canonical['is_active'] != true) {
          continue;
        }

        final personId = canonical['person_id']?.toString() ??
            membership['person_id']?.toString();
        if (personId != null &&
            personId.isNotEmpty &&
            !seenPersonIds.add(personId)) {
          continue;
        }
        rows.add(_canonicalRosterMember(
          canonical: canonical,
          membership: membership,
          roleInGroup: membership['role']?.toString(),
          membershipStartsAt: membership['starts_at'],
          membershipEndsAt: membership['ends_at'],
          source: 'memberships',
        ));
      }

      _sortCanonicalRosterRows(rows);
      return rows;
    } catch (e) {
      debugPrint(
          'GraceNoteRepository: memberships group member read failed: $e');
      return [];
    }
  }

  // 부서 설정 업데이트
  Future<void> updateDepartmentSettings(
      String deptId, Map<String, dynamic> settings) async {
    await _supabase.from('departments').update(settings).eq('id', deptId);
  }

  // 온보딩 완료 (프로필 생성 및 조 가입)
  Future<void> completeOnboarding({
    required String profileId,
    required String fullName,
    String? churchId,
    String? groupId,
    String? phone,
    Map<String, dynamic>? matchedData,
  }) async {
    String? departmentId = matchedData?['department_id'];

    // 프로필 생성 및 업데이트. Department detail (including family data)
    // remains scoped to the canonical person/department record.
    // [FIX] For admins, preserve existing church/dept if matchedData is null
    Map<String, dynamic> updateData = {
      'id': profileId,
      'full_name': fullName,
      'phone': phone,
      'is_onboarding_complete': true,
    };

    if (churchId != null) updateData['church_id'] = churchId;
    if (departmentId != null) updateData['department_id'] = departmentId;
    if (matchedData != null && matchedData['person_id'] != null) {
      updateData['person_id'] = matchedData['person_id'];
    }

    await _supabase.from('profiles').upsert(updateData, onConflict: 'id');

    // 온보딩은 프로필 저장만 담당하며, 사람·소속 정본 연결은 서버의
    // 정본 RPC와 관련 트리거가 처리합니다.
  }

  // 소셜 로그인 (Kakao, Google)
  Future<void> signInWithOAuth(OAuthProvider provider) async {
    // Web must not fall back to the Supabase Site URL because the dev project
    // can point to admin-web. Keep app OAuth callbacks on the current app origin.
    final String redirectTo = kIsWeb
        ? '${Uri.base.origin}/login'
        : 'io.supabase.flutter://login-callback';

    // 카카오 로그인 시 비즈앱 등록 전이므로 account_email 제외
    if (provider == OAuthProvider.kakao) {
      await _supabase.auth.signInWithOAuth(
        provider,
        redirectTo: redirectTo,
        queryParams: {
          'scope': 'profile_nickname,profile_image', // 이메일 제외
        },
      );
    } else {
      await _supabase.auth.signInWithOAuth(
        provider,
        redirectTo: redirectTo,
      );
    }
  }

  String _formatMemberWriteNames(
      List<Map<String, dynamic>> directories, Set<String> ids) {
    final names = directories
        .where((row) => ids.contains(row['id']?.toString()))
        .map((row) => row['full_name']?.toString() ?? row['id'].toString())
        .toList();

    if (names.length <= 5) return names.join(', ');
    return '${names.take(5).join(', ')} 외 ${names.length - 5}명';
  }

  Future<void> _assertMemberWritePersisted(
    List<String> memberDirectoryIds,
    String contextLabel,
  ) async {
    final ids =
        memberDirectoryIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return;

    final canonicalRows = await _readCanonicalRowsForLegacyOrMembershipIds(ids);
    final rowsByDirectoryId = <String, List<Map<String, dynamic>>>{};
    for (final row in canonicalRows) {
      for (final directoryId in {
        row['legacy_member_directory_id']?.toString(),
        row['membership_id']?.toString(),
      }) {
        if (directoryId != null && ids.contains(directoryId)) {
          (rowsByDirectoryId[directoryId] ??= <Map<String, dynamic>>[])
              .add(row);
        }
      }
    }
    final missingDirectoryIds =
        ids.where((id) => (rowsByDirectoryId[id] ?? const []).isEmpty).toList();

    final directories = <Map<String, dynamic>>[];
    final missingPersonIds = <String>{};
    for (final id in ids) {
      final rows = rowsByDirectoryId[id] ?? const <Map<String, dynamic>>[];
      final personIds = rows
          .map((row) => row['person_id']?.toString().trim())
          .whereType<String>()
          .where((value) => value.isNotEmpty)
          .toSet();
      if (personIds.length != 1) missingPersonIds.add(id);

      final selected = _selectCanonicalDirectoryRow(rows);
      directories.add(<String, dynamic>{
        'id': id,
        'person_id': personIds.length == 1 ? personIds.single : null,
        'full_name': selected?['display_name'] ?? selected?['full_name'],
        'group_name': selected?['group_name'],
        'is_active': selected?['is_active'],
      });
    }

    if (missingDirectoryIds.isNotEmpty) {
      throw Exception(
          '$contextLabel 후 저장한 성도를 다시 확인하지 못했습니다: ${missingDirectoryIds.join(', ')}');
    }

    if (missingPersonIds.isEmpty) return;

    final messages = [
      if (missingPersonIds.isNotEmpty)
        '사람 연결 누락: ${_formatMemberWriteNames(directories, missingPersonIds)}',
    ];

    throw Exception(
        '$contextLabel 후 사람·소속 저장 결과를 확인하지 못했습니다. ${messages.join(' / ')}');
  }

  // 명부에 새 멤버 추가
  Future<void> addDirectoryMember(Map<String, dynamic> data) async {
    final inserted = await _upsertMemberPersonMembership(data);
    await _assertMemberWritePersisted(
      [inserted['id']?.toString() ?? ''],
      '성도 추가',
    );
  }

  // 명부 멤버 정보 수정
  Future<void> updateDirectoryMember(
      String id, Map<String, dynamic> data) async {
    // `id` is a compatibility key at the UI boundary. It may be either the
    // historical directory id or the canonical membership id, so resolve it
    // through the fail-closed resolver instead of guessing from a legacy id.
    final canonicalRows = await _readCanonicalRowsForLegacyOrMembershipId(id);
    final selected = _selectCanonicalDirectoryRow(canonicalRows);
    final membershipId = selected?['membership_id']?.toString().trim();
    if (selected == null || membershipId == null || membershipId.isEmpty) {
      throw StateError('성도 소속 식별 결과가 모호하거나 존재하지 않아 수정할 수 없습니다.');
    }
    final existing = _canonicalRosterMember(
      canonical: selected,
      source: 'person_department_directory_read',
    )..['id'] = id;
    final merged = {
      ...existing,
      ...data,
    };
    final updated = await _upsertMemberPersonMembership(
      merged,
      membershipId: membershipId,
      changedKeys: data.keys.toSet(),
    );
    await _assertMemberWritePersisted(
      [updated['id']?.toString() ?? id],
      '성도 수정',
    );
  }

  Future<void> moveDirectoryMemberToGroup({
    required String memberDirectoryId,
    required String sourceGroupId,
    required String targetGroupId,
    required DateTime effectiveWeekDate,
  }) async {
    final rows =
        await _readCanonicalRowsForLegacyOrMembershipId(memberDirectoryId);
    final source = _selectCanonicalDirectoryRow(
      rows
          .where((row) => row['group_id']?.toString() == sourceGroupId)
          .toList(),
    );
    final membershipId = source?['membership_id']?.toString();
    if (membershipId == null || membershipId.isEmpty) {
      throw StateError('이동할 성도의 소속을 명확히 확인하지 못했습니다.');
    }
    final result = await _supabase.rpc(
      'move_person_membership_to_group',
      params: {
        'p_membership_id': membershipId,
        'p_target_group_id': targetGroupId,
        'p_effective_week_date':
            effectiveWeekDate.toIso8601String().split('T').first,
      },
    );
    final updated = result is List && result.isNotEmpty && result.first is Map
        ? Map<String, dynamic>.from(result.first as Map)
        : result is Map
            ? Map<String, dynamic>.from(result)
            : null;
    final updatedId = updated?['membership_id']?.toString();
    if (updatedId == null || updatedId.isEmpty) {
      throw StateError('조 이동 결과를 확인하지 못했습니다. 새로고침 후 확인해 주세요.');
    }
    await _assertMemberWritePersisted([updatedId], '성도 조 편성');
  }

  Future<Map<String, dynamic>> _upsertMemberPersonMembership(
    Map<String, dynamic> data, {
    String? membershipId,
    Set<String>? changedKeys,
  }) async {
    String? textParam(dynamic value) {
      final text = value?.toString().trim();
      return text == null || text.isEmpty ? null : text;
    }

    dynamic dateParam(dynamic value) {
      if (value is DateTime) return value.toIso8601String().split('T').first;
      return value;
    }

    dynamic timestampParam(dynamic value) {
      if (value is DateTime) return value.toIso8601String();
      return value;
    }

    final canonicalMembershipId = textParam(membershipId);
    final isExistingMembership = canonicalMembershipId != null;
    final changes = changedKeys ?? data.keys.toSet();
    final churchId = textParam(data['church_id']);
    final departmentId = textParam(data['department_id']);
    var groupId = textParam(data['group_id']);
    final groupName = textParam(data['group_name']);

    // The canonical writer accepts only a group UUID. A name-only create is
    // still supported for the existing form, but it must resolve to exactly
    // one group inside the requested church and department.
    if (groupId == null && groupName != null) {
      if (churchId == null || departmentId == null) {
        throw StateError('조 이름을 확인하려면 교회와 부서가 필요합니다.');
      }
      final groupResponse = await _supabase
          .from('groups')
          .select('id')
          .eq('church_id', churchId)
          .eq('department_id', departmentId)
          .eq('name', groupName)
          .limit(2);
      final groups = List<Map<String, dynamic>>.from(groupResponse);
      if (groups.isEmpty) {
        throw StateError('해당 교회와 부서에서 조를 찾을 수 없습니다.');
      }
      if (groups.length != 1) {
        throw StateError('같은 이름의 조가 여러 개라 저장할 수 없습니다.');
      }
      groupId = textParam(groups.single['id']);
      if (groupId == null) {
        throw StateError('조 식별자가 없어 저장할 수 없습니다.');
      }
    }

    const personBasicKeys = <String>{
      'display_name',
      'full_name',
      'phone',
      'normalized_phone',
      'birth_date',
      'wedding_anniversary',
      'avatar_url',
    };
    const departmentDetailKeys = <String>{
      'family_name',
      'spouse_name',
      'children_info',
      'notes',
    };
    final updatePersonBasics = isExistingMembership
        ? changes.any(personBasicKeys.contains)
        : data['p_update_person_basics'] is bool
            ? data['p_update_person_basics'] as bool
            : null;
    final updateDepartmentDetails = isExistingMembership
        ? changes.any(departmentDetailKeys.contains)
        : data['p_update_department_details'] is bool
            ? data['p_update_department_details'] as bool
            : null;
    final requestedIsActive =
        !isExistingMembership || changes.contains('is_active')
            ? data['is_active'] is bool
                ? data['is_active'] as bool
                : null
            : null;
    final fullName =
        changes.contains('display_name') && data.containsKey('display_name')
            ? data['display_name']
            : data['full_name'] ?? data['display_name'];
    final phone = changes.contains('phone') && data.containsKey('phone')
        ? data['phone']
        : changes.contains('normalized_phone') &&
                data.containsKey('normalized_phone')
            ? data['normalized_phone']
            : data['normalized_phone'] ?? data['phone'];
    final role = changes.contains('role') && data.containsKey('role')
        ? data['role']
        : changes.contains('role_in_group') && data.containsKey('role_in_group')
            ? data['role_in_group']
            : data['role'] ?? data['role_in_group'];

    final result = await _supabase.rpc(
      'upsert_canonical_person_membership',
      params: {
        'p_membership_id': canonicalMembershipId,
        'p_church_id': churchId,
        'p_department_id': departmentId,
        'p_group_id': groupId,
        'p_full_name': fullName,
        'p_phone': phone,
        'p_role': role,
        'p_family_name': data['family_name'],
        'p_spouse_name': data['spouse_name'],
        'p_children_info': data['children_info'],
        'p_birth_date': dateParam(data['birth_date']),
        'p_wedding_anniversary': dateParam(data['wedding_anniversary']),
        'p_notes': data['notes'],
        'p_avatar_url': data['avatar_url'],
        // A hydrated primary profile is display data, not an instruction to
        // relink the account on every edit. Only an explicit input may link.
        'p_profile_id':
            changes.contains('profile_id') ? data['profile_id'] : null,
        'p_person_id': data['person_id'],
        'p_is_active': requestedIsActive,
        'p_starts_at': changes.contains('starts_at')
            ? timestampParam(data['starts_at'])
            : null,
        'p_ends_at': changes.contains('ends_at')
            ? timestampParam(data['ends_at'])
            : null,
        'p_update_person_basics': updatePersonBasics,
        'p_update_department_details': updateDepartmentDetails,
        'p_unassign_group': changes.contains('unassign_group') &&
            data['unassign_group'] == true,
      },
    );

    Map<String, dynamic> normalizeResult(Map<String, dynamic> raw) {
      final returnedMembershipId = textParam(raw['membership_id']);
      if (returnedMembershipId == null) {
        throw Exception('성도 저장 RPC가 canonical membership_id를 반환하지 않았습니다.');
      }
      final displayName = raw['display_name'] ?? raw['full_name'];
      final normalizedPhone = raw['normalized_phone'] ?? raw['phone'];
      final role = raw['role'] ?? raw['role_in_group'];
      return <String, dynamic>{
        ...raw,
        // The repository's existing callers consume these flat aliases. The
        // canonical membership id is the only authoritative write key.
        'id': returnedMembershipId,
        'membership_id': returnedMembershipId,
        'full_name': displayName,
        'display_name': displayName,
        'phone': normalizedPhone,
        'normalized_phone': normalizedPhone,
        'role_in_group': role,
        'role': role,
        'is_active': raw['is_active'] ?? raw['status'] == 'active',
        // The new writer deliberately does not maintain the legacy
        // projection. Keep its compatibility fields explicit and null.
        'legacy_member_directory_id': null,
        'directory_member_id': null,
      };
    }

    if (result is Map) {
      return normalizeResult(Map<String, dynamic>.from(result));
    }

    if (result is List && result.isNotEmpty && result.first is Map) {
      return normalizeResult(Map<String, dynamic>.from(result.first as Map));
    }

    throw Exception('성도 저장 RPC가 저장된 성도 정보를 반환하지 않았습니다.');
  }

  // 명부 멤버 활성화/비활성화 토글
  Future<void> toggleMemberActivation(String id, bool isActive) async {
    final updated = await _setMemberDirectoryActiveStatus(id, isActive);
    await _assertMemberWritePersisted(
      [updated['id']?.toString() ?? id],
      isActive ? '성도 소속 활성화' : '성도 소속 비활성화',
    );
  }

  // 명부 멤버 제거
  Future<void> deleteDirectoryMember(String id) async {
    // A leader removes only this group affiliation, not the entire department.
    await updateDirectoryMember(id, {'is_active': false});
  }

  Future<Map<String, dynamic>> _setMemberDirectoryActiveStatus(
    String id,
    bool isActive,
  ) async {
    final source = _selectCanonicalDirectoryRow(
      await _readCanonicalRowsForLegacyOrMembershipId(id),
    );
    final personId = source?['person_id']?.toString();
    final churchId = source?['church_id']?.toString();
    final departmentId = source?['department_id']?.toString();
    if (personId == null || churchId == null || departmentId == null) {
      throw StateError('성도의 사람·교회·부서 정보를 확인하지 못했습니다.');
    }
    await _supabase.rpc('set_person_department_active_status', params: {
      'p_person_id': personId,
      'p_church_id': churchId,
      'p_department_id': departmentId,
      'p_is_active': isActive,
    });
    final rows = (await _readCanonicalRosterRows(personIds: [personId]))
        .where((row) =>
            row['church_id']?.toString() == churchId &&
            row['department_id']?.toString() == departmentId)
        .toList();
    final activeRows = rows.where((row) => row['status'] == 'active').toList();
    if (rows.isEmpty ||
        (isActive ? activeRows.isEmpty : activeRows.isNotEmpty)) {
      throw StateError('소속 변경 결과를 확인하지 못했습니다. 새로고침 후 확인해 주세요.');
    }
    final updated = _selectCanonicalDirectoryRow(isActive ? activeRows : rows)!;
    return {...updated, 'id': updated['membership_id']};
  }

  // 특정 조의 주차별 출석 히스토리 및 통계 가져오기 (년/월 필터링 추가)
  Future<List<Map<String, dynamic>>> getGroupAttendanceHistory(String groupId,
      {int? year, int? month, int limit = 6}) async {
    // 1. 조 정보 가져오기
    final group = await _supabase
        .from('groups')
        .select(
            'id, church_id, department_id, is_active, created_at, active_from, ended_at')
        .eq('id', groupId)
        .single();

    final churchId = group['church_id'];
    final departmentId = group['department_id']?.toString();

    // 2. 주차 정보 가져오기
    var query = _supabase
        .from('weeks')
        .select('id, week_date')
        .eq('church_id', churchId)
        .eq('is_active', true);

    if (year != null && month != null) {
      final startOfMonth = DateTime(year, month, 1);
      final endOfMonth = DateTime(year, month + 1, 0, 23, 59, 59);
      query = query
          .gte('week_date', startOfMonth.toIso8601String())
          .lte('week_date', endOfMonth.toIso8601String());
    }

    final weeksResponse =
        await query.order('week_date', ascending: false).limit(limit);

    final seasonAwareGroup = departmentId == null
        ? Map<String, dynamic>.from(group)
        : (await _overlayCurrentSeasonGroupPeriods(
            departmentId,
            year != null && month != null
                ? DateTime(year, month, 1)
                : DateTime.now(),
            [Map<String, dynamic>.from(group)],
          ))
            .first;

    final weeks = List<Map<String, dynamic>>.from(weeksResponse)
        .where((week) => _groupWasInUseOnWeek(
              seasonAwareGroup,
              DateTime.tryParse(week['week_date']?.toString() ?? ''),
            ))
        .toList();
    final weekIds = weeks.map((w) => w['id'] as String).toList();

    if (weekIds.isEmpty) return [];

    // 3. 출석 데이터 조회
    final attendanceResponse = await _supabase
        .from('attendance')
        .select('week_id, status, directory_member_id')
        .inFilter('week_id', weekIds)
        .eq('group_id', groupId);

    final attendanceData = List<Map<String, dynamic>>.from(attendanceResponse);

    // 4. 주차별로 그룹화 및 통계 계산
    return weeks.map((week) {
      final weekId = week['id'];
      final weekAttendance =
          attendanceData.where((a) => a['week_id'] == weekId).toList();

      final presentCount = weekAttendance
          .where((a) => a['status'] == 'present' || a['status'] == 'late')
          .length;
      final totalCount = weekAttendance.length;

      return {
        'week_id': weekId,
        'week_date': week['week_date'],
        'present_count': presentCount,
        'total_count': totalCount,
        'attendance_rate': totalCount > 0 ? presentCount / totalCount : 0.0,
      };
    }).toList();
  }

  // 부서 전체의 주차별 출석 히스토리 및 통계 가져오기
  Future<List<Map<String, dynamic>>> getDepartmentAttendanceHistory(
      String departmentId,
      {int? year,
      int? month,
      int limit = 6}) async {
    // 1. 부서 정보 가져오기
    final dept = await _supabase
        .from('departments')
        .select('church_id')
        .eq('id', departmentId)
        .single();

    final churchId = dept['church_id'];

    // 2. 주차 정보
    var query = _supabase
        .from('weeks')
        .select('id, week_date')
        .eq('church_id', churchId)
        .eq('is_active', true);

    if (year != null && month != null) {
      final startOfMonth = DateTime(year, month, 1);
      final endOfMonth = DateTime(year, month + 1, 0, 23, 59, 59);
      query = query
          .gte('week_date', startOfMonth.toIso8601String())
          .lte('week_date', endOfMonth.toIso8601String());
    }

    final weeksResponse =
        await query.order('week_date', ascending: false).limit(limit);

    final weeks = List<Map<String, dynamic>>.from(weeksResponse);
    final weekIds = weeks.map((w) => w['id'] as String).toList();

    if (weekIds.isEmpty) return [];

    // 3. 부서 내 모든 조 ID 확보
    final groupsResponse = await _supabase
        .from('groups')
        .select('id')
        .eq('department_id', departmentId);
    final groupIds =
        (groupsResponse as List).map((g) => g['id'] as String).toList();

    // 시즌 조편성 적용 이후에는 한 사람이 새가족조와 일반조에 동시에 속할 수 있다.
    // 월별 히스토리는 row 수가 아니라 사람 기준으로 dedupe해서 관리자 웹과 같은 숫자를 사용한다.
    final targetPersonKeysByWeekId = <String, Set<String>>{};
    for (final week in weeks) {
      final weekDate = DateTime.tryParse(week['week_date']?.toString() ?? '');
      final targetKeys =
          await _getSeasonPlanTargetPersonKeysForWeek(departmentId, weekDate);
      if (targetKeys != null) {
        targetPersonKeysByWeekId[week['id'] as String] = targetKeys;
      }
    }

    int fallbackTotalMembersInDept = 0;
    if (targetPersonKeysByWeekId.length < weeks.length) {
      final directoryResponse = await _supabase
          .from('person_department_directory_read')
          .select('person_id, legacy_member_directory_id')
          .eq('department_id', departmentId)
          .eq('is_current', true)
          .eq('is_active', true);
      final keys = <String>{};
      for (final row in List<Map<String, dynamic>>.from(directoryResponse)) {
        final key = attendancePersonKey({
          'person_id': row['person_id'],
          'directory_member_id': row['legacy_member_directory_id'],
        });
        if (key != null) keys.add(key);
      }
      fallbackTotalMembersInDept = keys.length;
    }

    // 4. 출석 데이터 조회
    final attendanceResponse = await _supabase
        .from('attendance')
        .select('week_id, status, person_id, directory_member_id')
        .inFilter('week_id', weekIds)
        .inFilter('group_id', groupIds);

    final attendanceData = List<Map<String, dynamic>>.from(attendanceResponse);

    return weeks.map((week) {
      final weekId = week['id'];
      final weekAttendance =
          attendanceData.where((a) => a['week_id'] == weekId).toList();

      final presentCount = weekAttendance
          .where((a) => isAttendancePresent(a['status']))
          .map(attendancePersonKey)
          .whereType<String>()
          .toSet()
          .length;
      final totalCount = targetPersonKeysByWeekId[weekId]?.length ??
          fallbackTotalMembersInDept;

      return {
        'week_id': weekId,
        'week_date': week['week_date'],
        'present_count': presentCount,
        'total_count': totalCount,
        'attendance_rate': totalCount > 0 ? presentCount / totalCount : 0.0,
      };
    }).toList();
  }

  // [NEW] 부서 전체의 특정 주차 상세 출석 현황 (명단 포함)
  Future<Map<String, dynamic>> getDepartmentWeeklyAttendanceDetails(
      String departmentId, String weekId) async {
    if (departmentId.isEmpty || weekId.isEmpty) return {'groups': []};
    // These reads have no dependency on one another. Keep historical groups
    // included so transferred members and joint records retain their context.
    final initial = await Future.wait<dynamic>([
      _getWeekDate(weekId),
      _supabase
          .from('groups')
          .select('id, name, is_active, created_at, active_from, ended_at')
          .eq('department_id', departmentId)
          .order('name'),
      _supabase
          .from('person_department_directory_read')
          .select(_canonicalRosterSelect)
          .eq('department_id', departmentId)
          .eq('is_current', true)
          .eq('is_active', true),
    ]);
    final weekDate = initial[0] as DateTime?;
    final allGroups = List<Map<String, dynamic>>.from(initial[1] as List);
    final directoryResponse = initial[2] as List;
    if (allGroups.isEmpty) return {'groups': <Map<String, dynamic>>[]};
    final allMembers = List<Map<String, dynamic>>.from(directoryResponse)
        .map((row) => _canonicalRosterMember(
              canonical: row,
              source: 'department_attendance',
            ))
        .toList();

    // Scope to this department, retaining both ownership and recorded-group
    // links for joint meetings and historical transfers.
    final groupIds = allGroups.map((group) => group['id'] as String).join(',');
    final attendanceResponse = await _supabase
        .from('attendance')
        .select(
            'directory_member_id, person_id, status, group_id, recorded_group_id')
        .eq('week_id', weekId)
        .or('group_id.in.($groupIds),recorded_group_id.in.($groupIds)');
    final attendanceData = List<Map<String, dynamic>>.from(attendanceResponse);

    // 4. 누락된 멤버(조 이동/비활성 등) 추가 조회
    final currentMemberIds = allMembers.map((m) => m['id']).toSet();
    final missingMemberIds = attendanceData
        .map((a) => a['directory_member_id'] as String?)
        .whereType<String>()
        .where((id) => !currentMemberIds.contains(id))
        .toSet()
        .toList();
    final recordedGroupIdsByMemberId = <String, Set<String>>{};
    for (final attendance in attendanceData) {
      final directoryId = attendance['directory_member_id']?.toString();
      final groupId = attendance['recorded_group_id']?.toString() ??
          attendance['group_id']?.toString();
      if (directoryId == null || groupId == null || groupId.isEmpty) continue;
      (recordedGroupIdsByMemberId[directoryId] ??= <String>{}).add(groupId);
    }

    Map<String, dynamic> missingMembersMap = {};
    if (missingMemberIds.isNotEmpty) {
      try {
        final missingResponse = await _supabase
            .from('person_department_directory_read')
            .select(_canonicalRosterSelect)
            .inFilter('legacy_member_directory_id', missingMemberIds);
        final missingRows = List<Map<String, dynamic>>.from(missingResponse);
        final rowsByDirectoryId = <String, List<Map<String, dynamic>>>{};
        for (final row in missingRows) {
          final directoryId = row['legacy_member_directory_id']?.toString();
          if (directoryId != null && directoryId.isNotEmpty) {
            (rowsByDirectoryId[directoryId] ??= <Map<String, dynamic>>[])
                .add(row);
          }
        }
        for (final id in missingMemberIds) {
          final recordedGroupIds =
              recordedGroupIdsByMemberId[id] ?? const <String>{};
          if (recordedGroupIds.length != 1) continue;
          final selected = _selectCanonicalDirectoryRow(
            rowsByDirectoryId[id] ?? const <Map<String, dynamic>>[],
            groupId: recordedGroupIds.single,
          );
          if (selected == null) continue;
          final member = _canonicalRosterMember(
            canonical: selected,
            source: 'department_attendance_snapshot',
          )..['id'] = id;
          missingMembersMap[id] = member;
        }
      } catch (e) {
        debugPrint(
            'GraceNoteRepository: Failed to fetch missing department members: $e');
      }
    }

    final attendanceGroupIds = attendanceData
        .map((row) =>
            row['recorded_group_id']?.toString() ?? row['group_id']?.toString())
        .whereType<String>()
        .toSet();
    final seasonPlanGroups = await _getSeasonPlanGroupsForWeek(
      departmentId,
      weekDate,
      allGroups,
      recordGroupIds: attendanceGroupIds,
    );
    final groups = seasonPlanGroups.applies
        ? seasonPlanGroups.groups
        : _groupsForWeekWithLastKnownFallback(
            await _overlayCurrentSeasonGroupPeriods(
              departmentId,
              weekDate,
              allGroups,
            ),
            weekDate,
            recordGroupIds: attendanceGroupIds,
          );

    final groupIdsForWeek = groups
        .map((group) => group['id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();
    final submissionByGroupId = <String, Map<String, dynamic>>{};
    if (groupIdsForWeek.isNotEmpty) {
      final submissionResponse = await _supabase
          .from('group_week_record_submissions')
          .select(
              'group_id, attendance_submitted_at, attendance_submission_kind, prayer_submitted_at, prayer_submission_kind, submission_note')
          .eq('week_id', weekId)
          .inFilter('group_id', groupIdsForWeek);
      for (final row in List<Map<String, dynamic>>.from(submissionResponse)) {
        final groupId = row['group_id']?.toString();
        if (groupId != null && groupId.isNotEmpty) {
          submissionByGroupId[groupId] = row;
        }
      }
    }

    // 5. 데이터를 조별로 가공
    final resultGroups = await Future.wait(groups.map((group) async {
      final groupName = group['name'];
      final groupId = group['id'];
      final groupSubmission =
          groupId == null ? null : submissionByGroupId[groupId.toString()];
      final isGroupNoMeeting = isRecordNoMeetingSubmission(
        groupSubmission,
        RecordSubmissionKind.attendance,
      );

      final groupAttendanceData = attendanceData.where((a) {
        final recordGroupId =
            a['recorded_group_id']?.toString() ?? a['group_id']?.toString();
        return recordGroupId == groupId;
      }).toList();

      final List<Map<String, dynamic>> membersWithStatus = [];

      // [기능 변경] 출석을 제출하지 않은 조: 가짜 현재 명단을 채워넣어 전부 '결석'처럼 보이게 하는 대신
      // 아예 미제출(is_submitted: false) 상태로 반환.
      // 단, 부서 전체 상단 통계(참석률 분모) 유지를 위해 total_count는 현재 조 인원으로 전달.
      if (groupAttendanceData.isEmpty) {
        int groupMemberCount;
        try {
          groupMemberCount =
              (await getGroupMembers(groupId, weekDate: weekDate)).length;
        } catch (e) {
          debugPrint(
              'GraceNoteRepository: Failed to count season group members: $e');
          groupMemberCount =
              allMembers.where((m) => m['group_name'] == groupName).length;
        }

        return {
          'id': groupId,
          'name': groupName,
          'is_submitted': isGroupNoMeeting,
          'is_group_no_meeting': isGroupNoMeeting,
          'submission_note': groupSubmission?['submission_note'],
          'present_count': 0,
          'total_count': groupMemberCount,
          'members': <Map<String, dynamic>>[],
        };
      }

      // 출석 제출 기록이 있는 조: 과거 제출된 기록(Snapshot) 기반으로만 명단을 구성.
      membersWithStatus.addAll(groupAttendanceData.map((a) {
        final dirId = a['directory_member_id']?.toString();
        final personId = a['person_id']?.toString();
        final recordGroupId =
            a['recorded_group_id']?.toString() ?? a['group_id']?.toString();
        final memberInfo = allMembers.firstWhere(
          (m) =>
              ((dirId != null && m['id']?.toString() == dirId) ||
                  (personId != null &&
                      m['person_id']?.toString() == personId)) &&
              (recordGroupId == null ||
                  m['group_id']?.toString() == recordGroupId),
          orElse: () => missingMembersMap[dirId] ?? {},
        );

        // 정보가 삭제된 성도여도 고유 식별 명단을 위해 남겨둠
        return {
          if (memberInfo.isNotEmpty) ...memberInfo else 'id': dirId,
          'person_id': a['person_id'] ?? memberInfo['person_id'],
          'status': a['status'],
          'source': 'snapshot',
        };
      }));

      final presentCount = membersWithStatus
          .where((m) => m['status'] == 'present' || m['status'] == 'late')
          .length;

      return {
        'id': groupId,
        'name': groupName,
        'is_submitted': true,
        'is_group_no_meeting': isGroupNoMeeting,
        'submission_note': groupSubmission?['submission_note'],
        'present_count': presentCount,
        'total_count': membersWithStatus.length,
        'members': membersWithStatus,
      };
    }).toList());

    return {'groups': resultGroups};
  }

  // 기도 상호작용 (기도하기, 보관하기) 토글
  Future<void> togglePrayerInteraction({
    required String prayerId,
    required String profileId,
    required String type, // 'pray' or 'save'
  }) async {
    final existing = await _supabase
        .from('prayer_interactions')
        .select()
        .eq('prayer_id', prayerId)
        .eq('profile_id', profileId)
        .eq('interaction_type', type)
        .maybeSingle();

    if (existing != null) {
      await _supabase
          .from('prayer_interactions')
          .delete()
          .eq('id', existing['id']);
    } else {
      await _supabase.from('prayer_interactions').insert({
        'prayer_id': prayerId,
        'profile_id': profileId,
        'interaction_type': type,
      });
    }
  }

  Future<List<Map<String, dynamic>>> getPrayerInteractions(
      String profileId) async {
    final response = await _supabase
        .from('prayer_interactions')
        .select('prayer_id, interaction_type')
        .eq('profile_id', profileId);
    return List<Map<String, dynamic>>.from(response);
  }

  // Directory Member ID로 단일 멤버 조회
  Future<Map<String, dynamic>?> getDirectoryMember(String directoryMemberId,
      {String? departmentId, String? groupId}) async {
    try {
      final rows =
          await _readCanonicalRowsForLegacyOrMembershipId(directoryMemberId);
      final selected = _selectCanonicalDirectoryRow(
        rows,
        departmentId: departmentId,
        groupId: groupId,
      );
      if (selected == null) return null;
      return _canonicalRosterMember(
        canonical: selected,
        source: 'person_department_directory_read',
      )..['id'] = directoryMemberId;
    } catch (e) {
      debugPrint('GraceNoteRepository: Error in getDirectoryMember: $e');
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getSavedPrayers(String profileId) async {
    final response = await _supabase.from('prayer_interactions').select('''
          interaction_type,
          prayer_entries:prayer_id (
            $prayerEntryPublicSelectColumns
          )
        ''').eq('profile_id', profileId).order('created_at', ascending: false);

    final interactions = List<Map<String, dynamic>>.from(response);
    final prayers = interactions
        .map((interaction) => interaction['prayer_entries'])
        .whereType<Map>()
        .map((prayer) => Map<String, dynamic>.from(prayer))
        .toList();

    final enrichedPrayers =
        await _enrichPrayerRowsWithPhase2MemberInfo(prayers);
    final enrichedById = {
      for (final prayer in enrichedPrayers)
        if (prayer['id'] != null) prayer['id'].toString(): prayer
    };

    return interactions.map((interaction) {
      final prayer = interaction['prayer_entries'];
      if (prayer is! Map || prayer['id'] == null) return interaction;
      return {
        ...interaction,
        'prayer_entries': enrichedById[prayer['id'].toString()] ??
            Map<String, dynamic>.from(prayer),
      };
    }).toList();
  }

  // 특정 멤버의 전체 기도제목 히스토리 가져오기 (타임라인용)
  Future<List<Map<String, dynamic>>> getMemberPrayerHistory(
      String directoryMemberId,
      {int? page,
      int? pageSize}) async {
    debugPrint(
        'GraceNoteRepository: Fetching history for directoryMemberId: $directoryMemberId');

    // Canonical identity is authoritative, including records whose old directory
    // was deleted. Never infer identity from shared names or phone numbers.
    final canonicalRows =
        await _readCanonicalRowsForLegacyOrMembershipId(directoryMemberId);
    // History belongs to a person, not one current group. Multiple concurrent
    // memberships are valid; only ambiguous identity/church must fail closed.
    final identities = canonicalRows
        .map((row) => (
              personId: row['person_id']?.toString().trim(),
              churchId: row['church_id']?.toString().trim(),
            ))
        .toSet();
    if (identities.length != 1) return [];
    final identity = identities.single;
    final personId = identity.personId;
    final churchId = identity.churchId;
    if (personId == null ||
        personId.isEmpty ||
        churchId == null ||
        churchId.isEmpty) {
      return [];
    }

    final filtered = _supabase.from('prayer_entries').select('''
          $prayerEntryPublicSelectColumns,
          weeks!inner(week_date, church_id)
        ''').eq('weeks.church_id', churchId).eq('person_id', personId);
    var query = filtered
        .eq('status', 'published')
        .order('first_published_at', ascending: false)
        .order('id', ascending: false);

    if (page != null && pageSize != null) {
      final start = page * pageSize;
      final end = start + pageSize - 1;
      query = query.range(start, end);
    }

    final response = await query;

    final result = await _enrichPrayerRowsWithPhase2MemberInfo(
        List<Map<String, dynamic>>.from(response));
    debugPrint(
        'GraceNoteRepository: Found ${result.length} history entries (page $page)');
    return result;
  }

  Future<void> deleteWeek(String weekId) async {
    await _supabase.from('weeks').update({'is_active': false}).eq('id', weekId);
  }

  // 기도제목 검색 (이름 또는 내용)
  Future<List<Map<String, dynamic>>> searchPrayers({
    required String churchId,
    String? departmentId,
    String? groupId,
    DateTime? date,
    String? searchTerm,
  }) async {
    if (churchId.isEmpty) return [];
    dynamic query = _supabase.from('prayer_entries').select('''
          $prayerEntryPublicSelectColumns,
          weeks!inner(week_date, church_id)
        ''').eq('status', 'published').eq('weeks.church_id', churchId);

    if (date != null) {
      query = query.eq('weeks.week_date', date.toIso8601String().split('T')[0]);
    }
    if (departmentId != null && departmentId.isNotEmpty) {
      query = query.eq('recorded_department_id', departmentId);
    }
    if (groupId != null && groupId != 'all' && groupId.isNotEmpty) {
      query = query.eq('recorded_group_id', groupId);
    }

    if (searchTerm != null && searchTerm.trim().isNotEmpty) {
      final term = '%${searchTerm.trim()}%';
      dynamic matchesQuery = _supabase
          .from('person_department_directory_read')
          .select('person_id, legacy_member_directory_id')
          .eq('church_id', churchId)
          .ilike('full_name', term);
      if (departmentId != null && departmentId.isNotEmpty) {
        matchesQuery = matchesQuery.eq('department_id', departmentId);
      }
      if (groupId != null && groupId != 'all' && groupId.isNotEmpty) {
        matchesQuery = matchesQuery.eq('group_id', groupId);
      }
      final matches = await matchesQuery;
      final people =
          matches.map((row) => row['person_id']).whereType<String>().toSet();
      final directories = matches
          .map((row) => row['legacy_member_directory_id'])
          .whereType<String>()
          .toSet();
      final filters = <String>[
        'content.ilike.${jsonEncode(term)}',
        if (people.isNotEmpty)
          'person_id.in.(${people.map(jsonEncode).join(',')})',
        if (directories.isNotEmpty)
          'directory_member_id.in.(${directories.map(jsonEncode).join(',')})',
      ];
      query = query.or(filters.join(','));
    }

    // updated_at 대신 week_date 기준으로 정렬 (주차별 정기적인 흐름 확인을 위해)
    final response = await query
        .order('week_date', referencedTable: 'weeks', ascending: false)
        .order('id', ascending: true)
        .limit(50);
    return _enrichPrayerRowsWithPhase2MemberInfo(
        List<Map<String, dynamic>>.from(response));
  }

  // 프로필 정보 업데이트
  Future<void> updateProfile(
      String profileId, Map<String, dynamic> data) async {
    await _supabase.from('profiles').update(data).eq('id', profileId);
  }

  // 로그아웃
  Future<void> signOut() async {
    // Supabase RLS requires the session to still be active while the current
    // device's FCM registration is removed. Keep this before signOut so every
    // auth flow using the repository has the same cleanup boundary.
    try {
      await _removePushToken();
    } catch (e) {
      // A failed best-effort cleanup must never leave the user signed in.
      debugPrint('GraceNoteRepository: Push token cleanup failed: $e');
    }
    await _supabase.auth.signOut();
  }

  // [NEW] 온보딩 미완료 유저 스스로 계정 삭제 (중복 계정 충돌 시 등)
  Future<void> cancelRegistration() async {
    try {
      await _supabase.rpc('delete_self_in_onboarding');
      await signOut(); // 삭제 후 로컬 세션도 정리
    } catch (e) {
      debugPrint('GraceNoteRepository: Error in cancelRegistration: $e');
      // 이미 삭제되었거나 권한 에러인 경우 그냥 로그아웃 시도
      await signOut();
    }
  }

  // SMS 인증 요청
  Future<void> sendVerificationSMS(String phone) async {
    try {
      final response = await _supabase.functions.invoke(
        'send-sms',
        body: {'phone': phone},
      );

      if (response.status != 200) {
        final error =
            response.data['message'] ?? response.data['error'] ?? '인증번호 발송 실패';
        throw Exception(error);
      }
    } on FunctionException catch (e) {
      _handleFunctionException(e);
    }
  }

  // SMS 인증 확인 및 매칭 조회
  Future<Map<String, dynamic>> verifySMS(String phone, String code,
      {String? fullName}) async {
    try {
      final response = await _supabase.functions.invoke(
        'verify-sms',
        body: {
          'phone': phone,
          'code': code,
          if (fullName != null) 'fullName': fullName,
        },
      );

      if (response.status != 200) {
        final error = response.data['error'] ?? '인증 확인 실패';
        throw Exception(error);
      }

      return Map<String, dynamic>.from(response.data);
    } on FunctionException catch (e) {
      _handleFunctionException(e);
      rethrow; // Should not reach here due to helper throwing
    }
  }

  void _handleFunctionException(FunctionException e) {
    if (e.details is Map) {
      final details = e.details as Map;
      if (details['error'] == 'account_exists') {
        throw AccountExistsException(
          message: details['message'] ?? '이미 가입된 전화번호입니다.',
          maskedEmail: details['masked_email'],
          fullName: details['full_name'],
        );
      }
      final error = details['message'] ?? details['error'] ?? '서버 오류가 발생했습니다.';
      throw Exception(error);
    }
    throw Exception(e.toString());
  }

  // 성도의 등반 진행도 (출석 횟수) 조회
  Future<int> getMemberClimbingProgress(
      String directoryMemberId, String groupId) async {
    final response = await _supabase
        .from('attendance')
        .select('id')
        .eq('directory_member_id', directoryMemberId)
        .eq('group_id', groupId)
        .eq('status', 'present');

    return (response as List).length;
  }

  // 그룹 정보 업데이트 (이름, 새가족 등반 기준 등)
  Future<void> updateGroup(String groupId, Map<String, dynamic> data) async {
    await _supabase.from('groups').update(data).eq('id', groupId);
  }

  // 일요일로 스냅 (weeks 테이블과 동일 규칙)
  String _snapToSundayStr(DateTime date) {
    final sunday = date.subtract(Duration(days: date.weekday % 7));
    return '${sunday.year}-${sunday.month.toString().padLeft(2, '0')}-${sunday.day.toString().padLeft(2, '0')}';
  }

  Future<NoMeetingDayModel?> getNoMeetingDay(
      String departmentId, DateTime weekDate) async {
    if (departmentId.isEmpty) return null;
    final dateStr = _snapToSundayStr(weekDate);
    final response = await _supabase
        .from('no_meeting_days')
        .select()
        .eq('department_id', departmentId)
        .eq('week_date', dateStr)
        .maybeSingle();
    if (response == null) return null;
    return NoMeetingDayModel.fromJson(response);
  }

  Future<void> setNoMeetingDay({
    required String departmentId,
    required DateTime weekDate,
    required String reason,
    required String createdBy,
  }) async {
    final dateStr = _snapToSundayStr(weekDate);
    await _supabase.from('no_meeting_days').upsert({
      'department_id': departmentId,
      'week_date': dateStr,
      'reason': reason,
      'created_by': createdBy,
    });
  }

  Future<void> cancelNoMeetingDay(
      String departmentId, DateTime weekDate) async {
    final dateStr = _snapToSundayStr(weekDate);
    await _supabase
        .from('no_meeting_days')
        .delete()
        .eq('department_id', departmentId)
        .eq('week_date', dateStr);
  }

  Future<List<NoMeetingDayModel>> getNoMeetingDaysInMonth(
      String departmentId, int year, int month) async {
    if (departmentId.isEmpty) return [];
    final startStr = '$year-${month.toString().padLeft(2, '0')}-01';
    final lastDay = DateTime(year, month + 1, 0).day;
    final endStr =
        '$year-${month.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}';
    final response = await _supabase
        .from('no_meeting_days')
        .select()
        .eq('department_id', departmentId)
        .gte('week_date', startStr)
        .lte('week_date', endStr);
    return (response as List)
        .map((e) => NoMeetingDayModel.fromJson(e))
        .toList();
  }
}
