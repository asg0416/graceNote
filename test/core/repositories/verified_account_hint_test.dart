import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:grace_note/core/error/exceptions.dart';

void main() {
  test('Verified phone account hint preserves the existing account dialog error', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key',
        httpClient: MockClient((request) async {
      expect(request.url.path, '/functions/v1/verify-sms');
      return http.Response(jsonEncode({
        'error': 'account_exists',
        'message': 'Use your existing account',
        'masked_email': 't***t@example.invalid',
        'full_name': 'Synthetic test',
      }), 409, request: request, headers: {'content-type': 'application/json'});
    }));
    final repository = GraceNoteRepository(client: client);
    await expectLater(repository.verifySMS('01000000000', '123456', fullName: 'Synthetic test'),
        throwsA(isA<AccountExistsException>().having((e) => e.maskedEmail, 'masked account', 't***t@example.invalid')));
    await client.dispose();
  });
}
