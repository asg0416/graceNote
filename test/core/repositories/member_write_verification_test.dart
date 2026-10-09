import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';

Map<String, dynamic> _canonicalMember({
  String personId = 'person-a',
  String directoryId = 'directory-a',
  String groupName = '조 A',
}) {
  return {
    'membership_id': 'membership-a',
    'legacy_member_directory_id': directoryId,
    'person_id': personId,
    'church_id': 'church-a',
    'department_id': 'department-a',
    'group_id': 'group-a',
    'group_name': groupName,
    'profile_id': null,
    'display_name': '합성 성도',
    'full_name': '합성 성도',
    'phone': '010-0000-0000',
    'normalized_phone': '01000000000',
    'role': 'member',
    'role_in_group': 'member',
    'family_name': '합성 가족',
    'spouse_name': '합성 배우자',
    'children_info': '합성 자녀',
    'notes': '합성 메모',
    'birth_date': '1980-01-01',
    'wedding_anniversary': '2010-01-01',
    'avatar_url': 'https://example.invalid/avatar.png',
    'is_current': true,
    'is_active': true,
    'status': 'active',
  };
}

void main() {
  test('성도 저장 확인은 canonical view의 사람·소속 행을 사용한다', () async {
    final directory = {
      'person_id': 'person-a',
      'church_id': 'church-a',
      'department_id': 'department-a',
      'full_name': '합성 성도',
      'group_name': '조 A',
      'is_active': true,
    };
    final calls = <String>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        calls.add(path);
        expect(path.contains('member_profiles'), isFalse);
        final Object data;
        if (path.endsWith('/groups')) {
          expect(request.url.queryParameters['church_id'], 'eq.church-a');
          expect(
              request.url.queryParameters['department_id'], 'eq.department-a');
          expect(request.url.queryParameters['name'], 'eq.조 A');
          data = [
            {'id': 'group-a'},
          ];
        } else if (path.endsWith('/rpc/upsert_canonical_person_membership')) {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          expect(payload['p_membership_id'], isNull);
          expect(payload['p_group_id'], 'group-a');
          data = [_canonicalMember()];
        } else if (path.endsWith('/person_department_directory_read')) {
          data = [_canonicalMember()];
        } else {
          fail('Unexpected request: $path');
        }
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    await GraceNoteRepository(client: client).addDirectoryMember(directory);

    expect(calls, hasLength(4));
    expect(calls, everyElement(isNot(contains('/member_directory'))));
    expect(calls, everyElement(isNot(contains('/memberships'))));
  });

  test('canonical view에서 저장 결과가 사라지면 쓰기 성공으로 처리하지 않는다', () async {
    final calls = <String>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        calls.add(request.url.path);
        final data =
            request.url.path.endsWith('/rpc/upsert_canonical_person_membership')
                ? [_canonicalMember()]
                : <Map<String, dynamic>>[];
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      GraceNoteRepository(client: client).addDirectoryMember({
        'church_id': 'church-a',
        'department_id': 'department-a',
        'group_id': 'group-a',
        'full_name': '합성 성도',
      }),
      throwsA(predicate(
          (error) => error.toString().contains('저장한 성도를 다시 확인하지 못했습니다'))),
    );
    expect(calls, hasLength(3));
  });

  test('성도 수정은 canonical 현재 소속을 기존 값으로 병합하고 legacy 조회를 하지 않는다', () async {
    final calls = <String>[];
    Map<String, dynamic>? rpcPayload;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        calls.add(path);
        final Object data;
        if (path.endsWith('/person_department_directory_read')) {
          final legacyFilter =
              request.url.queryParameters['legacy_member_directory_id'] ?? '';
          data = legacyFilter.contains('membership-a')
              ? <Map<String, dynamic>>[]
              : [_canonicalMember()];
        } else if (path.endsWith('/rpc/upsert_canonical_person_membership')) {
          rpcPayload = jsonDecode(request.body) as Map<String, dynamic>;
          data = [_canonicalMember()];
        } else {
          fail('Unexpected request: $path');
        }
        return http.Response(
          jsonEncode(data),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    await GraceNoteRepository(client: client).updateDirectoryMember(
      'membership-a',
      {'full_name': '변경된 성도'},
    );

    expect(rpcPayload?['p_membership_id'], 'membership-a');
    expect(rpcPayload?['p_person_id'], 'person-a');
    expect(rpcPayload?['p_church_id'], 'church-a');
    expect(rpcPayload?['p_department_id'], 'department-a');
    expect(rpcPayload?['p_group_id'], 'group-a');
    expect(rpcPayload?['p_full_name'], '변경된 성도');
    expect(rpcPayload?['p_phone'], '01000000000');
    expect(rpcPayload?['p_birth_date'], '1980-01-01');
    expect(rpcPayload?['p_wedding_anniversary'], '2010-01-01');
    expect(rpcPayload?['p_avatar_url'], 'https://example.invalid/avatar.png');
    expect(rpcPayload?['p_family_name'], '합성 가족');
    expect(rpcPayload?['p_spouse_name'], '합성 배우자');
    expect(rpcPayload?['p_children_info'], '합성 자녀');
    expect(rpcPayload?['p_notes'], '합성 메모');
    expect(rpcPayload?['p_update_person_basics'], isTrue);
    expect(rpcPayload?['p_update_department_details'], isFalse);
    expect(rpcPayload?['p_is_active'], isNull);
    expect(rpcPayload?['p_starts_at'], isNull);
    expect(rpcPayload?['p_ends_at'], isNull);
    expect(
        calls.where(
            (path) => path.endsWith('/person_department_directory_read')),
        hasLength(4));
    expect(calls, everyElement(isNot(contains('/member_directory'))));
  });

  test('조 이름이 교회·부서 안에서 중복되면 canonical 저장을 거부한다', () async {
    final calls = <String>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final path = request.url.path;
        calls.add(path);
        if (path.endsWith('/groups')) {
          expect(request.url.queryParameters['church_id'], 'eq.church-a');
          expect(
              request.url.queryParameters['department_id'], 'eq.department-a');
          expect(request.url.queryParameters['name'], 'eq.조 A');
          return http.Response(
            jsonEncode([
              {'id': 'group-a'},
              {'id': 'group-b'},
            ]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        fail('Unexpected request: $path');
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      GraceNoteRepository(client: client).addDirectoryMember({
        'church_id': 'church-a',
        'department_id': 'department-a',
        'full_name': '합성 성도',
        'group_name': '조 A',
      }),
      throwsA(isA<StateError>()),
    );
    expect(
        calls.where(
            (path) => path.endsWith('/rpc/upsert_canonical_person_membership')),
        isEmpty);
  });
}
