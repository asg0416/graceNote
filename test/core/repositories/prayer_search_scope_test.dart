import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

void main() {
  for (final term in [
    'normal',
    'name,or(status.eq.draft)',
    'quote" and \\ path'
  ]) {
    test('search retains recorded scope and quotes filter value: $term',
        () async {
      Uri? prayerQuery;
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        Object data;
        if (table == 'person_department_directory_read') {
          expect(request.url.queryParameters['church_id'], 'eq.church-a');
          expect(
              request.url.queryParameters['department_id'], 'eq.department-a');
          expect(request.url.queryParameters['group_id'], 'eq.group-a');
          data = [
            {
              'legacy_member_directory_id': 'directory-a',
              'person_id': 'person-a',
            }
          ];
        } else if (table == 'prayer_entries') {
          prayerQuery = request.url;
          data = [];
        } else {
          throw StateError('Unexpected legacy/active-group query: $table');
        }
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }));
      addTearDown(client.dispose);
      await GraceNoteRepository(client: client).searchPrayers(
          churchId: 'church-a',
          departmentId: 'department-a',
          groupId: 'group-a',
          date: DateTime(2025, 6, 1),
          searchTerm: term);
      final query = prayerQuery!.queryParameters;
      expect(query['select'], contains('weeks!inner'));
      expect(query['select'], isNot(contains('member_directory')));
      expect(query['weeks.church_id'], 'eq.church-a');
      expect(query['weeks.week_date'], 'eq.2025-06-01');
      expect(query['recorded_department_id'], 'eq.department-a');
      expect(query['recorded_group_id'], 'eq.group-a');
      expect(query['status'], 'eq.published');
      expect(query['or'],
          '(content.ilike.${jsonEncode('%$term%')},person_id.in.("person-a"),directory_member_id.in.("directory-a"))');
    });
  }

  test('empty current church never issues an unscoped query', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient(
            (request) async => throw StateError('No request expected')));
    addTearDown(client.dispose);
    expect(
        await GraceNoteRepository(client: client).searchPrayers(churchId: ''),
        isEmpty);
  });
}
