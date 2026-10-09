import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/joint_groups/domain/weekly_joint_group.dart';
import 'package:grace_note/features/joint_groups/presentation/widgets/weekly_joint_group_panel.dart';

void main() {
  testWidgets('작은 화면에서도 긴 합조 명단 끝까지 스크롤하고 입력할 수 있다', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final people = [
      for (var i = 0; i < 12; i++)
        WeeklyJointRosterMember(
            personId: 'p$i',
            membershipId: 'm$i',
            directoryMemberId: null,
            displayName: '가상조원$i')
    ];
    await tester.pumpWidget(MaterialApp(
        home: WeeklyJointGroupPanel(
            actingGroupName: '현재 조',
            sourceGroupName: '합조 대상',
            weekDate: DateTime(2026, 9, 13),
            roster: people,
            editorOnly: true,
            canSubmit: true,
            jointGroup: const WeeklyJointGroup(
                id: 'j',
                churchId: 'c',
                departmentId: 'd',
                weekId: 'w',
                actingGroupId: 'a',
                sourceGroupId: 'b'),
            onSubmit: (_) async {})));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester
        .ensureVisible(find.byKey(const ValueKey('weekly-joint-prayer-m11')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('weekly-joint-prayer-m11')), '마지막 조원 기록');
    expect(find.text('마지막 조원 기록'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  const joint = WeeklyJointGroup(
    id: 'joint-1',
    churchId: 'church-1',
    departmentId: 'department-1',
    weekId: 'week-1',
    actingGroupId: 'group-a',
    sourceGroupId: 'group-b',
  );

  const roster = [
    WeeklyJointRosterMember(
      personId: 'person-b-1',
      membershipId: 'membership-b-1',
      directoryMemberId: 'directory-b-1',
      displayName: '김은혜',
      role: 'member',
    ),
  ];

  Widget host(Widget child) {
    return MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );
  }

  testWidgets('합조 보조 패널은 접혀 있고 실제 조 이름과 주차 범위를 안내한다', (tester) async {
    var created = false;
    await tester.pumpWidget(
      host(
        WeeklyJointGroupPanel(
          actingGroupName: '새싹1조',
          sourceGroupName: '샘물2조',
          weekDate: DateTime(2026, 9, 6),
          roster: const [],
          canCreate: true,
          onCreate: () async => created = true,
        ),
      ),
    );

    expect(find.text('새싹1조 조장이 같은 부서의 다른 조 기록을 작성합니다.'), findsNothing);
    expect(find.text('다른 조 함께 기록'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('weekly-joint-toggle')));
    await tester.pumpAndSettle();
    expect(created, isTrue);
  });

  testWidgets('접고 다시 열어도 입력을 보존하며 원 조 소속 payload를 제출한다', (tester) async {
    WeeklyJointGroupRecordDraft? submitted;
    await tester.pumpWidget(
      host(
        WeeklyJointGroupPanel(
          actingGroupName: '새싹1조',
          sourceGroupName: '샘물2조',
          weekDate: DateTime(2026, 9, 6),
          jointGroup: joint,
          roster: roster,
          canSubmit: true,
          onSubmit: (draft) async => submitted = draft,
        ),
      ),
    );

    expect(find.textContaining('기록 소유: 샘물2조'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('weekly-joint-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('샘물2조'), findsOneWidget);
    expect(find.text('김은혜'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('weekly-joint-present-membership-b-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('참석'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('weekly-joint-prayer-membership-b-1')),
      '샘물2조를 위해 기도합니다.',
    );
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('weekly-joint-prayer-membership-b-1')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('weekly-joint-toggle')));
    await tester.pumpAndSettle();
    final prayerField = tester.widget<TextField>(
      find.byKey(const ValueKey('weekly-joint-prayer-membership-b-1')),
    );
    expect(prayerField.controller!.text, '샘물2조를 위해 기도합니다.');
    await tester.tap(find.text('최종 등록하기'));
    await tester.pumpAndSettle();

    expect(submitted, isNotNull);
    expect(submitted!.attendancePayloads.single['group_id'], 'group-b');
    expect(
      submitted!.attendancePayloads.single['recorded_group_id'],
      'group-b',
    );
    expect(submitted!.prayerPayloads.single['membership_id'], 'membership-b-1');
    expect(
        submitted!.prayerPayloads.single['weekly_joint_group_id'], 'joint-1');
  });

  testWidgets('제출 권한이 없으면 버튼을 비활성화한다', (tester) async {
    await tester.pumpWidget(
      host(
        WeeklyJointGroupPanel(
          actingGroupName: '새싹1조',
          sourceGroupName: '샘물2조',
          weekDate: DateTime(2026, 9, 6),
          jointGroup: joint,
          roster: roster,
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('weekly-joint-toggle')));
    await tester.pumpAndSettle();
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '최종 등록하기'),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('폭이 좁아도 합조 접기와 기록 입력이 정상 표시된다', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      host(
        WeeklyJointGroupPanel(
          actingGroupName: '새싹나무마을연합1조',
          sourceGroupName: '샘물나눔공동체2조',
          weekDate: DateTime(2026, 9, 6),
          jointGroup: joint,
          roster: roster,
          canSubmit: true,
          onSubmit: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('weekly-joint-toggle')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('weekly-joint-prayer-membership-b-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
