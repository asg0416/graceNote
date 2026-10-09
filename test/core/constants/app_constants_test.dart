import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/constants/app_constants.dart';

void main() {
  test('explicit development build ignores a conflicting bundled target', () {
    // Run with --dart-define-from-file=config/development.json.
    const buildUrl = String.fromEnvironment('SUPABASE_URL');
    dotenv.testLoad(fileInput: 'SUPABASE_URL=https://production.invalid\n'
        'SUPABASE_ANON_KEY=bundled-key');
    if (buildUrl.isNotEmpty) {
      expect(AppConstants.supabaseUrl, buildUrl);
      expect(AppConstants.supabaseAnonKey, isNot('bundled-key'));
      expect(AppConstants.validateEnvironment, returnsNormally);
    } else {
      expect(AppConstants.supabaseUrl, 'https://production.invalid');
    }
  });

  test('missing connection settings have no implicit production default', () {
    const buildUrl = String.fromEnvironment('SUPABASE_URL');
    dotenv.testLoad(fileInput: '');
    if (buildUrl.isEmpty) {
      expect(AppConstants.supabaseUrl, isEmpty);
      expect(AppConstants.validateEnvironment, throwsStateError);
    }
  });
}
