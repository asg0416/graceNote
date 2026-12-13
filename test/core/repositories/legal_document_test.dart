import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/legal/presentation/screens/legal_document_screen.dart';

class PolicyTestBundle extends CachingAssetBundle {
  final source = File('assets/legal/service-policy.json').readAsStringSync();
  @override
  Future<String> loadString(String key, {bool cache = true}) async => source;
  @override
  Future<ByteData> load(String key) => throw UnimplementedError();
}

void main() {
  testWidgets('Shared policy asset renders published operator and support email', (tester) async {
    await tester.pumpWidget(DefaultAssetBundle(bundle: PolicyTestBundle(), child: const MaterialApp(home: LegalDocumentScreen(document: 'privacy'))));
    await tester.pumpAndSettle();
    expect(find.text('개인정보처리방침'), findsOneWidget);
    expect(find.textContaining('Make Groo'), findsAtLeastNWidgets(1));
    expect(find.textContaining('makegroo@gmail.com'), findsAtLeastNWidgets(1));
    expect(find.textContaining('문의 이메일 준비 중'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('Unknown public policy route gives a controlled empty state', (tester) async {
    await tester.pumpWidget(DefaultAssetBundle(bundle: PolicyTestBundle(), child: const MaterialApp(home: LegalDocumentScreen(document: 'missing'))));
    await tester.pumpAndSettle();
    expect(find.text('문서를 찾을 수 없습니다.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
