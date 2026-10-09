import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  test('저장소 로그아웃은 인증 세션 종료 전에 토큰 정리를 위임한다', () async {
    final order = <String>[];
    final client = SupabaseClient('https://test.invalid', 'test-key');
    addTearDown(client.dispose);

    final repository = GraceNoteRepository(
      client: client,
      removePushToken: () async => order.add('remove-token'),
    );

    await repository.signOut();

    expect(order, ['remove-token']);
  });

  test('토큰 정리가 실패해도 로그아웃 흐름을 중단하지 않는다', () async {
    final client = SupabaseClient('https://test.invalid', 'test-key');
    addTearDown(client.dispose);

    final repository = GraceNoteRepository(
      client: client,
      removePushToken: () async => throw StateError('offline'),
    );

    await expectLater(repository.signOut(), completes);
  });
}
