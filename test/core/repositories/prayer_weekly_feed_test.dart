import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('출석 전용 조회는 출석 요청만 보내고 기도·제출 현황을 조회하지 않는다', () async {
    final requests = <Uri>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        return http.Response(
          jsonEncode([
            {
              'id': 'attendance-a',
              'week_id': 'week-a',
              'group_id': 'group-a',
              'directory_member_id': 'directory-a',
              'status': 'present',
            }
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await GraceNoteRepository(client: client)
        .getGroupAttendanceForWeek('group-a', 'week-a');

    expect(result.single['status'], 'present');
    expect(requests, hasLength(1));
    expect(requests.single.path.split('/').last, 'attendance');
  });

  test('기도소식 조별 조회는 출석·주차·조원 명단 요청 없이 필요한 데이터만 읽는다', () async {
    final requests = <Uri>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        final responseBody = switch (table) {
          'prayer_entries' => [
              {
                'id': 'prayer-a',
                'week_id': 'week-a',
                'group_id': 'group-a',
                'author_id': 'author-a',
                'member_id': null,
                'content': '기도 제목',
                'status': 'published',
                'directory_member_id': 'directory-a',
                'person_id': 'person-a',
                'membership_id': 'membership-a',
                'recorded_group_id': 'group-a',
                'recorded_department_id': 'department-a',
                'created_at': '2026-09-13T01:00:00Z',
              }
            ],
          'group_week_record_submissions' => [
              {
                'prayer_submitted_at': '2026-09-13T02:00:00Z',
                'prayer_submission_kind': 'records',
                'submission_note': null,
              }
            ],
          'person_department_directory_read' => [
              {
                'membership_id': 'membership-a',
                'legacy_member_directory_id': 'directory-a',
                'person_id': 'person-a',
                'department_id': 'department-a',
                'group_id': 'group-a',
                'profile_id': 'profile-a',
                'display_name': '기도 작성자',
                'family_name': null,
                'spouse_name': null,
                'avatar_url': null,
              }
            ],
          'groups' => [
              {'id': 'group-a', 'name': '한 조', 'color_hex': '#123456'}
            ],
          _ => throw StateError('Unexpected query: ${request.url}'),
        };
        return http.Response(
          jsonEncode(responseBody),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await GraceNoteRepository(client: client)
        .getPrayerWeeklyFeed('group-a', 'week-a');

    expect(requests, hasLength(4));
    final tables = requests.map((uri) => uri.path.split('/').last).toSet();
    expect(
      tables,
      {
        'prayer_entries',
        'group_week_record_submissions',
        'person_department_directory_read',
        'groups',
      },
    );
    expect(tables, isNot(contains('attendance')));
    expect(tables, isNot(contains('weeks')));
    expect(tables, isNot(contains('profiles')));

    final prayers = List<Map<String, dynamic>>.from(result['prayers']);
    expect(prayers.single['member_directory']['full_name'], '기도 작성자');
    expect(
      (result['record_submission'] as Map)['prayer_submission_kind'],
      'records',
    );
  });
}
