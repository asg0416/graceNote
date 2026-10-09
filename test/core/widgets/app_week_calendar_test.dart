import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_week_calendar.dart';

void main() {
  testWidgets('기록과 기도소식 주차 달력은 같은 월 이동 UI를 사용한다', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var previousMonthCalls = 0;
    var nextMonthCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: AppWeekCalendar(
            visibleMonth: DateTime(2026, 9),
            selectedDate: DateTime(2026, 9, 6),
            isSelectable: (date) => date.weekday == DateTime.sunday,
            onPreviousMonth: () => previousMonthCalls++,
            onNextMonth: () => nextMonthCalls++,
            onDateSelected: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('2026년 9월'), findsOneWidget);
    expect(find.byTooltip('이전 달'), findsOneWidget);
    expect(find.byTooltip('다음 달'), findsOneWidget);

    await tester.tap(find.byTooltip('이전 달'));
    await tester.tap(find.byTooltip('다음 달'));

    expect(previousMonthCalls, 1);
    expect(nextMonthCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
