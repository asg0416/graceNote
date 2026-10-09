import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/providers/data_providers.dart';

final _testAccountIdProvider = StateProvider<String?>((ref) => 'account-a');
final _testMembershipsProvider = StateProvider<List<Map<String, dynamic>>>(
  (ref) => [
    {
      'group_id': 'group-a',
      'phase2_membership_id': 'membership-a',
      'role_in_group': 'leader',
      'membership_status': 'active',
    },
  ],
);

List<Map<String, dynamic>> _presentMembership(String role) => [
      {
        'group_id': 'group-a',
        'phase2_membership_id': 'membership-a',
        'role_in_group': role,
        'membership_status': 'active',
      },
    ];

Future<void> _flushEvents() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test('조별 출석 집계는 present만 조원별로 센다', () {
    final counts = countPresentAttendanceByMember([
      {'directory_member_id': 'member-a', 'status': 'present'},
      {'directory_member_id': 'member-a', 'status': 'late'},
      {'directory_member_id': 'member-a', 'status': 'present'},
      {'directory_member_id': 'member-b', 'status': 'absent'},
      {'directory_member_id': 'member-c', 'status': 'present'},
      {'directory_member_id': null, 'status': 'present'},
    ]);

    expect(counts, {'member-a': 2, 'member-c': 1});
  });

  test('등반 실시간 구독은 계정과 소속 권한 변경 때 분리되고 회수된다', () async {
    final accountAKey = groupAttendanceStreamScopeKey(
      'account-a',
      'group-a',
      _presentMembership('leader'),
    );
    final accountBKey = groupAttendanceStreamScopeKey(
      'account-b',
      'group-a',
      _presentMembership('leader'),
    );
    final memberRoleKey = groupAttendanceStreamScopeKey(
      'account-b',
      'group-a',
      _presentMembership('member'),
    );
    expect(accountAKey, isNot(accountBKey));
    expect(accountBKey, isNot(memberRoleKey));

    final rowsA = StreamController<List<Map<String, dynamic>>>.broadcast();
    final rowsB = StreamController<List<Map<String, dynamic>>>.broadcast();
    final accountASubscribed = Completer<void>();
    final accountBSubscribed = Completer<void>();
    var accountACancelled = false;
    var accountBCancelled = false;
    rowsA.onCancel = () => accountACancelled = true;
    rowsB.onCancel = () => accountBCancelled = true;

    final container = ProviderContainer(
      overrides: [
        prayerFeedAuthenticatedAccountIdProvider.overrideWith(
          (ref) => ref.watch(_testAccountIdProvider),
        ),
        userGroupsProvider.overrideWith(
          (ref) => Stream.value(ref.watch(_testMembershipsProvider)),
        ),
        groupAttendanceRowsProvider(accountAKey).overrideWith((ref) {
          if (!accountASubscribed.isCompleted) {
            accountASubscribed.complete();
          }
          return rowsA.stream;
        }),
        groupAttendanceRowsProvider(accountBKey).overrideWith((ref) {
          if (!accountBSubscribed.isCompleted) {
            accountBSubscribed.complete();
          }
          return rowsB.stream;
        }),
      ],
    );
    final accountAData = Completer<void>();
    final accountBData = Completer<void>();
    final permissionRevoked = Completer<void>();
    final subscription = container.listen(
      groupClimbingProgressProvider('group-a'),
      (previous, next) {
        final value = next.valueOrNull;
        if (value?['member-a'] == 2 && !accountAData.isCompleted) {
          accountAData.complete();
        }
        if (value?['member-b'] == 1 && !accountBData.isCompleted) {
          accountBData.complete();
        }
        if (next.hasValue && value!.isEmpty && !permissionRevoked.isCompleted) {
          permissionRevoked.complete();
        }
      },
      fireImmediately: true,
    );

    addTearDown(() async {
      subscription.close();
      container.dispose();
      await rowsA.close();
      await rowsB.close();
    });

    await accountASubscribed.future.timeout(const Duration(seconds: 2));
    rowsA.add([
      {'directory_member_id': 'member-a', 'status': 'present'},
      {'directory_member_id': 'member-a', 'status': 'present'},
    ]);
    await accountAData.future.timeout(const Duration(seconds: 2));

    container.read(_testAccountIdProvider.notifier).state = 'account-b';
    await accountBSubscribed.future.timeout(const Duration(seconds: 2));
    rowsB.add([
      {'directory_member_id': 'member-b', 'status': 'present'},
    ]);
    await accountBData.future.timeout(const Duration(seconds: 2));
    expect(accountACancelled, isTrue);

    container.read(_testMembershipsProvider.notifier).state =
        _presentMembership('member');
    await permissionRevoked.future.timeout(const Duration(seconds: 2));
    await _flushEvents();
    expect(accountBCancelled, isTrue);
    expect(container.read(groupClimbingProgressProvider('group-a')).valueOrNull,
        isEmpty);
  });
}
