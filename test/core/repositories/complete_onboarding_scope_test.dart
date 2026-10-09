import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

void main() {
  test('온보딩은 부서 가족 상세를 개인 프로필로 복사하지 않는다', () async {
    final requests = <http.Request>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        expect(request.url.path.split('/').last, 'profiles');
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        expect(payload['person_id'], 'person-a');
        expect(payload['department_id'], 'department-a');
        expect(payload.containsKey('family_id'), isFalse);
        expect(payload.containsKey('family_name'), isFalse);
        return http.Response(
          '[]',
          201,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    await GraceNoteRepository(client: client).completeOnboarding(
      profileId: 'profile-a',
      fullName: '합성 성도',
      churchId: 'church-a',
      groupId: 'group-a',
      phone: '010-0000-0000',
      matchedData: {
        'person_id': 'person-a',
        'department_id': 'department-a',
        'family_name': '부서 전용 가족 상세',
      },
    );

    expect(requests, hasLength(1));
  });
}
