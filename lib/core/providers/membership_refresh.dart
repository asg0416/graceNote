import 'dart:async';

/// Serializes membership reads and discards results superseded by newer events.
class MembershipRefresh {
  MembershipRefresh({
    required this.load,
    required this.publish,
    this.onError,
    this.retryDelay = const Duration(seconds: 2),
  });

  final Future<List<Map<String, dynamic>>> Function() load;
  final void Function(List<Map<String, dynamic>>) publish;
  final void Function(Object)? onError;
  final Duration retryDelay;
  bool _running = false;
  bool _pending = false;
  bool _disposed = false;
  Timer? _retry;

  void request() {
    if (_disposed) {
      return;
    }
    _retry?.cancel();
    _pending = true;
    if (!_running) {
      unawaited(_drain());
    }
  }

  Future<void> _drain() async {
    _running = true;
    try {
      while (_pending && !_disposed) {
        _pending = false;
        try {
          final rows = await load();
          if (!_disposed && !_pending) {
            publish(rows);
          }
        } catch (error) {
          onError?.call(error);
          if (!_disposed && !_pending) {
            // A transport failure is not a membership revocation. Keep the
            // last successfully loaded UI state until a real read replaces it.
            // Server authorization continues to govern every data operation.
            _retry = Timer(retryDelay, request);
          }
        }
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    _pending = false;
    _retry?.cancel();
  }
}
