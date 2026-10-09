import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/providers/data_providers.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:grace_note/features/prayer/presentation/widgets/prayer_card.dart';

void main() {
  testWidgets('기도 버튼은 응답을 기다리지 않고 즉시 상태와 인원수를 반영한다', (tester) async {
    final repository = _FakePrayerRepository();
    await tester.pumpWidget(_harness(repository));
    await _pumpFrames(tester);

    await tester.tap(find.text('함께 기도하기'));
    await tester.pump();

    expect(repository.requests, hasLength(1));
    expect(find.text('함께 기도 중'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    repository.requests.single.completer.complete();
    await _pumpFrames(tester);

    expect(repository.isActive('account-a', 'prayer-a', 'pray'), isTrue);
    expect(find.text('함께 기도 중'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('요청 중 빠른 연속 탭은 순서대로 처리해 마지막 의도를 저장한다', (tester) async {
    final repository = _FakePrayerRepository();
    await tester.pumpWidget(_harness(repository));
    await _pumpFrames(tester);

    await tester.tap(find.text('함께 기도하기'));
    await tester.pump();
    await tester.tap(find.text('함께 기도 중'));
    await tester.pump();

    expect(repository.requests, hasLength(1));
    expect(find.text('함께 기도하기'), findsOneWidget);
    expect(find.text('1'), findsNothing);

    repository.requests[0].completer.complete();
    await tester.pump();
    await tester.pump();

    expect(repository.requests, hasLength(2));
    expect(repository.isActive('account-a', 'prayer-a', 'pray'), isTrue);

    repository.requests[1].completer.complete();
    await _pumpFrames(tester);

    expect(repository.isActive('account-a', 'prayer-a', 'pray'), isFalse);
    expect(find.text('함께 기도하기'), findsOneWidget);
    expect(find.text('1'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('저장 성공 직후 새 목록 응답이 늦어도 취소 의도를 유지한다', (tester) async {
    final repository = _FakePrayerRepository();
    await tester.pumpWidget(_harness(repository));
    await _pumpFrames(tester);
    repository.deferNextInteractionRead();

    await tester.tap(find.text('보관하기'));
    await tester.pump();
    repository.requests.single.completer.complete();
    await tester.pump();
    await tester.pump();

    expect(repository.isActive('account-a', 'prayer-a', 'save'), isTrue);
    expect(find.text('보관 중'), findsOneWidget);
    expect(find.text('보관 목록: 1'), findsOneWidget);
    expect(repository.interactionReads, 2);
    expect(repository.deferredInteractionRead!.isCompleted, isFalse);

    await tester.tap(find.text('보관 중'));
    await tester.pump();

    expect(find.text('보관하기'), findsOneWidget);
    expect(repository.requests, hasLength(2));

    repository.requests[1].completer.complete();
    repository.deferredInteractionRead!.complete();
    await _pumpFrames(tester);

    expect(repository.isActive('account-a', 'prayer-a', 'save'), isFalse);
    expect(find.text('보관하기'), findsOneWidget);
    expect(find.text('보관 목록: 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('보관 요청 실패는 낙관 상태를 되돌리고 기도 버튼 상태를 보존한다', (tester) async {
    final repository = _FakePrayerRepository();
    await tester.pumpWidget(_harness(repository));
    await _pumpFrames(tester);

    await tester.tap(find.text('보관하기'));
    await tester.pump();

    expect(find.text('보관 중'), findsOneWidget);
    expect(repository.requests, hasLength(1));

    repository.requests.single.completer.completeError(
      StateError('synthetic failure'),
    );
    await _pumpFrames(tester);

    expect(find.text('보관하기'), findsOneWidget);
    expect(find.text('함께 기도하기'), findsOneWidget);
    expect(repository.isActive('account-a', 'prayer-a', 'save'), isFalse);
    expect(find.text('동작에 실패했습니다.'), findsOneWidget);

    await tester.tap(find.text('함께 기도하기'));
    await tester.pump();
    expect(find.text('함께 기도 중'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    repository.requests[1].completer.completeError(
      StateError('synthetic prayer failure'),
    );
    await _pumpFrames(tester);

    expect(find.text('함께 기도하기'), findsOneWidget);
    expect(find.text('1'), findsNothing);
    expect(repository.isActive('account-a', 'prayer-a', 'pray'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('계정이 바뀐 뒤 이전 요청 응답은 새 계정 카드에 반영되지 않는다', (tester) async {
    final repository = _FakePrayerRepository();
    final profiles = StreamController<ProfileModel?>();
    addTearDown(profiles.close);
    profiles.add(_profile('account-a'));

    await tester.pumpWidget(_harness(repository, profiles: profiles.stream));
    await _pumpFrames(tester);

    await tester.tap(find.text('함께 기도하기'));
    await tester.pump();
    expect(find.text('함께 기도 중'), findsOneWidget);

    profiles.add(_profile('account-b'));
    await _pumpFrames(tester);
    expect(find.text('함께 기도하기'), findsOneWidget);

    repository.requests.single.completer.complete();
    await _pumpFrames(tester);

    expect(repository.isActive('account-a', 'prayer-a', 'pray'), isTrue);
    expect(repository.isActive('account-b', 'prayer-a', 'pray'), isFalse);
    expect(find.text('함께 기도하기'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Widget _harness(
  _FakePrayerRepository repository, {
  Stream<ProfileModel?>? profiles,
}) {
  return ProviderScope(
    overrides: [
      repositoryProvider.overrideWithValue(repository),
      userProfileProvider.overrideWith(
        (ref) => profiles ?? Stream.value(_profile('account-a')),
      ),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const PrayerCard(
              prayerId: 'prayer-a',
              groupName: '청년부',
              name: '테스트 작성자',
              profileId: 'author-a',
              content: '테스트 기도 제목',
              togetherCount: 0,
            ),
            Consumer(
              builder: (context, ref, child) {
                final saved = ref.watch(savedPrayersProvider('account-a'));
                return Text('보관 목록: ${saved.valueOrNull?.length ?? 0}');
              },
            ),
          ],
        ),
      ),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

ProfileModel _profile(String id) => ProfileModel(
      id: id,
      fullName: id,
      churchId: 'church-a',
    );

class _FakePrayerRepository implements GraceNoteRepository {
  final List<_PendingToggle> requests = [];
  final List<Map<String, String>> interactions = [];
  int interactionReads = 0;
  Completer<void>? nextInteractionRead;
  Completer<void>? deferredInteractionRead;

  void deferNextInteractionRead() {
    final barrier = Completer<void>();
    nextInteractionRead = barrier;
    deferredInteractionRead = barrier;
  }

  @override
  Future<List<Map<String, dynamic>>> getPrayerInteractions(
    String profileId,
  ) async {
    interactionReads++;
    final readBarrier = nextInteractionRead;
    if (readBarrier != null) {
      nextInteractionRead = null;
      await readBarrier.future;
    }
    return interactions
        .where((row) => row['profile_id'] == profileId)
        .map((row) => {
              'prayer_id': row['prayer_id'],
              'interaction_type': row['interaction_type'],
            })
        .toList();
  }

  @override
  Future<List<Map<String, dynamic>>> getSavedPrayers(String profileId) async =>
      interactions
          .where((row) =>
              row['profile_id'] == profileId &&
              row['interaction_type'] == 'save')
          .map((row) => {
                'id': row['prayer_id'],
                'prayer_id': row['prayer_id'],
              })
          .toList();

  @override
  Future<void> togglePrayerInteraction({
    required String prayerId,
    required String profileId,
    required String type,
  }) {
    final request = _PendingToggle(
      prayerId: prayerId,
      profileId: profileId,
      type: type,
    );
    requests.add(request);
    return request.completer.future.then((_) {
      final existingIndex = interactions.indexWhere((row) =>
          row['prayer_id'] == prayerId &&
          row['profile_id'] == profileId &&
          row['interaction_type'] == type);
      if (existingIndex >= 0) {
        interactions.removeAt(existingIndex);
      } else {
        interactions.add({
          'prayer_id': prayerId,
          'profile_id': profileId,
          'interaction_type': type,
        });
      }
    });
  }

  bool isActive(String profileId, String prayerId, String type) =>
      interactions.any((row) =>
          row['profile_id'] == profileId &&
          row['prayer_id'] == prayerId &&
          row['interaction_type'] == type);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PendingToggle {
  _PendingToggle({
    required this.prayerId,
    required this.profileId,
    required this.type,
  });

  final String prayerId;
  final String profileId;
  final String type;
  final Completer<void> completer = Completer<void>();
}
