import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/features/home/presentation/screens/saved_prayers_screen.dart';

void main() {
  testWidgets('계정 조회 실패를 빨간 오류 화면 대신 재시도로 복구한다', (tester) async {
    var requests = 0;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        userProfileProvider.overrideWith((ref) {
          requests++;
          return Stream.error(StateError('network unavailable'));
        })
      ],
      child: const MaterialApp(home: SavedPrayersScreen()),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('계정 정보를 불러오지 못했어요.'), findsOneWidget);
    await tester.tap(find.text('다시 시도'));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(tester.takeException(), isNull);
  });
}
