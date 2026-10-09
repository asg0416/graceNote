import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/features/personal_devotion/presentation/providers/personal_devotion_providers.dart';
import 'package:grace_note/features/personal_space/presentation/screens/personal_space_screen.dart';

Widget harness({double scale = 1}) => ProviderScope(
  overrides: [
    ownPrayerHistoryProvider.overrideWith((ref) async => []),
    personalDevotionsProvider.overrideWith((ref) async => []),
  ],
  child: MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!),
    home: const PersonalSpaceScreen(),
  ),
);

void main() {
  testWidgets('기도 히스토리와 개인 기록은 안내 카드 없이 탭에서 바로 열린다', (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    expect(find.text('기도 히스토리'), findsOneWidget);
    expect(find.text('함께 나눈 기도'), findsOneWidget);
    expect(find.textContaining('잠시 머물'), findsNothing);
    await tester.tap(find.text('개인 기록'));
    await tester.pumpAndSettle();
    expect(find.text('나만 보는 기록'), findsOneWidget);
    expect(find.text('기도 쓰기'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
  testWidgets('좁은 화면에서 큰 글씨로 양쪽 탭을 사용할 수 있다', (tester) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(harness(scale: 1.6));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('개인 기록'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
