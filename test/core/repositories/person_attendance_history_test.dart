import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

void main() {
  for (final departmentDetail in [false, true]) {
    test(
        'Person-only attendance survives ${departmentDetail ? 'department' : 'group'} history lookup',
        () async {
      final requests = <Uri>[];
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        final rows = switch (table) {
          'weeks' => [
              {'week_date': '2026-09-06'}
            ],
          'groups' => [
              {'id': 'group-a', 'name': 'A', 'is_active': true}
            ],
          'attendance' => [
              {
                'id': 'attendance-person',
                'person_id': 'person-a',
                'directory_member_id': null,
                'group_id': 'group-a',
                'status': 'present'
              },
              {
                'id': 'attendance-legacy',
                'person_id': 'person-b',
                'directory_member_id': 'directory-b',
                'group_id': 'group-a',
                'status': 'absent'
              },
            ],
          'person_department_directory_read' => [
              {
                'membership_id': 'membership-b',
                'legacy_member_directory_id': 'directory-b',
                'person_id': 'person-b',
                'department_id': 'department-a',
                'group_id': 'group-a',
                'display_name': '합성 교인',
                'group_name': 'A',
                'role_in_group': 'member',
                'status': 'active',
              }
            ],
          'member_directory' => [
              {
                'id': 'directory-b',
                'person_id': 'person-b',
                'full_name': '합성 교인',
                'group_name': 'A'
              }
            ],
          'prayer_entries' ||
          'regrouping_seasons' ||
          'group_week_record_submissions' ||
          'memberships' =>
            <Map<String, dynamic>>[],
          _ => throw StateError('Unexpected request: ${request.url.path}'),
        };
        return http.Response(jsonEncode(rows), 200,
            request: request, headers: {'content-type': 'application/json'});
      }));
      addTearDown(client.dispose);
      final repository = GraceNoteRepository(client: client);
      if (departmentDetail) {
        final result = await repository.getDepartmentWeeklyAttendanceDetails(
            'department-a', 'week-a');
        final attendanceRequest = requests.singleWhere(
          (uri) => uri.path.endsWith('/attendance'),
        );
        expect(attendanceRequest.queryParameters['week_id'], 'eq.week-a');
        expect(
          attendanceRequest.queryParameters['or'],
          '(group_id.in.(group-a),recorded_group_id.in.(group-a))',
        );
        final group = (result['groups'] as List).single as Map;
        expect(group['present_count'], 1);
        expect(group['total_count'], 2);
        final members = group['members'] as List;
        expect(members.first['person_id'], 'person-a');
        expect(members.last['person_id'], 'person-b');
      } else {
        final result = await repository
            .getWeeklyData('group-a', 'week-a', preloadedMembers: []);
        final attendance = result['attendance'] as List;
        expect(attendance.length, 2);
        expect(attendance.first['person_id'], 'person-a');
        expect(attendance.first['directory_member_id'], isNull);
        expect(attendance.last['member_directory']['full_name'], '합성 교인');
      }
      if (!departmentDetail) {
        expect(
          requests.any((uri) => uri.path.endsWith('/weeks')),
          isFalse,
        );
        expect(
          requests.any((uri) => uri.path.endsWith('/member_directory')),
          isFalse,
        );
      }
      expect(requests.any((uri) => uri.path.endsWith('/member_profiles')),
          isFalse);
    });
  }
}
