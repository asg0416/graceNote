import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('applied season keeps an active live group missing from its plan',
      () async {
    final groups = [
      _group(
        id: 'planned-group',
        name: '계획 조',
        activeFrom: '2026-07-05',
      ),
      _group(
        id: 'live-group',
        name: '새 live 조',
        activeFrom: '2026-09-13',
      ),
      _group(
        id: 'recorded-live-group',
        name: '기록 있는 live 조',
        activeFrom: '2026-09-13',
      ),
      _group(
        id: 'future-group',
        name: '아직 시작 전 조',
        activeFrom: '2026-09-27',
      ),
      _group(
        id: 'ended-plan-group',
        name: '시즌 종료 조',
        activeFrom: '2026-01-04',
      ),
    ];

    final client = _client(
      groups: groups,
      seasons: [
        {'id': 'season-current'},
      ],
      planGroups: [
        {
          'id': 'plan-planned-group',
          'source_group_id': 'planned-group',
          'name': '계획 조',
          'color_hex': '#111111',
          'is_new_member_group': false,
          'climbing_threshold': null,
          'starts_week_date': '2026-07-05',
          'ends_week_date': '2026-11-29',
          'plan_status': 'active',
          'sort_order': 0,
        },
        {
          'id': 'plan-ended-group',
          'source_group_id': 'ended-plan-group',
          'name': '시즌 종료 조',
          'color_hex': '#222222',
          'is_new_member_group': false,
          'climbing_threshold': null,
          'starts_week_date': '2026-07-05',
          'ends_week_date': '2026-08-30',
          'plan_status': 'ended',
          'sort_order': 1,
        },
      ],
      prayers: [
        {
          'id': 'prayer-recorded',
          'week_id': 'week-a',
          'group_id': 'recorded-live-group',
          'recorded_group_id': 'recorded-live-group',
          'status': 'published',
        },
      ],
    );
    addTearDown(client.dispose);

    final result = await GraceNoteRepository(client: client)
        .getDepartmentWeeklyData('department-a', 'week-a');
    final resultGroups = List<Map<String, dynamic>>.from(result['groups']);
    final resultGroupIds = resultGroups.map((group) => group['id']).toList();

    expect(resultGroupIds, containsAll(['planned-group', 'live-group']));
    expect(resultGroupIds.where((id) => id == 'recorded-live-group'),
        hasLength(1));
    expect(
      resultGroupIds,
      isNot(contains('future-group')),
    );
    expect(
      resultGroupIds,
      isNot(contains('ended-plan-group')),
    );
    expect(
      resultGroupIds,
      containsAllInOrder(
          ['planned-group', 'recorded-live-group', 'live-group']),
    );
  });
}

Map<String, dynamic> _group({
  required String id,
  required String name,
  required String activeFrom,
  String? endedAt,
  bool isActive = true,
}) {
  return {
    'id': id,
    'name': name,
    'color_hex': '#111111',
    'is_new_member_group': false,
    'climbing_threshold': null,
    'is_active': isActive,
    'created_at': '${activeFrom}T00:00:00Z',
    'active_from': activeFrom,
    'ended_at': endedAt,
  };
}

SupabaseClient _client({
  required List<Map<String, dynamic>> groups,
  required List<Map<String, dynamic>> seasons,
  required List<Map<String, dynamic>> planGroups,
  List<Map<String, dynamic>> prayers = const [],
}) {
  return SupabaseClient(
    'https://test.invalid',
    'test-key',
    httpClient: MockClient((request) async {
      final table = request.url.path.split('/').last;
      final responseBody = switch (table) {
        'weeks' => [
            {'week_date': '2026-09-20'},
          ],
        'groups' => groups,
        'prayer_entries' => prayers,
        'regrouping_seasons' => seasons,
        'regrouping_plan_groups' => planGroups,
        'group_week_record_submissions' => <Map<String, dynamic>>[],
        _ => throw StateError('Unexpected request: ${request.url}'),
      };
      return http.Response(
        jsonEncode(responseBody),
        200,
        request: request,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
}
