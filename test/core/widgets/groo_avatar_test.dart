import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/widgets/groo_avatar.dart';

void main() {
  testWidgets('실제 사진 URL이 있으면 네트워크 이미지를 사용한다', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: GrooAvatar(
          imageUrl: 'https://example.com/profile.png',
          radius: 18,
        ),
      ),
    );

    final image = tester.widget<Image>(find.byType(Image).first);
    expect(image.image, isA<NetworkImage>());
    expect(
      find.descendant(
        of: find.byType(GrooAvatar),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is SizedBox && widget.width == 36 && widget.height == 36,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('빈 이미지 주소는 루디 asset으로 대체한다', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: GrooAvatar(imageUrl: '  ', radius: 20),
      ),
    );

    final image = tester.widget<Image>(find.byType(Image).first);
    expect(image.image, isA<AssetImage>());
    expect((image.image as AssetImage).assetName, GrooAvatar.defaultAsset);
  });

  testWidgets('이미지 로딩 실패 시 루디 asset으로 대체한다', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GrooAvatar(
          imageProvider: MemoryImage(Uint8List.fromList(const [0])),
          radius: 20,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final assetImages = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is AssetImage &&
          (widget.image as AssetImage).assetName == GrooAvatar.defaultAsset,
    );
    expect(assetImages, findsOneWidget);
  });
}
