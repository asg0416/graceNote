import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:grace_note/features/joint_groups/data/weekly_joint_group_gateway.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';

void main() {
  const joint = WeeklyJointGroup(
    id: 'joint-1',
    churchId: 'church-1',
    departmentId: 'department-1',
    weekId: 'week-1',
    actingGroupId: 'group-a',
    sourceGroupId: 'group-b',
  );

  const member = WeeklyJointRosterMember(
    personId: 'person-b-1',
    membershipId: 'membership-b-1',
    directoryMemberId: 'directory-b-1',
    displayName: '김은혜',
    attendanceStatus: 'present',
    prayerContent: '기도 제목',
  );

  test('create uses the dedicated scoped RPC', () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/create_weekly_joint_group');
        expect(request.method, 'POST');
        expect(jsonDecode(request.body), {
          'p_church_id': 'church-1',
          'p_department_id': 'department-1',
          'p_week_id': 'week-1',
          'p_acting_group_id': 'group-a',
          'p_source_group_id': 'group-b',
        });
        return http.Response(
          jsonEncode([joint.toJson()]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await WeeklyJointGroupGateway(client).create(
      churchId: 'church-1',
      departmentId: 'department-1',
      weekId: 'week-1',
      actingGroupId: 'group-a',
      sourceGroupId: 'group-b',
    );
    expect(result.id, 'joint-1');
    expect(result.sourceGroupId, 'group-b');
  });

  test('acting and source group leaders can find the scoped agreement',
      () async {
    final participantFilters = <String?>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/rest/v1/weekly_joint_groups');
        participantFilters.add(request.url.queryParameters['or']);
        expect(request.url.queryParameters['week_id'], 'eq.week-1');
        expect(request.url.queryParameters['limit'], '2');
        return http.Response(
          jsonEncode([joint.toJson()]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final actingGroupResult =
        await WeeklyJointGroupGateway(client).findForGroupWeek(
      churchId: 'church-1',
      departmentId: 'department-1',
      weekId: 'week-1',
      groupId: 'group-a',
    );
    final sourceGroupResult =
        await WeeklyJointGroupGateway(client).findForGroupWeek(
      churchId: 'church-1',
      departmentId: 'department-1',
      weekId: 'week-1',
      groupId: 'group-b',
    );

    expect(actingGroupResult?.sourceGroupId, 'group-b');
    expect(sourceGroupResult?.actingGroupId, 'group-a');
    expect(
      participantFilters,
      [
        '(acting_group_id.eq.group-a,source_group_id.eq.group-a)',
        '(acting_group_id.eq.group-b,source_group_id.eq.group-b)',
      ],
    );
  });

  test('refuses to guess when a group participates in multiple agreements',
      () async {
    final secondJoint = {
      ...joint.toJson(),
      'id': 'joint-2',
      'acting_group_id': 'group-c',
      'source_group_id': 'group-a',
    };
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/weekly_joint_groups');
        return http.Response(
          jsonEncode([joint.toJson(), secondJoint]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      WeeklyJointGroupGateway(client).findForGroupWeek(
        churchId: 'church-1',
        departmentId: 'department-1',
        weekId: 'week-1',
        groupId: 'group-a',
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('source options stay in the same active service week', () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/groups');
        return http.Response(
          jsonEncode([
            {
              'id': 'group-b',
              'name': '샘물2조',
              'active_from': '2026-01-01',
              'ended_at': null,
            },
            {
              'id': 'group-ended',
              'name': '종료조',
              'active_from': '2026-01-01',
              'ended_at': '2026-09-05T14:59:59Z',
            },
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await WeeklyJointGroupGateway(client).loadSourceGroupOptions(
      churchId: 'church-1',
      departmentId: 'department-1',
      actingGroupId: 'group-a',
      weekDate: DateTime(2026, 9, 6),
    );
    expect(result.map((row) => row['id']), ['group-b']);
  });

  test('roster RPC returns source-group membership identities', () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/get_weekly_joint_group_roster');
        expect(request.body, '{"p_joint_group_id":"joint-1"}');
        return http.Response(
          jsonEncode([
            {
              'joint_group_id': 'joint-1',
              'week_id': 'week-1',
              'group_id': 'group-b',
              'person_id': member.personId,
              'membership_id': member.membershipId,
              'directory_member_id': member.directoryMemberId,
              'display_name': member.displayName,
              'role': 'member',
            },
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await WeeklyJointGroupGateway(client).loadRoster('joint-1');
    expect(result.single.membershipId, 'membership-b-1');
    expect(result.single.directoryMemberId, 'directory-b-1');
  });

  test('loadRecords uses the public projection and merges an allowed draft',
      () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        if (request.method == 'GET' && table == 'prayer_entries') {
          final select = request.url.queryParameters['select'] ?? '';
          expect(select, contains('id,week_id'));
          expect(select, isNot(contains('*')));
          expect(select, isNot(contains('draft_content')));
          return http.Response(
            jsonEncode([
              {
                'id': 'prayer-joint-1',
                'status': 'published',
                'content': '공개 기도',
                'weekly_joint_group_id': 'joint-1',
              }
            ]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'POST' && table == 'get_prayer_pending_drafts') {
          return http.Response(
            jsonEncode([
              {
                'id': 'prayer-joint-1',
                'draft_content': '샘물2조 수정 초안',
                'draft_updated_at': '2026-09-09T01:02:03Z',
              }
            ]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'GET' && table == 'attendance') {
          return http.Response(
            jsonEncode([]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        throw StateError(
            'Unexpected request: ${request.method} ${request.url}');
      }),
    );
    addTearDown(client.dispose);

    final result = await WeeklyJointGroupGateway(client).loadRecords('joint-1');

    expect(result.prayers.single['draft_content'], '샘물2조 수정 초안');
  });

  test('save sends one atomic payload and preserves source context hints',
      () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(
          request.url.path,
          '/rest/v1/rpc/save_weekly_joint_group_records',
        );
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['p_joint_group_id'], 'joint-1');
        final attendance =
            (body['p_attendance'] as List).single as Map<String, dynamic>;
        expect(attendance['group_id'], 'group-b');
        expect(attendance['recorded_group_id'], 'group-b');
        expect(attendance['recorded_department_id'], 'department-1');
        expect((body['p_prayers'] as List).single['membership_id'],
            'membership-b-1');
        return http.Response(
          jsonEncode([
            {
              'joint_group_id': 'joint-1',
              'attendance_count': 1,
              'prayer_count': 1,
            },
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await WeeklyJointGroupGateway(client).save(
      const WeeklyJointGroupRecordDraft(jointGroup: joint, members: [member]),
    );
    expect(result.jointGroupId, 'joint-1');
    expect(result.attendanceCount, 1);
    expect(result.prayerCount, 1);
  });

  test('create rejects a same-group pair before making a request', () async {
    var calls = 0;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((_) async {
        calls++;
        throw StateError('unexpected request');
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      WeeklyJointGroupGateway(client).create(
        churchId: 'church-1',
        departmentId: 'department-1',
        weekId: 'week-1',
        actingGroupId: 'group-a',
        sourceGroupId: 'group-a',
      ),
      throwsA(isA<FormatException>()),
    );
    expect(calls, 0);
  });
}
