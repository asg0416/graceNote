import 'package:flutter/foundation.dart';

/// 알림 payload가 앱 안에서 열 수 있는 목적지로 해석된 결과입니다.
enum PushNotificationDestinationKind {
  router,
  notices,
}

@immutable
class PushNotificationDestination {
  final PushNotificationDestinationKind kind;
  final String location;

  const PushNotificationDestination._({
    required this.kind,
    required this.location,
  });

  /// 외부 URL이나 등록되지 않은 경로는 알림에서 열지 않습니다.
  ///
  /// 서버 payload는 외부 입력으로 취급하므로,
  /// GoRouter에 전달하기 전에 허용 목록으로 좁힙니다.
  static PushNotificationDestination? parse(String? rawLink) {
    final link = rawLink?.trim();
    if (link == null || link.isEmpty) return null;

    final uri = Uri.tryParse(link);
    if (uri == null || uri.hasScheme || uri.hasAuthority) return null;

    switch (uri.path) {
      case '/attendance/share':
        // 이 화면은 extra payload가 필요한 공유 화면이므로 알림 클릭은
        // 안전하게 출석 탭으로만 이동시킵니다.
        return const PushNotificationDestination._(
          kind: PushNotificationDestinationKind.router,
          location: '/attendance',
        );
      case '/attendance':
      case '/prayer':
      case '/personal-devotion':
      case '/my-prayer-history':
        return PushNotificationDestination._(
          kind: PushNotificationDestinationKind.router,
          location: uri.toString(),
        );
      case '/home/notices':
      case '/more/notices':
      case '/notices':
        return const PushNotificationDestination._(
          kind: PushNotificationDestinationKind.notices,
          location: '/more/notices',
        );
      default:
        return null;
    }
  }

  @override
  bool operator ==(Object other) {
    return other is PushNotificationDestination &&
        other.kind == kind &&
        other.location == location;
  }

  @override
  int get hashCode => Object.hash(kind, location);
}

typedef PushNotificationNavigate = bool Function(
  PushNotificationDestination destination,
);

/// 네비게이터가 아직 만들어지지 않은 시점의 클릭을 보관합니다.
///
/// 앱 시작 직후의 `getInitialMessage`와 백그라운드 알림 클릭은
/// 서로 다른 시점에 도착할 수 있습니다. 같은 목적지의 빠른 중복 클릭은
/// 한 번만 전달하고, 실제 이동 실패 시에는 다음 flush에서 재시도합니다.
class PushNotificationTapQueue {
  final bool Function() isReady;
  final PushNotificationNavigate onNavigate;
  final DateTime Function() _now;
  final Duration duplicateWindow;

  final List<PushNotificationDestination> _pending = [];
  PushNotificationDestination? _lastDelivered;
  DateTime? _lastDeliveredAt;

  PushNotificationTapQueue({
    required this.isReady,
    required this.onNavigate,
    DateTime Function()? now,
    this.duplicateWindow = const Duration(seconds: 1),
  }) : _now = now ?? DateTime.now;

  @visibleForTesting
  List<PushNotificationDestination> get pending =>
      List<PushNotificationDestination>.unmodifiable(_pending);

  bool get hasPending => _pending.isNotEmpty;

  void dispatch(String? rawLink) {
    final destination = PushNotificationDestination.parse(rawLink);
    if (destination == null) return;

    if (!isReady()) {
      _enqueue(destination);
      return;
    }
    _deliver(destination);
  }

  /// 네비게이터가 준비된 뒤 보관된 클릭을 순서대로 전달합니다.
  void flush() {
    if (!isReady() || _pending.isEmpty) return;

    final pending = List<PushNotificationDestination>.from(_pending);
    _pending.clear();
    for (final destination in pending) {
      _deliver(destination);
    }
  }

  void _enqueue(PushNotificationDestination destination) {
    if (!_pending.contains(destination)) _pending.add(destination);
  }

  void _deliver(PushNotificationDestination destination) {
    final now = _now();
    final isDuplicate = _lastDelivered == destination &&
        _lastDeliveredAt != null &&
        now.difference(_lastDeliveredAt!) <= duplicateWindow;
    if (isDuplicate) return;

    if (!onNavigate(destination)) {
      _enqueue(destination);
      return;
    }

    _lastDelivered = destination;
    _lastDeliveredAt = now;
  }
}
