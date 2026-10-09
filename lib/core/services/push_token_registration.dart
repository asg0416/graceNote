/// Tracks asynchronous token writes so logout can drain them before deletion.
class PushTokenRegistration {
  bool _enabled = false;
  int _generation = 0;
  final Set<Future<bool>> _pending = {};

  void enable() {
    _enabled = true;
  }

  Future<bool> run(Future<bool> Function(bool Function()) write) {
    if (!_enabled) return Future.value(false);
    final generation = _generation;
    final operation = Future<bool>.sync(
      () => write(() => _enabled && generation == _generation),
    );
    _pending.add(operation);
    return operation.whenComplete(() => _pending.remove(operation));
  }

  Future<void> disableAndDrain() async {
    _enabled = false;
    _generation++;
    await Future.wait(_pending.toList());
  }
}
