import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/providers/settings_provider.dart';
import 'package:grace_note/features/home/presentation/screens/more_screen.dart';

void main() {
  testWidgets('공지 배지와 문의 조회 실패가 더보기 화면을 중단하지 않는다', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        userProfileProvider.overrideWith(
            (ref) => Stream.value(ProfileModel(id: 'test', fullName: '테스트'))),
        userGroupsProvider.overrideWith((ref) => Stream.value([])),
        hasNewNoticesProvider
            .overrideWith((ref) => Stream.error(StateError('offline'))),
        unreadInquiryCountProvider
            .overrideWith((ref) => Stream.error(StateError('offline'))),
      ],
      child: const MaterialApp(home: MoreScreen()),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('더보기'), findsOneWidget);
    expect(find.text('저장된 기도제목'), findsOneWidget);
  });
}
