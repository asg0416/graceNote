import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:grace_note/core/utils/prayer_entry_public_projection.dart';

void main() {
  test('pending draft RPC is batched at 500 IDs', () async {
    final requestSizes = <int>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/get_prayer_pending_drafts');
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final ids = body['p_prayer_ids'] as List<dynamic>;
        requestSizes.add(ids.length);
        return http.Response(
          jsonEncode([]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final ids = List<String>.generate(501, (index) => 'prayer-$index');
    final drafts = await fetchPrayerPendingDrafts(client, ids);

    expect(drafts, isEmpty);
    expect(requestSizes, [500, 1]);
  });

  test('merge keeps public rows clean and overlays authorized drafts by ID',
      () async {
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        expect(request.url.path, '/rest/v1/rpc/get_prayer_pending_drafts');
        return http.Response(
          jsonEncode([
            {
              'id': 'prayer-a',
              'draft_content': '허용된 초안',
              'draft_updated_at': '2026-09-09T01:02:03Z',
            }
          ]),
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(client.dispose);

    final rows = await mergePrayerPendingDrafts(client, [
      {
        'id': 'prayer-a',
        'content': '공개 본문',
        'draft_content': '직접 읽힌 비밀값',
        'draft_updated_at': '직접 읽힌 시각',
      },
      {'id': 'prayer-b', 'content': '다른 공개 본문'},
    ]);

    expect(rows[0]['content'], '공개 본문');
    expect(rows[0]['draft_content'], '허용된 초안');
    expect(rows[0]['draft_updated_at'], '2026-09-09T01:02:03Z');
    expect(rows[1].containsKey('draft_content'), isFalse);
    expect(rows[1].containsKey('draft_updated_at'), isFalse);
  });
}
