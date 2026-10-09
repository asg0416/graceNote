import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

Map<String, dynamic> _canonicalMember({
  required String membershipId,
  required String? legacyDirectoryId,
  required String personId,
  required String displayName,
  String status = 'active',
  String startsAt = '2025-01-05',
  String? endsAt,
  bool isActive = true,
}) {
  return {
    'membership_id': membershipId,
    'legacy_member_directory_id': legacyDirectoryId,
    'person_id': personId,
    'church_id': 'church-a',
    'department_id': 'department-a',
    'department_name': '부서 A',
    'group_id': 'group-a',
    'group_name': '조 A',
    'profile_id': null,
    'display_name': displayName,
    'full_name': displayName,
    'phone': null,
    'normalized_phone': null,
    'role': 'member',
    'role_in_group': 'member',
    'status': status,
    'membership_state': status == 'ended' ? 'ended' : 'current',
    'is_current': status != 'ended',
    'is_dormant': false,
    'is_ended': status == 'ended',
    'is_scheduled': false,
    'is_active': isActive,
    'starts_at': startsAt,
    'ends_at': endsAt,
    'joined_at': startsAt,
    'left_at': endsAt,
    'family_name': displayName.substring(0, 1),
    'spouse_name': null,
    'children_info': null,
    'notes': null,
    'birth_date': null,
    'wedding_anniversary': null,
    'avatar_url': null,
    'is_linked': false,
  };
}

Map<String, dynamic> _group() => {
      'id': 'group-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'name': '조 A',
      'is_active': true,
      'active_from': '2020-01-01',
      'ended_at': null,
    };

