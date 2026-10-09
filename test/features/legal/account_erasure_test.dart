import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/features/legal/account_erasure.dart';

void main() {
  const id = 'af700000-0000-0000-0000-000000000001';
  test('unconfirmed execution never sends a request', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient:
            MockClient((_) async => throw StateError('Unexpected request')));
    addTearDown(client.dispose);
    await expectLater(
        executeAccountErasure(client, id, false), throwsStateError);
  });
  test(
      'execution sends explicit confirmation without a client-controlled user ID',
      () async {
    var calls = 0;
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      calls++;
      expect(request.url.path, '/functions/v1/delete-account');
      expect(jsonDecode(request.body), {'request_id': id, 'confirm': 'DELETE'});
      return http.Response(
          jsonEncode({
            'status': 'completed',
            'request_id': id,
            'cache_cleanup': {
              'status': 'public_cache_expiry_unconfirmed',
              'public_object_count': 2,
            }
          }),
          200,
          headers: {'content-type': 'application/json'});
    }));
    addTearDown(client.dispose);
    final receipt = await executeAccountErasure(client, id, true);
    expect(calls, 1);
    expect(receipt.cacheCleanupStatus, 'public_cache_expiry_unconfirmed');
    expect(receipt.publicObjectCount, 2);
  });
  for (final payload in [
    {'status': 'completed', 'request_id': 'other'},
    {'status': 'processing', 'request_id': id},
  ]) {
    test('incomplete or mismatched receipt never succeeds: $payload', () async {
      final client = SupabaseClient('https://test.invalid', 'test-key',
          httpClient: MockClient((_) async => http.Response(
              jsonEncode(payload), 200,
              headers: {'content-type': 'application/json'})));
      addTearDown(client.dispose);
      await expectLater(
          executeAccountErasure(client, id, true), throwsStateError);
    });
  }
  test('not-ready is actionable and not shown as erased', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((_) async => http.Response(
            jsonEncode({'error': 'account_erasure_not_ready'}), 503,
            headers: {'content-type': 'application/json'})));
    addTearDown(client.dispose);
    await expectLater(
        executeAccountErasure(client, id, true),
        throwsA(isA<StateError>()
            .having((e) => e.message, 'message', contains('아직 준비'))));
  });

  test(
      'completed Auth deletion with old Edge response leaves cache status unknown',
      () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((_) async => http.Response(
            jsonEncode({'status': 'completed', 'request_id': id}), 200,
            headers: {'content-type': 'application/json'})));
    addTearDown(client.dispose);
    final receipt = await executeAccountErasure(client, id, true);
    expect(receipt.cacheCleanupStatus, 'not_recorded');
    expect(
        accountErasureCacheStatusMessage(receipt), contains('캐시 처리 영수증이 없어'));
  });
}
