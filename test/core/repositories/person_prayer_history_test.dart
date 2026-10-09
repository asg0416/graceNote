import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

void main() {
  test('Prayer history resolves identity from the canonical directory view',
      () async {
    final requests = <Uri>[];
    final canonical = {
      'membership_id': 'membership-a',
      'legacy_member_directory_id': 'directory-a',
      'person_id': 'person-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'group_id': 'group-a',
      'group_name': '조 A',
      'display_name': '합성 성도',
      'is_current': true,
      'is_active': true,
    };
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        final data = switch (table) {
          'person_department_directory_read' => [canonical],
          'prayer_entries' => [
              {
                'id': 'historical-prayer',
                'person_id': 'person-a',
                'directory_member_id': 'directory-a',
                'recorded_department_id': 'department-a',
                'recorded_group_id': 'group-a',
                'status': 'published',
              }
            ],
          'groups' => [],
          _ => throw StateError('Unexpected query: $table'),
        };
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await GraceNoteRepository(client: client)
        .getMemberPrayerHistory('directory-a', page: 1, pageSize: 10);

    expect(result.single['id'], 'historical-prayer');
    final query = requests
        .firstWhere((uri) => uri.path.endsWith('/prayer_entries'))
        .queryParameters;
    expect(query['weeks.church_id'], 'eq.church-a');
    expect(query['status'], 'eq.published');
    expect(query['person_id'], 'eq.person-a');
    expect(query['offset'], '10');
    expect(query['limit'], '10');
    expect(query['select'], isNot(contains('member_directory')));
    expect(
        requests.any((uri) => uri.path.endsWith('/member_directory')), isFalse);
  });

  for (final active in [true, false]) {
    test(
        'History spans multiple ${active ? "current" : "ended"} memberships of one person',
        () async {
      final requests = <Uri>[];
      final rows = [
        _membership('a', active: active),
        _membership('b', active: active),
      ];
      final client = _historyClient(rows, requests);
      addTearDown(client.dispose);
      final result = await GraceNoteRepository(client: client)
          .getMemberPrayerHistory('directory-a', page: 0, pageSize: 15);
      expect(result.map((row) => row['id']), ['prayer-a', 'prayer-b']);
      final query = requests
          .singleWhere((uri) => uri.path.endsWith('/prayer_entries'))
          .queryParameters;
      expect(query['person_id'], 'eq.person-a');
      expect(query['weeks.church_id'], 'eq.church-a');
      expect(query['status'], 'eq.published');
      expect(query['group_id'], isNull);
      expect(query['membership_id'], isNull);
      expect(query['directory_member_id'], isNull);
      expect(query['limit'], '15');
    });
  }

  for (final conflict in ['person_id', 'church_id']) {
    test('History refuses ambiguous $conflict instead of guessing', () async {
      final requests = <Uri>[];
      final client = _historyClient([
        _membership('a'),
        {..._membership('b'), conflict: 'different-identity'},
      ], requests);
      addTearDown(client.dispose);
      final result = await GraceNoteRepository(client: client)
          .getMemberPrayerHistory('directory-a');
      expect(result, isEmpty);
      expect(
          requests.any((uri) => uri.path.endsWith('/prayer_entries')), isFalse);
    });
  }

  test(
      'Member management resolves the selected group without weakening unscoped selection',
      () async {
    final requests = <Uri>[];
    final client =
        _historyClient([_membership('a'), _membership('b')], requests);
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);
    expect(await repository.getDirectoryMember('directory-a'), isNull);
    final member = await repository.getDirectoryMember('directory-a',
        departmentId: 'department-a', groupId: 'group-b');
    expect(member?['membership_id'], 'membership-b');
    expect(member?['person_id'], 'person-a');
    expect(
        await repository.getDirectoryMember('directory-a',
            departmentId: 'other-department', groupId: 'group-b'),
        isNull);
  });

  test('Prayer history stops when the canonical identity is unavailable',
      () async {
    final requests = <Uri>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        expect(table, 'person_department_directory_read');
        return http.Response(
          '[]',
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await GraceNoteRepository(client: client)
        .getMemberPrayerHistory('directory-a');

    expect(result, isEmpty);
    expect(requests, hasLength(2));
  });
}

Map<String, dynamic> _membership(String suffix, {bool active = true}) => {
      'membership_id': 'membership-$suffix',
      'legacy_member_directory_id': 'directory-a',
      'person_id': 'person-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'group_id': 'group-$suffix',
      'group_name': '합성 조 $suffix',
      'display_name': '합성 성도',
      'is_current': active,
      'is_active': active,
    };

SupabaseClient _historyClient(
        List<Map<String, dynamic>> rows, List<Uri> requests) =>
    SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        final data = switch (table) {
          'person_department_directory_read' => rows,
          'prayer_entries' => [
              for (final suffix in ['a', 'b'])
                {
                  'id': 'prayer-$suffix',
                  'person_id': 'person-a',
                  'directory_member_id': 'directory-a',
                  'recorded_department_id': 'department-a',
                  'recorded_group_id': 'group-$suffix',
                  'status': 'published',
                }
            ],
          'groups' => [],
          _ => throw StateError('Unexpected query: $table'),
        };
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
    );
