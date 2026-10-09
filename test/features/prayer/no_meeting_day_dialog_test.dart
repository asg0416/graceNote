import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/features/prayer/presentation/widgets/no_meeting_day_dialog.dart';

void main() {
  testWidgets('모임없는 날 지정창은 짧은 화면에서도 유한한 스크롤 영역을 유지한다', (tester) async {
    tester.view.physicalSize = const Size(320, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late Future<String?> resultFuture;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                resultFuture = showAppDialog<String>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => const NoMeetingDayDialog(),
                );
              },
              child: const Text('열기'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('no-meeting-dialog-scroll')), findsOneWidget);
    final scrollableState = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollableState.position.maxScrollExtent.isFinite, isTrue);

    await tester.ensureVisible(
      find.byKey(const ValueKey('no-meeting-dialog-submit')),
    );
    await tester.tap(find.byKey(const ValueKey('no-meeting-dialog-submit')));
    await tester.pump();
    expect(find.text('사유를 입력해주세요.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('no-meeting-dialog-reason')),
      '부활절 연합예배',
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey('no-meeting-dialog-submit')),
    );
    await tester.tap(find.byKey(const ValueKey('no-meeting-dialog-submit')));
    await tester.pumpAndSettle();

    expect(await resultFuture, '부활절 연합예배');
    expect(tester.takeException(), isNull);
  });

  testWidgets('큰 키보드 inset에서도 모임없는 날 목록의 스크롤 범위는 유한하다', (tester) async {
    tester.view.physicalSize = const Size(320, 360);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const NoMeetingDayDialog(),
      ),
    );
    await tester.pump();

    final scrollableState = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollableState.position.maxScrollExtent.isFinite, isTrue);
    expect(tester.takeException(), isNull);
  });
}
