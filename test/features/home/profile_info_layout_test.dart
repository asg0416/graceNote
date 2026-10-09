import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/home/presentation/screens/profile_screen.dart';

void main() {
  testWidgets('긴 이름과 이메일은 좁은 정보 카드 안에서 줄바꿈한다', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Center(
      child: MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
        child: const SizedBox(width: 224, child: Column(children: [
          ProfileInfoRow(label: '이름', value: '긴 이름을 사용하는 테스트 성도'),
          ProfileInfoRow(label: '이메일', value: 'long-test-account@example.invalid'),
          ProfileInfoRow(label: '가입 일자', value: '2026년 09월 14일'),
        ])),
      ),
    ))));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
