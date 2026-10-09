import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test(
      'department prayer display uses canonical people/details without a legacy embedded join',
      () async {
    final requests = <Uri>[];
    final groups = [
      {
        'id': 'group-a',
        'name': 'A조',
        'color_hex': '#111111',
        'is_new_member_group': false,
        'climbing_threshold': null,
        'is_active': true,
        'created_at': '2020-01-01T00:00:00Z',
        'active_from': '2020-01-01',
        'ended_at': null,
      },
      {
        'id': 'group-b',
        'name': 'B조',
        'color_hex': '#222222',
        'is_new_member_group': false,
        'climbing_threshold': null,
        'is_active': true,
        'created_at': '2020-01-01T00:00:00Z',
        'active_from': '2020-01-01',
        'ended_at': null,
      },
    ];
    final canonicalRows = [
      {
        'membership_id': 'membership-a',
        'legacy_member_directory_id': 'legacy-a',
        'person_id': 'person-a',
        'church_id': 'church-a',
        'department_id': 'department-a',
        'department_name': '청년부',
        'group_id': 'group-a',
        'group_name': 'A조',
        'profile_id': 'profile-a',
        'display_name': '정본 A',
        'role': 'member',
        'role_in_group': 'member',
        'status': 'active',
        'membership_state': 'current',
        'is_active': true,
        'starts_at': '2020-01-01T00:00:00Z',
        'ends_at': null,
        'family_name': 'A 가족',
        'spouse_name': 'A 배우자',
        'children_info': 'A 자녀',
        'notes': 'A 메모',
        'birth_date': '1990-01-01',
        'wedding_anniversary': '2015-01-01',
        'avatar_url': 'https://example.invalid/a.png',
      },
      {
        // The same person has a historical detail row in another department.
        // The prayer's recorded_department_id must prevent this row leaking in.
        'membership_id': 'membership-a-old',
        'legacy_member_directory_id': 'legacy-a',
        'person_id': 'person-a',
        'church_id': 'church-a',
        'department_id': 'department-old',
        'department_name': '이전부서',
        'group_id': 'group-old',
        'group_name': '이전조',
        'profile_id': 'profile-a',
        'display_name': '정본 A',
        'role': 'member',
        'role_in_group': 'member',
        'status': 'ended',
        'membership_state': 'ended',
        'is_active': false,
        'starts_at': '2018-01-01T00:00:00Z',
        'ends_at': '2019-01-01T00:00:00Z',
        'family_name': '이전부서 가족',
        'spouse_name': '이전부서 배우자',
        'children_info': '이전부서 자녀',
        'notes': '이전부서 메모',
      },
      {
        'membership_id': 'membership-b',
        'legacy_member_directory_id': 'legacy-b',
        'person_id': 'person-b',
        'church_id': 'church-a',
        'department_id': 'department-a',
        'department_name': '청년부',
        'group_id': 'group-b',
        'group_name': 'B조',
        'profile_id': 'profile-b',
        'display_name': '정본 B',
        'role': 'member',
        'role_in_group': 'member',
        'status': 'active',
        'membership_state': 'current',
        'is_active': true,
        'starts_at': '2020-01-01T00:00:00Z',
        'ends_at': null,
        // The detail row is hidden by RLS in this fixture.
        'family_name': null,
        'spouse_name': null,
        'children_info': null,
        'notes': null,
      },
    ];

    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        if (table == 'member_directory') {
          throw StateError('legacy member_directory request: ${request.url}');
        }

        final responseBody = switch (table) {
          'weeks' => [
              {'week_date': '2026-09-06'}
            ],
          'groups' => groups,
          'prayer_entries' => [
              {
                'id': 'prayer-b',
                'week_id': 'week-a',
                'group_id': 'group-b',
                'directory_member_id': 'legacy-b',
                'person_id': 'person-b',
                'membership_id': null,
                'recorded_group_id': 'group-b',
                'recorded_department_id': 'department-a',
                'status': 'published',
                'content': 'B 기도',
                // An old embedded payload must not be used for details.
                'member_directory': {
                  'full_name': '오래된 이름',
                  'family_name': '노출되면 안 되는 정보',
                  'spouse_name': '노출되면 안 되는 배우자',
                },
                'created_at': '2026-09-06T02:00:00Z',
              },
              {
                'id': 'prayer-a',
                'week_id': 'week-a',
                'group_id': 'group-a',
                'directory_member_id': 'legacy-a',
                'person_id': 'person-a',
                'membership_id': null,
                'recorded_group_id': 'group-a',
                'recorded_department_id': 'department-a',
                'status': 'published',
                'content': 'A 기도',
                'created_at': '2026-09-06T01:00:00Z',
              },
            ],
          'person_department_directory_read' => canonicalRows,
          'regrouping_seasons' ||
          'group_week_record_submissions' =>
            <Map<String, dynamic>>[],
          _ => throw StateError('Unexpected request: ${request.url}'),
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
        .getDepartmentWeeklyData('department-a', 'week-a');
    final prayers = List<Map<String, dynamic>>.from(result['prayers']);

    expect(prayers.map((row) => row['id']), ['prayer-a', 'prayer-b']);
    final firstMember =
        prayers.first['member_directory'] as Map<String, dynamic>;
    expect(firstMember['full_name'], '정본 A');
    expect(firstMember['family_name'], 'A 가족');
    expect(firstMember['spouse_name'], 'A 배우자');
    // This fixture uses legacy ids only, so the display alias does not invent
    // a canonical membership id for a historical period.
    expect(firstMember['membership_id'], isNull);

    final secondMember =
        prayers.last['member_directory'] as Map<String, dynamic>;
    expect(secondMember['full_name'], '정본 B');
    expect(secondMember['family_name'], isNull);
    expect(secondMember['spouse_name'], isNull);
    expect(secondMember['phase2_member_source'],
        'person_department_directory_read');

    final prayerQuery =
        requests.firstWhere((uri) => uri.path.endsWith('/prayer_entries'));
    expect(prayerQuery.queryParameters['select'],
        isNot(contains('member_directory')));
    expect(
      requests.any((uri) => uri.path.endsWith('/member_directory')),
      isFalse,
    );
  });
}
