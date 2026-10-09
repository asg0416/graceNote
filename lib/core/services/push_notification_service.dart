import 'dart:async';
import 'package:go_router/go_router.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:grace_note/core/config/native_firebase_options.dart';
import 'package:grace_note/features/home/presentation/screens/notice_list_screen.dart';
import 'package:grace_note/core/services/push_notification_routing.dart';
import 'package:grace_note/core/services/push_token_registration.dart';

@visibleForTesting
bool isPushPermissionGranted(AuthorizationStatus status) {
  return status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;
}

/// APNs registration is asynchronous after iOS grants notification permission.
/// FCM must not request its token until Apple has supplied the APNs token.
@visibleForTesting
Future<bool> waitForApplePushToken({
  required Future<String?> Function() readToken,
  Future<void> Function(Duration)? wait,
  int attempts = 8,
}) async {
  final sleep = wait ?? Future<void>.delayed;
  for (var attempt = 0; attempt < attempts; attempt++) {
    if ((await readToken())?.isNotEmpty == true) return true;
    if (attempt + 1 < attempts) {
      await sleep(const Duration(milliseconds: 500));
    }
  }
  return false;
}

/// Push 알림 서비스
/// - Firebase 초기화
/// - 알림 권한 요청
/// - FCM 토큰 획득 및 Supabase 저장
/// - 포그라운드 메시지 수신 처리
class PushNotificationService {
  static final PushNotificationService _instance =
      PushNotificationService._internal();
  factory PushNotificationService() => _instance;
  PushNotificationService._internal();

  bool _initialized = false;
  bool _tokenRegistrationEnabled = false;
  final _tokenRegistration = PushTokenRegistration();
  String? _currentToken;
  String? _currentUserId;
  StreamSubscription<String>? _tokenRefreshSubscription;
  late final PushNotificationTapQueue _tapQueue = PushNotificationTapQueue(
    isReady: () =>
        navigatorKey?.currentState != null &&
        navigatorKey?.currentContext != null,
    onNavigate: _navigateToNotificationDestination,
  );

  /// 글로벌 Navigator Key (main.dart에서 설정)
  static GlobalKey<NavigatorState>? navigatorKey;

  String? get currentToken => _currentToken;
  bool get isInitialized => _initialized;

  /// 서비스 초기화 (앱 시작 시 1회 호출)
  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;

