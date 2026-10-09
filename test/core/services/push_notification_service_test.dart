import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/services/push_notification_routing.dart';
import 'package:grace_note/core/services/push_notification_service.dart';

void main() {
  group('알림 권한 경계', () {
    test('허용 또는 임시 허용만 토큰 발급 대상으로 분류한다', () {
      expect(
        isPushPermissionGranted(AuthorizationStatus.authorized),
        isTrue,
      );
      expect(
        isPushPermissionGranted(AuthorizationStatus.provisional),
        isTrue,
      );
    });

    test('거부·미결정 상태에서는 토큰 발급 대상으로 분류하지 않는다', () {
      expect(isPushPermissionGranted(AuthorizationStatus.denied), isFalse);
      expect(
        isPushPermissionGranted(AuthorizationStatus.notDetermined),
        isFalse,
      );
    });
  });

  group('iOS APNs 토큰 준비', () {
    test('Apple 토큰이 늦게 도착하면 FCM 요청 전까지 잠시 기다린다', () async {
      var reads = 0;
      var waits = 0;
      final ready = await waitForApplePushToken(
        readToken: () async => ++reads == 3 ? 'apple-device-token' : null,
        wait: (_) async => waits++,
      );
      expect(ready, isTrue);
      expect(reads, 3);
      expect(waits, 2);
    });

    test('Apple 토큰이 끝내 없으면 FCM 등록을 진행하지 않는다', () async {
      var reads = 0;
      final ready = await waitForApplePushToken(
        readToken: () async {
          reads++;
          return null;
        },
        wait: (_) async {},
        attempts: 3,
      );
      expect(ready, isFalse);
      expect(reads, 3);
    });
  });

  group('알림 내부 경로 해석', () {
    test('현재 앱 경로와 기존 공지 경로를 허용한다', () {
      final prayer =
          PushNotificationDestination.parse('/prayer?week=2026-09-06');
      expect(prayer?.kind, PushNotificationDestinationKind.router);
      expect(prayer?.location, '/prayer?week=2026-09-06');

      final notice = PushNotificationDestination.parse('/home/notices');
      expect(notice?.kind, PushNotificationDestinationKind.notices);
      expect(notice?.location, '/more/notices');
    });

    test('공유 출석 링크는 extra 없는 출석 탭으로 제한한다', () {
      final destination = PushNotificationDestination.parse(
          '/attendance/share?groupId=private');
      expect(destination?.kind, PushNotificationDestinationKind.router);
      expect(destination?.location, '/attendance');
    });

    test('외부 URL과 등록되지 않은 경로는 거부한다', () {
      expect(
        PushNotificationDestination.parse('https://example.com/prayer'),
        isNull,
      );
      expect(PushNotificationDestination.parse('//example.com/prayer'), isNull);
      expect(PushNotificationDestination.parse('/admin/users'), isNull);
      expect(PushNotificationDestination.parse('prayer'), isNull);
    });
  });

  group('알림 클릭 대기열', () {
    test('네비게이터 준비 전 클릭을 보관하고 준비 후 한 번 전달한다', () {
      var ready = false;
      var now = DateTime(2026, 9, 9, 12);
      final delivered = <PushNotificationDestination>[];
      final queue = PushNotificationTapQueue(
        isReady: () => ready,
        now: () => now,
        onNavigate: (destination) {
          delivered.add(destination);
          return true;
        },
      );

      queue.dispatch('/prayer');
      queue.dispatch('/prayer');
      expect(queue.pending, hasLength(1));
      expect(delivered, isEmpty);

      ready = true;
      queue.flush();
      expect(delivered, hasLength(1));
      expect(queue.pending, isEmpty);

      // 같은 클릭 이벤트가 빠르게 중복 도착해도 화면을 두 번 열지 않는다.
      queue.dispatch('/prayer');
      expect(delivered, hasLength(1));

      now = now.add(const Duration(seconds: 2));
      queue.dispatch('/prayer');
      expect(delivered, hasLength(2));
    });

    test('실제 이동 실패는 클릭을 버리지 않고 재시도 대기한다', () {
      var ready = true;
      var shouldNavigate = false;
      final queue = PushNotificationTapQueue(
        isReady: () => ready,
        onNavigate: (_) => shouldNavigate,
      );

      queue.dispatch('/personal-devotion');
      expect(queue.pending, hasLength(1));

      shouldNavigate = true;
      queue.flush();
      expect(queue.pending, isEmpty);
    });
  });
}
