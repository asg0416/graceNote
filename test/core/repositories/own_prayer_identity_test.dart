import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

void main() {
  test(
      'Own history uses a caller-bound RPC without name/contact/directory lookup',
      () async {
    var calls = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      calls++;
      expect(request.url.path, '/rest/v1/rpc/get_own_person_prayer_history');
      expect(request.method, 'POST');
      expect(jsonDecode(request.body), <String, dynamic>{});
      return http.Response(
          jsonEncode([
            {
              'id': 'old-church-prayer',
              'weeks': {'week_date': '2026-09-06'},
              'recorded_group_name': '이전 조'
            }
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'});
    }));
    final rows =
        await GraceNoteRepository(client: client).getOwnPrayerHistory();
    expect(rows.single['id'], 'old-church-prayer');
    expect(calls, 1);
    await client.dispose();
  });

  test('Own history errors never retry a name or phone legacy match', () async {
    var calls = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      calls++;
      return http.Response(
          jsonEncode(
              {'message': 'Account deletion is processing.', 'code': '42501'}),
          403,
          request: request,
          headers: {'content-type': 'application/json'});
    }));
    await expectLater(GraceNoteRepository(client: client).getOwnPrayerHistory(),
        throwsA(isA<PostgrestException>()));
    expect(calls, 1);
    await client.dispose();
  });
}
