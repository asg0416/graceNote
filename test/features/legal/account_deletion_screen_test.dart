import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/legal/account_erasure.dart';
import 'package:grace_note/features/legal/presentation/screens/account_deletion_screen.dart';

void main() {
  Future<void> showScreen(WidgetTester tester, Map<String, dynamic>? request,
      {bool canExecute = false}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        accountDeletionRequestProvider.overrideWith((ref) async => request),
        accountErasureEnabledProvider.overrideWith((ref) async => canExecute)
      ],
      child: const MaterialApp(home: AccountDeletionScreen()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('명시적 확인 전에는 탈퇴 요청을 보낼 수 없다', (tester) async {
    await showScreen(tester, null);
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull);
    expect(find.textContaining('자동 삭제하지 않습니다'), findsOneWidget);
  });

  testWidgets('처리 중에는 중복 요청이나 취소를 표시하지 않는다', (tester) async {
    await showScreen(tester, {
      'id': 'synthetic-request',
      'status': 'processing',
      'requested_at': '2026-09-07T12:00:00Z'
    });
    expect(find.text('삭제 처리 중'), findsOneWidget);
    expect(find.text('요청 취소'), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('관리자 권한 이관 중에도 접수되었다고 안내한다', (tester) async {
    await showScreen(tester, {
      'id': 'synthetic-request',
      'status': 'needs_handoff',
      'requested_at': '2026-09-07T12:00:00Z'
    });
    expect(find.textContaining('삭제 요청은 접수되었습니다'), findsOneWidget);
    expect(find.text('요청 취소'), findsOneWidget);
  });
  testWidgets('인계 상태에서도 별도 확인 후 같은 삭제 요청을 재시도할 수 있다', (tester) async {
    await showScreen(
        tester,
        {
          'id': 'af700000-0000-0000-0000-000000000001',
          'status': 'needs_handoff',
          'requested_at': '2026-09-07T12:00:00Z'
        },
        canExecute: true);
    final retry = find.widgetWithText(FilledButton, '인계 상태 확인 후 삭제 재시도');
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
  });

  testWidgets('실행 후 인계로 멈춰도 취소 없이 확인 후 재시도한다', (tester) async {
    await showScreen(
        tester,
        {
          'id': 'af700000-0000-0000-0000-000000000001',
          'status': 'processing',
          'requested_at': '2026-09-07T12:00:00Z'
        },
        canExecute: true);
    expect(find.text('요청 취소'), findsNothing);
    final retry = find.widgetWithText(FilledButton, '같은 삭제 요청 재시도');
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
  });

  testWidgets('삭제 응답 실패 뒤 서버 상태를 다시 읽어 취소를 숨긴다', (tester) async {
    var started = false;
    var reads = 0;
    await tester.pumpWidget(ProviderScope(overrides: [
      accountDeletionRequestProvider.overrideWith((ref) async {
        reads++;
        return {
          'id': 'af700000-0000-0000-0000-000000000001',
          'status': started ? 'processing' : 'requested',
          'requested_at': '2026-09-07T12:00:00Z'
        };
      }),
      accountErasureEnabledProvider.overrideWith((ref) async => true),
      accountErasureExecutionProvider.overrideWithValue((id, confirmed) async {
        expect(confirmed, isTrue);
        started = true;
        throw StateError('공용 파일 인계를 먼저 완료해 주세요.');
      }),
    ], child: const MaterialApp(home: AccountDeletionScreen())));
    await tester.pumpAndSettle();
    expect(find.text('요청 취소'), findsOneWidget);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final execute = find.widgetWithText(FilledButton, '계정 영구 삭제 실행');
    await tester.ensureVisible(execute);
    await tester.tap(execute);
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text('요청 취소'), findsNothing);
    expect(find.text('삭제 처리 중'), findsOneWidget);
    expect(find.text('공용 파일 인계를 먼저 완료해 주세요.'), findsOneWidget);
    final retry = find.widgetWithText(FilledButton, '같은 삭제 요청 재시도');
    expect(tester.widget<FilledButton>(retry).onPressed, isNull);
  });

  testWidgets('실제 실행에는 접수 확인과 별도의 체크가 필요하다', (tester) async {
    await showScreen(
        tester,
        {
          'id': 'af700000-0000-0000-0000-000000000001',
          'status': 'requested',
          'requested_at': '2026-09-07T12:00:00Z'
        },
        canExecute: true);
    final execute = find.widgetWithText(FilledButton, '계정 영구 삭제 실행');
    expect(tester.widget<FilledButton>(execute).onPressed, isNull);
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    expect(tester.widget<FilledButton>(execute).onPressed, isNotNull);
  });

  testWidgets('계정 삭제 완료와 CDN 캐시 미확인 상태를 구분해 보여준다', (tester) async {
    await tester.pumpWidget(ProviderScope(overrides: [
      accountDeletionRequestProvider.overrideWith((ref) async => {
            'id': 'af700000-0000-0000-0000-000000000001',
            'status': 'requested',
            'requested_at': '2026-09-07T12:00:00Z'
          }),
      accountErasureEnabledProvider.overrideWith((ref) async => true),
      accountErasureExecutionProvider.overrideWithValue(
        (requestId, confirmed) async {
          expect(confirmed, isTrue);
          return const AccountErasureReceipt(
            requestId: 'af700000-0000-0000-0000-000000000001',
            cacheCleanupStatus: 'public_cache_expiry_unconfirmed',
            publicObjectCount: 2,
          );
        },
      ),
    ], child: const MaterialApp(home: AccountDeletionScreen())));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CheckboxListTile));
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pump();
    final execute = find.widgetWithText(FilledButton, '계정 영구 삭제 실행');
    await tester.ensureVisible(execute);
    await tester.tap(execute);
    await tester.pumpAndSettle();
    expect(find.text('계정 삭제 완료'), findsOneWidget);
    expect(find.textContaining('CDN 캐시 만료를 확인하거나 강제하지 못했습니다'), findsOneWidget);
    expect(find.textContaining('공개 이미지 캐시 확인 대상: 2개'), findsOneWidget);
    expect(find.textContaining('계정 삭제 처리가 완료되었습니다'), findsOneWidget);
  });
}
