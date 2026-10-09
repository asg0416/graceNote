import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

Map<String, dynamic> _canonicalLifecycleRow({required bool active}) => {
      'membership_id': 'membership-a',
      'legacy_member_directory_id': null,
      'person_id': 'person-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'group_id': 'group-a',
      'group_name': '합성 조',
      'display_name': '합성 성도',
      'full_name': '합성 성도',
      'phone': '010-0000-0000',
      'normalized_phone': '01000000000',
      'role': 'member',
      'role_in_group': 'member',
      'status': active ? 'active' : 'inactive',
      'membership_state': active ? 'current' : 'ended',
      'is_current': active,
      'is_active': active,
      'starts_at': '2026-01-01T00:00:00+09:00',
      'ends_at': active ? null : '2026-09-09T12:00:00+09:00',
    };

void main() {
  for (final activate in [false, true]) {
    test('소속 활성 $activate 변경은 사람과 부서를 명시한다', () async {
      var changed = false;
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((request) async {
        Object data;
        if (request.url.path
            .endsWith('/rpc/set_person_department_active_status')) {
          expect(jsonDecode(request.body), {
            'p_person_id': 'person-a',
            'p_church_id': 'church-a',
            'p_department_id': 'department-a',
            'p_is_active': activate,
          });
          changed = true;
          data = []; // Canonical-only people have no legacy return pointer.
        } else if (request.url.path
            .endsWith('/person_department_directory_read')) {
          final active = changed ? activate : !activate;
          data = [
            {
              'membership_id': 'membership-a',
              'person_id': 'person-a',
              'church_id': 'church-a',
              'department_id': 'department-a',
              'group_id': 'group-a',
              'group_name': '합성 조',
              'display_name': '합성 성도',
              'full_name': '합성 성도',
              'status': active ? 'active' : 'inactive',
              'membership_state': active ? 'current' : 'ended',
              'is_current': active,
              'is_active': active,
              'role': 'member',
              'legacy_member_directory_id': null,
            }
          ];
        } else {
          fail('Unexpected request: ${request.url.path}');
        }
        return http.Response(jsonEncode(data), 200,
            headers: {'content-type': 'application/json'}, request: request);
      }));
      addTearDown(client.dispose);
      await GraceNoteRepository(client: client)
          .toggleMemberActivation('membership-a', activate);
      expect(changed, isTrue);
    });
  }

  test('조원 삭제는 선택 membership만 canonical writer로 비활성화한다', () async {
    final calls = <String>[];
    Map<String, dynamic>? rpcPayload;
    var deactivated = false;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      final path = request.url.path;
      calls.add(path);
      final Object data;
      if (path.endsWith('/person_department_directory_read')) {
        final legacyFilter =
            request.url.queryParameters['legacy_member_directory_id'] ?? '';
        data = legacyFilter.isNotEmpty
            ? <Map<String, dynamic>>[]
            : [_canonicalLifecycleRow(active: !deactivated)];
      } else if (path.endsWith('/rpc/upsert_canonical_person_membership')) {
        rpcPayload = jsonDecode(request.body) as Map<String, dynamic>;
        deactivated = true;
        data = [_canonicalLifecycleRow(active: false)];
      } else {
        fail('Unexpected request: $path');
      }
      return http.Response(jsonEncode(data), 200,
          headers: {'content-type': 'application/json'}, request: request);
    }));
    addTearDown(client.dispose);

    await GraceNoteRepository(client: client)
        .deleteDirectoryMember('membership-a');

    expect(rpcPayload?['p_membership_id'], 'membership-a');
    expect(rpcPayload?['p_person_id'], 'person-a');
    expect(rpcPayload?['p_group_id'], 'group-a');
    expect(rpcPayload?['p_is_active'], isFalse);
    expect(rpcPayload?['p_update_person_basics'], isFalse);
    expect(rpcPayload?['p_update_department_details'], isFalse);
    expect(rpcPayload?['p_starts_at'], isNull);
    expect(rpcPayload?['p_ends_at'], isNull);
    expect(
        calls.any((path) =>
            path.endsWith('/rpc/set_person_department_active_status')),
        isFalse);
    expect(calls, everyElement(isNot(contains('/member_directory'))));
    expect(calls, everyElement(isNot(contains('/memberships'))));
  });
}
