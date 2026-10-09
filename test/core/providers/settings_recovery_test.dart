import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:grace_note/core/providers/settings_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final invalidIndex in [-1, 999]) {
    test('오래되거나 잘못된 설정 값 $invalidIndex 로 화면이 중단되지 않는다', () async {
      SharedPreferences.setMockInitialValues({
        'user_test_ai_indicator_type': invalidIndex,
        'user_test_ai_ending_style': invalidIndex,
        'user_test_ai_custom_indicator': '🌱',
      });
      final prefs = await SharedPreferences.getInstance();
      final notifier = AISettingsNotifier(prefs, 'test');
      addTearDown(notifier.dispose);
      expect(notifier.state.indicatorType, AIIndicatorType.number);
      expect(notifier.state.endingStyle, AIEndingStyle.pray);
      expect(notifier.state.customIndicator, '🌱');
    });
  }
}
