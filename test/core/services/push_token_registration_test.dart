import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/services/push_token_registration.dart';

void main() {
  test('logout cancels a registration paused before its write', () async {
    final registration = PushTokenRegistration()..enable();
    final pause = Completer<void>();
    var writes = 0;
    final saving = registration.run((isCurrent) async {
      await pause.future;
      if (!isCurrent()) return false;
      writes++;
      return true;
    });
    final logout = registration.disableAndDrain();
    pause.complete();
    await logout;
    expect(await saving, isFalse);
    expect(writes, 0);
  });

  test('logout waits for an already started server write before cleanup',
      () async {
    final registration = PushTokenRegistration()..enable();
    final serverResponse = Completer<void>();
    final events = <String>[];
    final saving = registration.run((_) async {
      events.add('write started');
      await serverResponse.future;
      events.add('write finished');
      return true;
    });
    final logout =
        registration.disableAndDrain().then((_) => events.add('delete'));
    await Future<void>.delayed(Duration.zero);
    expect(events, ['write started']);
    serverResponse.complete();
    await Future.wait([saving, logout]);
    expect(events, ['write started', 'write finished', 'delete']);
    expect(await registration.run((_) async => true), isFalse);
  });

  test('a later login cannot revive the previous registration generation',
      () async {
    final registration = PushTokenRegistration()..enable();
    final pause = Completer<void>();
    final previous = registration.run((isCurrent) async {
      await pause.future;
      return isCurrent();
    });
    final logout = registration.disableAndDrain();
    registration.enable();
    pause.complete();
    await logout;
    expect(await previous, isFalse);
    expect(await registration.run((isCurrent) async => isCurrent()), isTrue);
  });
}
