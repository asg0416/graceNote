import 'package:firebase_core/firebase_core.dart' show FirebaseOptions;
import 'package:grace_note/core/constants/app_constants.dart';

/// Build-time Apple configuration; Firebase identifiers are not credentials.
/// Each build must supply the registration matching its signed bundle ID.
class NativeFirebaseOptions {
  static FirebaseOptions get ios => forIos(
        environment: AppConstants.appEnvironment,
        apiKey: const String.fromEnvironment('FIREBASE_IOS_API_KEY'),
        appId: const String.fromEnvironment('FIREBASE_IOS_APP_ID'),
        senderId: const String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID'),
        projectId: const String.fromEnvironment('FIREBASE_PROJECT_ID'),
        storageBucket: const String.fromEnvironment('FIREBASE_STORAGE_BUCKET'),
      );

  static FirebaseOptions forIos({
    required String environment,
    required String apiKey,
    required String appId,
    required String senderId,
    required String projectId,
    String storageBucket = '',
  }) {
    if (environment != 'development' && environment != 'production') {
      throw StateError('iOS Firebase 환경을 development 또는 production으로 지정하세요.');
    }
    if ([apiKey, appId, senderId, projectId].any((value) => value.trim().isEmpty) ||
        !appId.contains(':ios:')) {
      throw StateError('빌드 대상에 맞는 Firebase iOS 등록 설정이 필요합니다.');
    }
    return FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: senderId,
      projectId: projectId,
      storageBucket: storageBucket.isEmpty ? null : storageBucket,
      iosBundleId: environment == 'development'
          ? 'com.gracenote.graceNote.dev'
          : 'com.gracenote.graceNote',
    );
  }
}
