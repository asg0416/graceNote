import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/constants/app_constants.dart';
import 'package:grace_note/main.dart' as app;
import 'package:grace_note/features/attendance/presentation/widgets/memo_paste_dialog.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('개발 앱 주요 화면 읽기 전용 실기기 검수', (tester) async {
    expect(Uri.parse(AppConstants.supabaseUrl).host,
        'eftdfxmdiefdduksdpwg.supabase.co',
        reason: '개발 서버에서만 실행합니다.');
    await app.main();
    await tester.pumpAndSettle(const Duration(milliseconds: 300),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 30));
    if (Supabase.instance.client.auth.currentUser == null) {
      debugPrint('DEV_NAVIGATION_WAITING_FOR_LOGIN');
      final deadline = DateTime.now().add(const Duration(minutes: 5));
      while (Supabase.instance.client.auth.currentUser == null && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(seconds: 1));
      }
      await tester.pumpAndSettle();
    }
    expect(Supabase.instance.client.auth.currentUser, isNotNull,
        reason: '개발 앱에 로그인된 테스트 계정이 필요합니다.');

    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    final failures = <String>[];
    for (final route in [
      '/more',
      '/more/saved-prayers',
      '/more/ai-settings',
      '/more/profile',
      '/more/notifications',
      '/more/notices',
      '/more/inquiry',
      '/more/guide',
      '/more/licenses',
      '/more/password',
      '/personal-devotion',
      '/my-prayer-history',
      '/consent-settings',
      '/account-deletion',
    ]) {
      router.go(route);
      try {
        await tester.pumpAndSettle(const Duration(milliseconds: 300),
            EnginePhase.sendSemanticsUpdate, const Duration(seconds: 30));
        final error = tester.takeException();
        if (error != null) failures.add('$route: $error');
        if (router.routerDelegate.currentConfiguration.uri.path != route ||
            find.byType(ErrorWidget).evaluate().isNotEmpty) {
          failures.add('$route: requested screen unavailable');
        }
        debugPrint('DEV_NAVIGATION_CHECKED $route');
      } catch (error) {
        failures.add('$route: $error');
      }
    }
    router.go('/more');
    await tester.pumpAndSettle();
    final pending = showDialog<Map<String, String>>(
      context: tester.element(find.byType(Scaffold).first),
      builder: (_) => MemoPasteDialog(analyze: (_) async => throw StateError('AI must not be called')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '실기기 취소 검증용 메모');
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(await pending, isNull);
    expect(tester.takeException(), isNull);
    expect(failures, isEmpty);
    debugPrint('DEV_MEMO_CANCEL_PASS');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
