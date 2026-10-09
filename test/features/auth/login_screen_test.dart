import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/features/auth/presentation/screens/login_screen.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  testWidgets('로그인 화면은 루디 로고 하나와 기존 로그인 문구를 표시한다', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        child: ShadTheme(
          data: AppTheme.graceNoteTheme,
          child: MaterialApp(
            theme: AppTheme.light,
            home: const LoginScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final images = tester.widgetList<Image>(find.byType(Image));
    final assetNames = images
        .map((image) => image.image)
        .whereType<AssetImage>()
        .map((image) => image.assetName)
        .toList();

    expect(assetNames, ['assets/brand/rudi.png']);
    expect(find.text('기록은 가볍게, 기도는 깊게'), findsOneWidget);
    expect(find.text('이메일'), findsOneWidget);
    expect(find.text('비밀번호'), findsOneWidget);
    expect(find.text('로그인'), findsOneWidget);
    expect(find.text('회원가입'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
