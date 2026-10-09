import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

Map<String, dynamic> _canonicalRow() => {
      'membership_id': 'membership-a',
      'legacy_member_directory_id': 'directory-a',
      'person_id': 'person-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'group_id': 'group-a',
      'group_name': '조 A',
      'display_name': '정본 성도',
      'family_name': '정본 가족',
      'spouse_name': '정본 배우자',
      'is_current': true,
      'is_active': true,
      'status': 'active',
    };

void main() {
  test('getDirectoryMember returns canonical identity and legacy aliases',
      () async {
    final requests = <Uri>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        expect(request.url.path.split('/').last,
            'person_department_directory_read');
        return http.Response(
          jsonEncode([_canonicalRow()]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final member = await GraceNoteRepository(client: client)
        .getDirectoryMember('directory-a');

    expect(member?['id'], 'directory-a');
    expect(member?['membership_id'], 'membership-a');
    expect(member?['person_id'], 'person-a');
    expect(member?['full_name'], '정본 성도');
    expect(member?['family_name'], '정본 가족');
    expect(requests, hasLength(1));
  });

  test('saved prayers use public prayer fields and canonical enrichment',
      () async {
    final requests = <Uri>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request.url);
        final table = request.url.path.split('/').last;
        final Object data = switch (table) {
          'prayer_interactions' => [
              {
                'interaction_type': 'save',
                'prayer_entries': {
                  'id': 'prayer-a',
                  'person_id': 'person-a',
                  'directory_member_id': 'directory-a',
                  'recorded_department_id': 'department-a',
                  'recorded_group_id': 'group-a',
                  'status': 'published',
                  'content': '기도 내용',
                },
              }
            ],
          'groups' => [],
          'person_department_directory_read' => [_canonicalRow()],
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

    final saved =
        await GraceNoteRepository(client: client).getSavedPrayers('profile-a');

    final prayer = saved.single['prayer_entries'] as Map<String, dynamic>;
    final member = prayer['member_directory'] as Map<String, dynamic>;
    expect(member['full_name'], '정본 성도');
    expect(member['family_name'], '정본 가족');
    final prayerRequest =
        requests.firstWhere((uri) => uri.path.endsWith('/prayer_interactions'));
    expect(prayerRequest.queryParameters['select'],
        isNot(contains('member_directory')));
    expect(
        requests.any((uri) => uri.path.endsWith('/member_directory')), isFalse);
  });
}
