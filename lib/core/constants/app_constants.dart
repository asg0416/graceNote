import 'package:flutter_dotenv/flutter_dotenv.dart';

class AppConstants {
  // [IMPORTANT] String.fromEnvironment must be used with 'const' to work correctly in Flutter Web
  static const String _envAppName = String.fromEnvironment('APP_NAME', defaultValue: '그루');
  static const String _envSupabaseUrl = String.fromEnvironment('SUPABASE_URL', defaultValue: '');
  static const String _envSupabaseAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY', defaultValue: '');

  static String get appName => _getEnv('APP_NAME', _envAppName);
  
  static String get supabaseUrl => _getEnv('SUPABASE_URL', _envSupabaseUrl);
  
  static String get supabaseAnonKey => _getEnv('SUPABASE_ANON_KEY', _envSupabaseAnonKey);
  

  static const String appEnvironment = String.fromEnvironment('APP_ENV');

  static void validateEnvironment() {
    final host = Uri.tryParse(supabaseUrl)?.host;
    if (appEnvironment == 'development' &&
        host != 'eftdfxmdiefdduksdpwg.supabase.co' &&
        host != 'localhost' && host != '127.0.0.1' && host != '10.0.2.2') {
      throw StateError('개발 빌드는 개발 Supabase에만 연결할 수 있습니다.');
    }
    if (supabaseUrl.isEmpty || supabaseAnonKey.isEmpty) {
      throw StateError('Supabase 연결 설정이 필요합니다.');
    }
  }

  static const String appVersion = '1.9.0';

  static String _getEnv(String key, String defaultValue) {
    // Explicit build configuration takes precedence over bundled local values.
    if (defaultValue.isNotEmpty) return defaultValue;
    try {
      if (dotenv.isInitialized && dotenv.env.containsKey(key)) {
        final value = dotenv.env[key];
        if (value != null && value.isNotEmpty) return value;
      }
    } catch (_) {}
    return defaultValue;
  }
}
