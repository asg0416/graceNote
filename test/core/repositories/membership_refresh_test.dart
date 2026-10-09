import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/membership_refresh.dart';

void main() {
  testWidgets(
      'failed refresh retains the confirmed role and recovers with one retry',
      (tester) async {
    var calls = 0;
    final events = <List<Map<String, dynamic>>>[];
    final refresh = MembershipRefresh(
        load: () async {
          calls++;
          if (calls == 2) throw StateError('offline');
          return [
            {'role': calls == 1 ? 'leader' : 'member'}
          ];
        },
        publish: events.add);
    refresh.request();
    await tester.pump();
    refresh.request();
    await tester.pump();
    expect(events.last.single['role'], 'leader');
    expect(events, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(events.last.single['role'], 'member');
    expect(calls, 3);
    refresh.dispose();
  });

  testWidgets(
      'new events discard stale results and coalesce into one next read',
      (tester) async {
    final first = Completer<List<Map<String, dynamic>>>();
    var calls = 0;
    final events = <List<Map<String, dynamic>>>[];
    final refresh = MembershipRefresh(
        load: () {
          calls++;
          return calls == 1 ? first.future : Future.value([]);
        },
        publish: events.add);
    refresh.request();
    refresh.request();
    refresh.request();
    expect(calls, 1);
    first.complete([
      {'role': 'leader'}
    ]);
    await tester.pump();
    expect(calls, 2);
    expect(events, [isEmpty]);
    refresh.dispose();
  });

  testWidgets('dispose suppresses pending read and cancels future retries',
      (tester) async {
    final pending = Completer<List<Map<String, dynamic>>>();
    var calls = 0;
    final events = <List<Map<String, dynamic>>>[];
    final refresh = MembershipRefresh(
        load: () {
          calls++;
          return pending.future;
        },
        publish: events.add);
    refresh.request();
    refresh.dispose();
    pending.completeError(StateError('disposed'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    refresh.request();
    expect(calls, 1);
    expect(events, isEmpty);
  });

  testWidgets('new request replaces retry timer without duplicate reads',
      (tester) async {
    var calls = 0;
    final refresh = MembershipRefresh(
        load: () async {
          if (++calls == 1) throw StateError('offline');
          return [];
        },
        publish: (_) {});
    refresh.request();
    await tester.pump();
    refresh.request();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(calls, 2);
    refresh.dispose();
  });
}
