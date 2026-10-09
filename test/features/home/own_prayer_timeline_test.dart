import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/features/home/presentation/screens/member_my_prayer_screen.dart';

void main() {
  testWidgets('현재 명부나 조 조회 없이 보존된 본인 기도 이력을 표시한다', (tester) async {
    await tester.pumpWidget(ProviderScope(overrides: [
      ownPrayerHistoryProvider.overrideWith((ref) async => [
            {
              'id': 'old-prayer',
              'content': '이전 교회에서 남긴 나의 기록',
              'weeks': {'week_date': '2026-09-06'},
              'recorded_group_name': '이전'
            }
          ]),
    ], child: const MaterialApp(home: MemberMyPrayerScreen())));
    await tester.pumpAndSettle();
    expect(find.text('이전 교회에서 남긴 나의 기록'), findsOneWidget);
    expect(find.text('2026. 9. 6.'), findsOneWidget);
    expect(find.text('이전 조'), findsOneWidget);
    expect(find.textContaining('명부에 등록되지 않아'), findsNothing);
  });

  testWidgets('계정에 따른 이력 재조회 중 이전 계정 내용이 남지 않는다', (tester) async {
    final account = StateProvider<int>((ref) => 1);
    final next = Completer<List<Map<String, dynamic>>>();
    final container = ProviderContainer(overrides: [
      ownPrayerHistoryProvider.overrideWith((ref) async {
        if (ref.watch(account) == 2) return next.future;
        return [
          {
            'id': 'old',
            'content': '첫 계정 기록',
            'weeks': {'week_date': '2026-09-06'}
          }
        ];
      }),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: MemberMyPrayerScreen())));
    await tester.pumpAndSettle();
    expect(find.text('첫 계정 기록'), findsOneWidget);
    container.read(account.notifier).state = 2;
    await tester.pump();
    expect(find.text('첫 계정 기록'), findsNothing);
    next.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('아직 기록된 기도제목이 없습니다.'), findsOneWidget);
  });
}
