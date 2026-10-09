import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/theme/app_theme.dart';
import 'package:grace_note/core/widgets/app_dialog.dart';
import 'package:grace_note/features/attendance/presentation/widgets/joint_group_picker_dialog.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';

const _options = <JointGroupJson>[
  {'id': 'group-1', 'name': '샘물1조'},
  {'id': 'group-2', 'name': '샘물2조'},
];

Future<Future<JointGroupJson?>> _openPicker(
  WidgetTester tester, {
  List<JointGroupJson> options = _options,
}) async {
  late Future<JointGroupJson?> dialogResult;
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () {
              dialogResult = showAppDialog<JointGroupJson>(
                context: context,
                builder: (_) => JointGroupPickerDialog(options: options),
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
  return dialogResult;
}

void main() {
  testWidgets('조를 고르기 전에는 확인할 수 없고 선택한 조만 반환한다', (tester) async {
    final resultFuture = await _openPicker(tester);

    expect(find.text('선택한 조의 해당 주차 명단으로 출석과 기도제목을 기록합니다.'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('joint-group-picker-confirm')),
          )
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('샘물2조'));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('joint-group-picker-confirm')),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('joint-group-picker-confirm')));
    await tester.pumpAndSettle();

    expect(await resultFuture, _options[1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('취소하면 선택 결과 없이 닫히고 많은 조 목록은 스크롤된다', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final options = <JointGroupJson>[
      for (var index = 1; index <= 20; index++)
        {'id': 'group-$index', 'name': '조$index'},
    ];
    final resultFuture = await _openPicker(tester, options: options);

    expect(tester.takeException(), isNull);
    expect(find.byType(Scrollbar), findsOneWidget);
    final descriptionRect = tester.getRect(
      find.text('선택한 조의 해당 주차 명단으로 출석과 기도제목을 기록합니다.'),
    );
    final scrollbarRect = tester.getRect(find.byType(Scrollbar));
    expect(scrollbarRect.top, greaterThan(descriptionRect.bottom));
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.text(
          '선택한 조의 해당 주차 명단으로 출석과 기도제목을 기록합니다.',
        ),
      ),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.text('조20'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('조20'), findsOneWidget);
    await tester.ensureVisible(find.text('조20'));
    await tester.tap(find.text('조20'), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('joint-group-picker-cancel')));
    await tester.pumpAndSettle();

    expect(await resultFuture, isNull);
    expect(tester.takeException(), isNull);
  });
}
