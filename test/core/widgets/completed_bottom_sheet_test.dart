import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/widgets/completed_bottom_sheet.dart';

void main() {
  testWidgets('workspace mutation waits until the old modal is fully removed', (tester) async {
    var changed = false;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(body: TextButton(
        onPressed: () async {
          await showCompletedBottomSheet<bool>(context: context, builder: (sheetContext) =>
            TextButton(onPressed: () => Navigator.of(sheetContext).pop(true),
              child: const Text('공간 선택')));
          changed = true;
        },
        child: const Text('열기'),
      ));
    })));
    await tester.tap(find.text('열기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('공간 선택'));
    await tester.pump();
    expect(changed, isFalse);
    await tester.pumpAndSettle();
    expect(changed, isTrue);
    expect(find.text('공간 선택'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
