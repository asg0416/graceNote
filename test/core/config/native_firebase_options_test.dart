import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/config/native_firebase_options.dart';

void main() {
  for (final environment in ['development', 'production']) {
    test('$environment iOS builds use the matching bundle ID', () {
      final options = NativeFirebaseOptions.forIos(
        environment: environment,
        apiKey: 'synthetic', appId: '1:123:ios:synthetic',
        senderId: '123', projectId: 'synthetic',
      );
      expect(options.iosBundleId, environment == 'development'
          ? 'com.gracenote.graceNote.dev' : 'com.gracenote.graceNote');
      expect(options.appId, '1:123:ios:synthetic');
    });
  }
  test('missing or web-only configuration never silently initializes iOS', () {
    for (final appId in ['', '1:123:web:synthetic']) {
      expect(() => NativeFirebaseOptions.forIos(environment: 'production',
          apiKey: 'synthetic', appId: appId, senderId: '123', projectId: 'synthetic'),
          throwsStateError);
    }
    expect(() => NativeFirebaseOptions.forIos(environment: '', apiKey: 'synthetic',
        appId: '1:123:ios:synthetic', senderId: '123', projectId: 'synthetic'), throwsStateError);
  });
}
