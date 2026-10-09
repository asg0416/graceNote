import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';

void main() {
  testWidgets('공통 확인창은 취소와 확인을 구분하고 작은 화면의 큰 글씨에서도 동작한다', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    bool? result;
    var changes = 0;
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.6)),
        child: child!,
      ),
      home: Builder(
          builder: (context) => Scaffold(
                  body: TextButton(
                child: const Text('열기'),
                onPressed: () async {
                  result = await showAppDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AppAlertDialog(
                            scrollable: true,
                            title: const Text('선택한 조의 기록을 불러올까요?'),
                            content: const Text(
                                '선택한 주차의 명단과 기록을 확인한 후 진행해 주세요. 취소하면 기존 기록은 그대로 유지됩니다.'),
                            actions: [
                              TextButton(
                                  onPressed: () =>
                                      Navigator.of(dialogContext).pop(false),
                                  child: const Text('취소')),
                              TextButton(
                                  onPressed: () =>
                                      Navigator.of(dialogContext).pop(true),
                                  child: const Text('확인')),
                            ],
                          ));
                  expect(find.byType(AppAlertDialog), findsNothing,
                      reason: '닫힘 전환이 끝난 다음에만 후속 화면을 열어야 한다');
                  if (result == true) changes++;
                },
              ))),
    ));
    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(changes, 0);
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    expect(result, false);
    expect(changes, 0);
    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('확인'));
    await tester.pumpAndSettle();
    expect(result, true);
    expect(changes, 1);
    expect(tester.takeException(), isNull);
  });
}
