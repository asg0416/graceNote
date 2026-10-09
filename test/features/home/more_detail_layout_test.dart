import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/settings_provider.dart';
import 'package:grace_note/features/home/presentation/screens/ai_settings_screen.dart';
import 'package:grace_note/features/home/presentation/screens/service_guide_screen.dart';

void main() {
  for (final entry in <String, Widget>{
    '서비스 설정': const AISettingsScreen(),
    '서비스 지원': const ServiceGuideScreen(),
  }.entries) {
    testWidgets('${entry.key} 작은 화면·큰 글씨에서 정상 표시', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          aiSettingsProvider
              .overrideWith((ref) => AISettingsNotifier(prefs, 'test')),
          userProfileProvider.overrideWith(
              (ref) => Stream.value(ProfileModel(id: 'test', fullName: '테스트'))),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: child!,
          ),
          home: entry.value,
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (entry.key == '서비스 지원') {
        await tester.tap(find.text('성도님'));
        await tester.pumpAndSettle();
        expect(find.text('나의 공간 → 개인 기록'), findsOneWidget);
        expect(
          find.text('나만 볼 수 있는 기도와 예배 기록을 작성하고 보관해요.'),
          findsOneWidget,
        );
        final roleTitleLeft = tester.getRect(find.text('성도님')).left;
        final expandedTitleLeft = tester.getRect(find.text('기도와 예배 작성')).left;
        expect((roleTitleLeft - expandedTitleLeft).abs(), lessThan(1));
        expect(
          find.text(
            '해당 주차에 내가 속한 조의 공개 기도소식을 확인해요. 소속 조가 없으면 나의 공간에서 개인 기록을 이어갈 수 있어요.',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('자주 묻는 질문'));
        await tester.pumpAndSettle();
        const jointFaq = '시작한 합조의 상대 조를 바꾸거나 해제할 수 있나요?';
        await tester.scrollUntilVisible(
          find.text(jointFaq),
          220,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(jointFaq));
        await tester.pumpAndSettle();
        expect(
          find.textContaining('현재는 이미 시작한 합조의 상대 조 변경이나 해제를 지원하지 않아요.'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });
  }
}