    try {
      // 1. Firebase 초기화
      await Firebase.initializeApp(
        options: defaultTargetPlatform == TargetPlatform.iOS
            ? NativeFirebaseOptions.ios
            : null,
      );
      debugPrint('PushNotificationService: Firebase initialized');

      // 2. 포그라운드 메시지 리스너 설정
      FirebaseMessaging.onMessage.listen(_handleForegroundMessage);

      // 3. Android/iOS 알림 탭 이동
      FirebaseMessaging.onMessageOpenedApp.listen((message) {
        _dispatchDeepLink(message.data['link']);
      });
      try {
        final initialMessage =
            await FirebaseMessaging.instance.getInitialMessage();
        _dispatchDeepLink(initialMessage?.data['link']);
      } catch (e) {
        // 초기 메시지를 읽지 못해도 포그라운드/백그라운드 리스너는 유지합니다.
        debugPrint('PushNotificationService: Initial message read error: $e');
      }

      _initialized = true;
      debugPrint('PushNotificationService: Initialized successfully');
    } catch (e) {
      debugPrint('PushNotificationService: Init error: $e');
    }
  }

  /// 알림 권한 요청 + 토큰 저장 (로그인 후 호출)
  /// - 권한이 이미 허용된 경우에도 최신 토큰을 항상 저장
  ///   (OS 또는 Firebase가 토큰을 갱신해도 DB에 반영되도록)
  Future<bool> requestPermissionAndSaveToken() async {
    if (!_initialized || kIsWeb) return false;

    try {
      // 1. 알림 권한 요청 (이미 허용된 경우 팝업 없이 바로 통과)
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      if (isPushPermissionGranted(settings.authorizationStatus)) {
        debugPrint('PushNotificationService: Permission granted');

        // iOS may grant permission before APNs has registered this device.
        // Firebase iOS SDK requires an APNs token before requesting FCM token.
        if (defaultTargetPlatform == TargetPlatform.iOS &&
            !await waitForApplePushToken(
              readToken: FirebaseMessaging.instance.getAPNSToken,
            )) {
          debugPrint('PushNotificationService: APNs token not ready yet');
          return false;
        }

        // 2. FCM 토큰 획득
        _tokenRegistrationEnabled = true;
        _tokenRegistration.enable();
        final token = await FirebaseMessaging.instance.getToken();
        if (token != null) {
          _currentToken = token;
          debugPrint('PushNotificationService: Token acquired');

          // 3. Supabase에 토큰 저장 (항상 upsert → 배포 후 토큰 갱신 대응)
          if (!await _saveTokenToSupabase(token)) return false;

          // 4. 토큰 갱신 리스너 (런타임 중 FCM이 토큰을 교체하는 경우 대응)
          await _tokenRefreshSubscription?.cancel();
          _tokenRefreshSubscription =
              FirebaseMessaging.instance.onTokenRefresh.listen((newToken) {
            if (!_tokenRegistrationEnabled) return;
            _currentToken = newToken;
            debugPrint(
                'PushNotificationService: Token refreshed, updating DB...');
            _saveTokenToSupabase(newToken);
          });

          return true;
        }
      } else {
        debugPrint('PushNotificationService: Permission denied');
      }
    } catch (e) {
      debugPrint('PushNotificationService: Error: $e');
    }
    return false;
  }

  /// FCM 토큰을 Supabase에 저장
  Future<bool> _saveTokenToSupabase(String token) => _tokenRegistration.run(
        (isCurrent) => _persistTokenToSupabase(token, isCurrent),
      );

  Future<bool> _persistTokenToSupabase(
    String token,
    bool Function() isCurrent,
  ) async {
    try {
      if (!_tokenRegistrationEnabled || !isCurrent()) return false;
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) {
        debugPrint(
            'PushNotificationService: No user logged in, skipping token save');
        return false;
      }
      _currentUserId = userId;

      final deviceInfo = 'native:${defaultTargetPlatform.name}';

      // 같은 토큰이 다른 사용자에게 등록되어 있으면 삭제 (기기 전환 대응)
      await Supabase.instance.client
          .from('fcm_tokens')
          .delete()
          .eq('token', token)
          .neq('user_id', userId);

      if (!isCurrent() ||
          Supabase.instance.client.auth.currentUser?.id != userId) {
        return false;
      }

      await Supabase.instance.client.from('fcm_tokens').upsert(
        {
          'user_id': userId,
          'token': token,
          'device_info': deviceInfo,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        },
        onConflict: 'user_id,token',
      );
      debugPrint('PushNotificationService: Token saved to Supabase');
      return true;
    } catch (e) {
      debugPrint('PushNotificationService: Failed to save token: $e');
      return false;
    }
  }

  /// 로그아웃 시 토큰 제거
  Future<void> removeToken() async {
    // In-flight refresh callbacks must not re-register the token while the
    // logout cleanup is running.
    _tokenRegistrationEnabled = false;
    // Stop refresh callbacks even if removing the server registration fails.
    await _tokenRefreshSubscription?.cancel();
    _tokenRefreshSubscription = null;
    await _tokenRegistration.disableAndDrain();

    final token = _currentToken;
    final userId =
        _currentUserId ?? Supabase.instance.client.auth.currentUser?.id;
    try {
      if (userId != null && token != null) {
        await Supabase.instance.client
            .from('fcm_tokens')
            .delete()
            .eq('user_id', userId)
            .eq('token', token);
        debugPrint('PushNotificationService: Token removed');
      }
    } catch (e) {
      debugPrint('PushNotificationService: Failed to remove token: $e');
    } finally {
      _currentToken = null;
      _currentUserId = null;
    }

    // Remove the device registration as well. This prevents a later login on
    // the same device from inheriting the old FCM registration. It is best
    // effort because Firebase may not have been initialized in an offline
    // logout or in a test environment.
    try {
      if (Firebase.apps.isNotEmpty) {
        await FirebaseMessaging.instance.deleteToken();
      }
    } catch (e) {
      debugPrint('PushNotificationService: Failed to delete local token: $e');
    }
  }

  /// 포그라운드 메시지 핸들러
  void _handleForegroundMessage(RemoteMessage message) {
    debugPrint('PushNotificationService: Foreground message received');

    final data = message.data;
    final title = data['title'] ?? message.notification?.title ?? '그루';
    final body = data['body'] ?? message.notification?.body ?? '';
    final context = navigatorKey?.currentContext;
    if (context != null && title.isNotEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text('$title\n$body'),
        action: SnackBarAction(
          label: '보기',
          onPressed: () => _dispatchDeepLink(data['link']),
        ),
      ));
    }
  }

  /// 앱 라우터 연결 뒤 대기 중인 네이티브 알림 탭을 처리한다.
  void checkInitialDeepLink() {
    _flushQueuedNotificationTap();
  }

  void _dispatchDeepLink(String? link) {
    _tapQueue.dispatch(link);
    if (_tapQueue.hasPending) _flushQueuedNotificationTap();
  }

  void _flushQueuedNotificationTap() {
    _tapQueue.flush();
    if (_tapQueue.hasPending) {
      // The first post-frame callback can run before the router navigator has
      // attached. Give it one more frame before treating the tap as failed.
      Future<void>.delayed(const Duration(milliseconds: 250), _tapQueue.flush);
    }
  }

  /// 딥링크 경로에 따라 화면 이동
  bool _navigateToNotificationDestination(
      PushNotificationDestination destination) {
    final nav = navigatorKey?.currentState;
    final context = navigatorKey?.currentContext;
    if (nav == null || context == null) {
      debugPrint('PushNotificationService: Navigator not available yet');
      return false;
    }

    try {
      switch (destination.kind) {
        case PushNotificationDestinationKind.router:
          GoRouter.of(context).go(destination.location);
          return true;
        case PushNotificationDestinationKind.notices:
          nav.push(MaterialPageRoute(builder: (_) => const NoticeListScreen()));
          return true;
      }
    } catch (e) {
      debugPrint('PushNotificationService: Deep link navigation error: $e');
      return false;
    }
  }
}
