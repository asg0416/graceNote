import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('editor weekly data merges drafts through the guarded RPC only',
      () async {
    var pendingDraftCalls = 0;
    Uri? prayerQuery;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        if (request.method == 'POST' && table == 'get_prayer_pending_drafts') {
          pendingDraftCalls++;
          return http.Response(
            jsonEncode([
              {
                'id': 'prayer-a',
                'draft_content': '편집자에게 허용된 초안',
                'draft_updated_at': '2026-09-09T01:02:03Z',
              }
            ]),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }

        final responseBody = switch (table) {
          'weeks' => [
              {'week_date': '2026-09-06'}
            ],
          'attendance' ||
          'group_week_record_submissions' ||
          'groups' ||
          'member_directory' =>
            <Map<String, dynamic>>[],
          'prayer_entries' => [
              {
                'id': 'prayer-a',
                'group_id': 'group-a',
                'directory_member_id': null,
                'status': 'published',
                'content': '공개 본문',
              }
            ],
          _ => throw StateError('Unexpected request: ${request.url}'),
        };
        if (table == 'prayer_entries') prayerQuery = request.url;
        return http.Response(
          jsonEncode(responseBody),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);

    final editorResult = await repository.getWeeklyData(
      'group-a',
      'week-a',
      includeDrafts: true,
      preloadedMembers: const [],
    );
    final editorPrayer =
        (editorResult['prayers'] as List).single as Map<String, dynamic>;

    expect(editorPrayer['content'], '공개 본문');
    expect(editorPrayer['draft_content'], '편집자에게 허용된 초안');
    expect(pendingDraftCalls, 1);
    expect(prayerQuery?.queryParameters['select'], contains('id,week_id'));
    expect(prayerQuery?.queryParameters['select'], isNot(contains('*')));
    expect(prayerQuery?.queryParameters['select'],
        isNot(contains('draft_content')));
    expect(prayerQuery?.queryParameters['select'],
        isNot(contains('draft_updated_at')));

    final publicResult = await repository.getWeeklyData(
      'group-a',
      'week-a',
      preloadedMembers: const [],
    );
    final publicPrayer =
        (publicResult['prayers'] as List).single as Map<String, dynamic>;
    expect(publicPrayer.containsKey('draft_content'), isFalse);
    expect(pendingDraftCalls, 1);
  });
}