void main() {
  for (final season in [true, false]) {
    test(
        'canonical roster keeps person and period with hidden account: $season',
        () async {
      final calls = <String>[];
      final canonical = _canonicalMember(
        membershipId: 'membership-a',
        legacyDirectoryId: 'directory-a',
        personId: 'person-a',
        displayName: 'Historical member',
        status: 'ended',
        endsAt: '2025-12-28',
        isActive: false,
      );
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        calls.add(table);
        final Object data = switch (table) {
          'groups' => _group(),
          'regrouping_seasons' => season
              ? [
                  {'id': 'season-a'}
                ]
              : [],
          'regrouping_plan_groups' => [
              {
                'id': 'plan-a',
                'source_group_id': 'group-a',
                'name': '조 A',
                'starts_week_date': '2025-01-05',
                'ends_week_date': '2025-12-28',
                'plan_status': 'active',
              }
            ],
          'regrouping_plan_assignments' => [
              {
                'id': 'assignment-a',
                'person_id': 'person-a',
                'source_member_directory_id': 'directory-a',
                'role_in_group': 'member',
                'starts_week_date': '2025-01-05',
                'ends_week_date': '2025-12-28',
              }
            ],
          'memberships' => [
              {
                'id': 'membership-a',
                'person_id': 'person-a',
                'legacy_member_directory_id': 'directory-a',
                'role': 'member',
                'status': 'ended',
                'starts_at': '2025-01-05',
                'ends_at': '2025-12-28',
              }
            ],
          'person_department_directory_read' => [canonical],
          'profiles' => [],
          _ => throw StateError('Unexpected query: $table'),
        };
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }));

      final rows = await GraceNoteRepository(client: client)
          .getGroupMembers('group-a', weekDate: DateTime(2025, 6, 1));

      expect(rows, hasLength(1));
      expect(rows.single['person_id'], 'person-a');
      expect(rows.single['id'], 'directory-a');
      expect(rows.single['legacy_member_directory_id'], 'directory-a');
      expect(rows.single['full_name'], 'Historical member');
      expect(rows.single['is_active'], false);
      expect(rows.single['profile_id'], isNull);
      expect(rows.single['membership_id'], 'membership-a');
      expect(calls, isNot(contains('member_directory')));
      expect(calls, isNot(contains('member_profiles')));
      await client.dispose();
    });
  }

  for (final samePerson in [true, false]) {
    test('canonical roster links accounts by person only: $samePerson',
        () async {
      final calls = <Uri>[];
      final canonical = _canonicalMember(
        membershipId: 'membership-a',
        legacyDirectoryId: 'directory-a',
        personId: 'person-a',
        displayName: '동명이인',
      );
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        calls.add(request.url);
        final table = request.url.path.split('/').last;
        final Object data = switch (table) {
          'groups' => _group(),
          'memberships' => [
              {
                'id': 'membership-a',
                'person_id': 'person-a',
                'legacy_member_directory_id': 'directory-a',
                'role': 'member',
                'status': 'active',
                'starts_at': '2020-01-01',
                'ends_at': null,
              }
            ],
          'person_department_directory_read' => [canonical],
          'profiles' => [
              {
                'id': 'account-a',
                'person_id': samePerson ? 'person-a' : 'person-b',
                'full_name': '동명이인',
              }
            ],
          _ => throw StateError('Unexpected legacy or unscoped query: $table'),
        };
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }));

      final rows = await GraceNoteRepository(client: client).getGroupMembers(
        'group-a',
      );

      expect(rows, hasLength(1));
      expect(rows.single['person_id'], 'person-a');
      expect(rows.single['profile_id'], samePerson ? 'account-a' : null);
      expect(
          calls.any((uri) => uri.path.endsWith('member_directory')), isFalse);
      expect(calls.any((uri) => uri.path.endsWith('member_profiles')), isFalse);
      await client.dispose();
    });
  }

  test('missing legacy id remains addressable and old periods do not duplicate',
      () async {
    final calls = <String>[];
    final oldPeriod = _canonicalMember(
      membershipId: 'membership-old',
      legacyDirectoryId: 'directory-old',
      personId: 'person-a',
      displayName: '이전 기간',
      status: 'ended',
      startsAt: '2025-01-05',
      endsAt: '2025-05-25',
      isActive: false,
    );
    final currentPeriod = _canonicalMember(
      membershipId: 'membership-current',
      legacyDirectoryId: null,
      personId: 'person-a',
      displayName: '현재 기간',
      startsAt: '2025-05-26',
    );
    final secondMember = _canonicalMember(
      membershipId: 'membership-b',
      legacyDirectoryId: null,
      personId: 'person-b',
      displayName: '새 성도',
      startsAt: '2025-01-05',
    );
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      final table = request.url.path.split('/').last;
      calls.add(table);
      final Object data = switch (table) {
        'groups' => _group(),
        'regrouping_seasons' => [],
        'memberships' => [
            {
              'id': 'membership-old',
              'person_id': 'person-a',
              'legacy_member_directory_id': 'directory-old',
              'role': 'member',
              'status': 'ended',
              'starts_at': '2025-01-05',
              'ends_at': '2025-05-25',
            },
            {
              'id': 'membership-current',
              'person_id': 'person-a',
              'legacy_member_directory_id': null,
              'role': 'member',
              'status': 'active',
              'starts_at': '2025-05-26',
              'ends_at': null,
            },
            {
              'id': 'membership-b',
              'person_id': 'person-b',
              'legacy_member_directory_id': null,
              'role': 'member',
              'status': 'active',
              'starts_at': '2025-01-05',
              'ends_at': null,
            },
          ],
        'person_department_directory_read' => [
            oldPeriod,
            currentPeriod,
            secondMember
          ],
        'profiles' => [],
        _ => throw StateError('Unexpected query: $table'),
      };
      return http.Response(jsonEncode(data), 200,
          request: request, headers: {'content-type': 'application/json'});
    }));

    final rows = await GraceNoteRepository(client: client).getGroupMembers(
      'group-a',
      weekDate: DateTime(2025, 6, 1),
    );

    expect(rows, hasLength(2));
    expect(rows.where((row) => row['person_id'] == 'person-a'), hasLength(1));
    final current = rows.firstWhere((row) => row['person_id'] == 'person-a');
    expect(current['membership_id'], 'membership-current');
    expect(current['id'], 'membership-current');
    expect(current['legacy_member_directory_id'], isNull);
    expect(
        rows.any((row) => row['membership_id'] == 'membership-old'), isFalse);
    expect(calls, isNot(contains('member_directory')));
    await client.dispose();
  });

  test('future season roster is empty before its effective week', () async {
    final calls = <String>[];
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      final table = request.url.path.split('/').last;
      calls.add(table);
      final Object data = switch (table) {
        'groups' => _group(),
        'regrouping_seasons' => [
            {'id': 'season-future'}
          ],
        'regrouping_plan_groups' => [
            {
              'id': 'plan-future',
              'source_group_id': 'group-a',
              'name': '조 A',
              'starts_week_date': '2025-07-06',
              'ends_week_date': null,
              'plan_status': 'active',
            }
          ],
        _ => throw StateError('Unexpected pre-season query: $table'),
      };
      return http.Response(jsonEncode(data), 200,
          request: request, headers: {'content-type': 'application/json'});
    }));

    final rows = await GraceNoteRepository(client: client).getGroupMembers(
      'group-a',
      weekDate: DateTime(2025, 6, 29),
    );

    expect(rows, isEmpty);
    expect(calls, isNot(contains('member_directory')));
    expect(calls, isNot(contains('person_department_directory_read')));
    await client.dispose();
  });
}
