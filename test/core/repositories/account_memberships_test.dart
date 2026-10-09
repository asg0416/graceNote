import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/account_memberships.dart';

void main() {
  for (final situation in [
    'current',
    'graduated',
    'no-person',
    'no-church',
    'error',
    'other-church',
    'other-person'
  ]) {
    test('canonical account membership: $situation', () async {
      final calls = <String>[];
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        calls.add(table);
        Object data;
        if (table == 'profiles') {
          data = [
            {
              'person_id': situation == 'no-person' ? null : 'person-a',
              'church_id': situation == 'no-church' ? null : 'church-a'
            }
          ];
        } else if (table == 'memberships') {
          // The composite church FK is also exposed by PostgREST. Select the
          // intended relationship explicitly instead of an ambiguous embed.
          expect(request.url.queryParameters['select'],
              contains('groups!memberships_group_id_fkey('));
          expect(request.url.queryParameters['person_id'], 'eq.person-a');
          expect(request.url.queryParameters['church_id'], 'eq.church-a');
          if (situation == 'error') {
            return http.Response(
                jsonEncode(
                    {'message': 'synthetic read error', 'code': '42501'}),
                403,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          data = situation == 'graduated'
              ? []
              : [
                  {
                    'id': 'membership-a',
                    'person_id':
                        situation == 'other-person' ? 'person-b' : 'person-a',
                    'church_id':
                        situation == 'other-church' ? 'church-b' : 'church-a',
                    'department_id': 'department-a',
                    'group_id': 'group-a',
                    'role': 'leader',
                    'status': 'active',
                    'starts_at': '2026-01-01',
                    'ends_at': null,
                    'groups': {
                      'church_id': 'church-a',
                      'department_id': 'department-a',
                      'name': 'A'
                    },
                  }
                ];
        } else {
          throw StateError('Legacy fallback must not be called: $table');
        }
        return http.Response(jsonEncode(data), 200,
            request: request, headers: {'content-type': 'application/json'});
      }));
      addTearDown(client.dispose);
      if (situation == 'error') {
        await expectLater(fetchAccountMembershipRows(client, 'account-a'),
            throwsA(isA<PostgrestException>()));
      } else {
        final rows = await fetchAccountMembershipRows(client, 'account-a');
        expect(rows.length, situation == 'current' ? 1 : 0);
        if (rows.isNotEmpty) {
          expect(rows.single['id'], 'membership-a');
          expect(rows.single['role'], 'leader');
        }
      }
      expect(calls, isNot(contains('group_members')));
    });
  }
}
