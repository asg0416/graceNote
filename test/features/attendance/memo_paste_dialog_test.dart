import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/services/ai_request_exception.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/features/attendance/presentation/widgets/memo_paste_dialog.dart';

Future<void> openDialog(
    WidgetTester tester, Future<Map<String, String>> Function(String) analyze,
    {void Function(Map<String, String>?)? onClosed}) async {
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: Builder(
    builder: (context) => TextButton(
        onPressed: () async {
          final result = await showAppDialog<Map<String, String>>(
            context: context,
            builder: (_) => MemoPasteDialog(analyze: analyze),
          );
          onClosed?.call(result);
        },
        child: const Text('열기')),
  ))));
  await tester.tap(find.text('열기'));
  await tester.pumpAndSettle();
  expect(find.byType(AppAlertDialog), findsOneWidget);
}

void main() {
  testWidgets('개발 환경 차단 이유를 표시하고 입력한 메모를 보존한다', (tester) async {
    final failure =
        AIRequestException.fromCode('development_ai_delivery_disabled')!;
    await openDialog(tester, (_) async => throw failure);
    await tester.enterText(find.byType(TextField), '보존할 메모');
    await tester.tap(find.text('분석하기'));
    await tester.pumpAndSettle();
    expect(find.text(failure.message), findsOneWidget);
    expect(find.text('보존할 메모'), findsOneWidget);
    expect(find.textContaining('일치하는 기도제목'), findsNothing);
  });

  testWidgets('분석 결과 중 선택한 사람만 적용 결과로 반환한다', (tester) async {
    Map<String, String>? applied;
    await openDialog(tester, (memo) async {
      expect(memo, '테스트 메모');
      return {'가상성도1': '면접', '가상성도2': '건강'};
    }, onClosed: (result) => applied = result);
    await tester.enterText(find.byType(TextField), '테스트 메모');
    await tester.tap(find.text('분석하기'));
    await tester.pumpAndSettle();
    expect(applied, isNull);
    await tester.tap(find.text('가상성도2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1명 적용하기'));
    await tester.pumpAndSettle();
    expect(applied, {'가상성도1': '면접'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('입력 후 취소해도 닫힘 애니메이션 중 controller 오류가 없다', (tester) async {
    var analyzed = false;
    await openDialog(tester, (_) async {
      analyzed = true;
      return {};
    });
    await tester.enterText(find.byType(TextField), '작성 중인 메모');
    await tester.tap(find.text('취소'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(MemoPasteDialog), findsNothing);
    expect(analyzed, isFalse);
  });

  testWidgets('분석 도중 취소한 뒤 응답이 와도 화면이나 기록을 변경하지 않는다', (tester) async {
    final result = Completer<Map<String, String>>();
    Map<String, String>? applied;
    await openDialog(tester, (_) => result.future,
        onClosed: (value) => applied = value);
    await tester.enterText(find.byType(TextField), '성도: 기도제목');
    await tester.tap(find.text('분석하기'));
    await tester.pump();
    await tester.tap(find.text('취소'));
    await tester.pumpAndSettle();
    result.complete({'성도': '기도제목'});
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(applied, isNull);
  });

  testWidgets('분석 실패 후 원문을 유지하고 재시도할 수 있다', (tester) async {
    await openDialog(tester, (_) async => throw StateError('failed'));
    await tester.enterText(find.byType(TextField), '보존할 메모');
    await tester.tap(find.text('분석하기'));
    await tester.pumpAndSettle();
    expect(find.text('보존할 메모'), findsOneWidget);
    expect(find.textContaining('분석하지 못했어요'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
