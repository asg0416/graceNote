import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _CountingRepository extends GraceNoteRepository {
  int weeklyFeedReads = 0;
  int weekLookups = 0;
  final List<bool> createWeekPermissions = [];
  final List<String> weekIds = [];

  _CountingRepository()
      : super(client: SupabaseClient('http://localhost', 'test-key'));

  @override
  Future<String?> getOrCreateWeek(
    String churchId,
    DateTime date, {
    bool createIfMissing = false,
  }) async {
    weekLookups++;
    createWeekPermissions.add(createIfMissing);
    return 'week-${prayerWeekCacheKey(date)}';
  }

  @override
  Future<Map<String, dynamic>> getPrayerWeeklyFeed(
    String groupId,
    String weekId,
  ) async {
    weeklyFeedReads++;
    weekIds.add(weekId);
    return {'prayers': [], 'record_submission': null};
  }
}

final _testAuthenticatedAccountIdProvider =
    StateProvider<String?>((ref) => 'account-a');

String _feedKey({
  String accountId = 'account-a',
  String workspaceKey = 'leader-group-a',
  String resourceId = 'group-1',
  DateTime? date,
}) =>
    prayerFeedCacheKey(
      accountId: accountId,
      workspaceKey: workspaceKey,
      resourceId: resourceId,
      churchId: 'church-1',
      date: date ?? DateTime(2026, 9, 13),
    );

void main() {
  test('기도소식 주차 키는 선택 날짜를 해당 주 일요일로 정규화한다', () {
    expect(prayerWeekCacheKey(DateTime(2026, 9, 16)), '2026-09-13');
    expect(prayerWeekCacheKey(DateTime(2026, 9, 13)), '2026-09-13');
  });

  test('같은 주차로 돌아오면 5분 캐시가 서버 데이터 조회를 재사용한다', () async {
    final repository = _CountingRepository();
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repository),
        userGroupsProvider.overrideWith((ref) => Stream.value([])),
        prayerFeedAuthenticatedAccountIdProvider.overrideWith(
          (ref) => ref.watch(_testAuthenticatedAccountIdProvider),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(userGroupsProvider.future);
    final firstWeek = _feedKey();
    final secondWeek = _feedKey(date: DateTime(2026, 9, 20));
    await container.read(weeklyPrayerFeedDataProvider(firstWeek).future);
    await container.read(weeklyPrayerFeedDataProvider(secondWeek).future);
    await container.read(weeklyPrayerFeedDataProvider(firstWeek).future);

    expect(repository.weeklyFeedReads, 2);
    expect(repository.weekLookups, 2);
    expect(repository.weekIds, ['week-2026-09-13', 'week-2026-09-20']);
  });

  test('계정과 활성 공간이 달라지면 같은 주차도 캐시를 공유하지 않는다', () async {
    final repository = _CountingRepository();
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repository),
        userGroupsProvider.overrideWith((ref) => Stream.value([])),
        prayerFeedAuthenticatedAccountIdProvider.overrideWith(
          (ref) => ref.watch(_testAuthenticatedAccountIdProvider),
        ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(weeklyPrayerFeedDataProvider(_feedKey()).future);
    await container.read(
        weeklyPrayerFeedDataProvider(_feedKey(workspaceKey: 'personal'))
            .future);
    expect(repository.weeklyFeedReads, 2);

    container.read(_testAuthenticatedAccountIdProvider.notifier).state =
        'account-b';
    final oldAccountResult =
        await container.read(weeklyPrayerFeedDataProvider(_feedKey()).future);
    expect(oldAccountResult['prayers'], isEmpty);
    expect(repository.weeklyFeedReads, 2);

    final otherAccountKey = _feedKey(accountId: 'account-b');
    await container.read(weeklyPrayerFeedDataProvider(otherAccountKey).future);
    expect(repository.weeklyFeedReads, 3);
  });

  test('권한 변경은 해당 주차를 다시 읽고 로그아웃 시 남은 provider를 비운다', () async {
    final repository = _CountingRepository();
    final memberships =
        StreamController<List<Map<String, dynamic>>>.broadcast();
    final container = ProviderContainer(
      overrides: [
        repositoryProvider.overrideWithValue(repository),
        userGroupsProvider.overrideWith((ref) => memberships.stream),
        prayerFeedAuthenticatedAccountIdProvider.overrideWith(
          (ref) => ref.watch(_testAuthenticatedAccountIdProvider),
        ),
      ],
    );
    addTearDown(memberships.close);
    addTearDown(container.dispose);

    memberships.add([]);
    final key = _feedKey();
    await container.read(weeklyPrayerFeedDataProvider(key).future);
    expect(repository.createWeekPermissions, [false]);
    expect(repository.weeklyFeedReads, 1);

    memberships.add([
      {'church_id': 'church-1', 'role_in_group': 'leader'}
    ]);
    await Future<void>.delayed(Duration.zero);
    await container.read(weeklyPrayerFeedDataProvider(key).future);
    expect(repository.createWeekPermissions, [false, true]);
    expect(repository.weeklyFeedReads, 2);

    container.read(_testAuthenticatedAccountIdProvider.notifier).state = null;
    final loggedOutResult =
        await container.read(weeklyPrayerFeedDataProvider(key).future);
    expect(loggedOutResult['prayers'], isEmpty);
    expect(repository.weeklyFeedReads, 2);
  });
}
