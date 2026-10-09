import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:grace_note/features/personal_devotion/data/personal_devotion_repository.dart';
import 'package:grace_note/features/personal_devotion/domain/personal_devotion.dart';
import 'package:grace_note/features/personal_devotion/presentation/providers/personal_devotion_providers.dart';
import 'package:grace_note/features/personal_devotion/presentation/screens/personal_devotion_screen.dart';
import 'package:grace_note/features/personal_devotion/presentation/widgets/personal_prayer_mark_button.dart';

class _FakePersonalDevotionRepository implements PersonalDevotionRepository {
  _FakePersonalDevotionRepository(this.devotions);

  final List<PersonalDevotion> devotions;
  final List<PersonalPrayerDay> prayerDays = [];
  final List<PersonalDevotionDraft> createdDrafts = [];
  int prayerMarkCalls = 0;
  Completer<PersonalPrayerDay>? prayerMarkCompleter;
  Object? prayerMarkError;
  String? lastUpdatedId;
  PersonalDevotionDraft? lastUpdatedDraft;

  @override
  Future<List<PersonalDevotion>> listDevotions() async => devotions;

  @override
  Future<PersonalDevotion> createDevotion(PersonalDevotionDraft draft) async {
    createdDrafts.add(draft);
    return sampleDevotion(
      id: 'created-${createdDrafts.length}',
      kind: draft.kind,
    );
  }

  @override
  Future<PersonalDevotion> updateDevotion({
    required String id,
    required PersonalDevotionDraft draft,
  }) async {
    lastUpdatedId = id;
    lastUpdatedDraft = draft;
    return sampleDevotion(id: id, kind: draft.kind);
  }

  @override
  Future<void> deleteDevotion(String id) {
    throw UnimplementedError();
  }

  @override
  Future<List<PersonalPrayerDay>> listPrayerDays(String devotionId) async {
    return prayerDays
        .where((day) => day.devotionId == devotionId)
        .toList(growable: false);
  }

  @override
  Future<PersonalPrayerDay> markDevotionPrayer(String devotionId) {
    prayerMarkCalls++;
    final completer = prayerMarkCompleter;
    if (completer != null) return completer.future;
    final error = prayerMarkError;
    if (error != null) return Future<PersonalPrayerDay>.error(error);
    final day = samplePrayerDay(devotionId: devotionId);
    prayerDays.add(day);
    return Future.value(day);
  }
}

PersonalDevotion sampleDevotion({
  required String id,
  required PersonalDevotionKind kind,
}) {
  return PersonalDevotion(
    id: id,
    ownerProfileId: 'profile-a',
    personId: 'person-a',
    kind: kind,
    title: kind == PersonalDevotionKind.prayer ? '아침 기도' : '주일 설교 메모',
    body: kind == PersonalDevotionKind.prayer ? '감사 기도' : '마음에 남은 말씀',
    entryDate: DateTime(2026, 9, 8),
    createdAt: DateTime(2026, 9, 8),
    updatedAt: DateTime(2026, 9, 8),
  );
}

PersonalPrayerDay samplePrayerDay({required String devotionId}) {
  return PersonalPrayerDay(
    devotionId: devotionId,
    prayerDate: PersonalPrayerDay.seoulToday(),
    ownerProfileId: 'profile-a',
    createdAt: DateTime(2026, 9, 8, 1, 4),
  );
}

Widget _buttonHarness(_FakePersonalDevotionRepository repository) {
  return ProviderScope(
    overrides: [
      personalDevotionRepositoryProvider.overrideWithValue(repository),
      personalPrayerDaysProvider('prayer-a').overrideWith(
        (ref) async => repository.prayerDays,
      ),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: PersonalPrayerMarkButton(devotionId: 'prayer-a'),
      ),
    ),
  );
}

Widget _screenHarness(_FakePersonalDevotionRepository repository) {
  return ProviderScope(
    overrides: [
      personalDevotionRepositoryProvider.overrideWithValue(repository),
      personalDevotionsProvider.overrideWith(
        (ref) async => repository.devotions,
      ),
      personalPrayerDaysProvider('prayer-a').overrideWith(
        (ref) async => repository.prayerDays,
      ),
    ],
    child: const MaterialApp(home: PersonalDevotionScreen()),
  );
}

Future<void> _createRecordThroughSelectedFilter(
  WidgetTester tester,
  PersonalDevotionKind kind,
) async {
  final filterLabel = kind == PersonalDevotionKind.prayer ? '기도 0' : '예배 0';
  final actionLabel = kind == PersonalDevotionKind.prayer ? '기도 쓰기' : '예배 기록하기';

  await tester.tap(find.text(filterLabel));
  await tester.pumpAndSettle();
  expect(find.text(actionLabel), findsOneWidget);
  expect(
    find.text(kind == PersonalDevotionKind.prayer ? '예배 기록하기' : '기도 쓰기'),
    findsNothing,
  );

  await tester.tap(find.text(actionLabel));
  await tester.pumpAndSettle();
  final editor = find.byType(PersonalDevotionEditorSheet);
  expect(editor, findsOneWidget);
  expect(
    find.descendant(of: editor, matching: find.text('종류')),
    findsNothing,
  );
  expect(
    find.descendant(
      of: editor,
      matching: find.text('${kind.label} 기록'),
    ),
    findsOneWidget,
  );

  await tester.enterText(
    find.byType(TextField).first,
    kind == PersonalDevotionKind.prayer ? '감사 기도' : '주일 예배',
  );
  await tester.enterText(
    find.byType(TextField).at(1),
    kind == PersonalDevotionKind.prayer ? '감사한 일을 적어요.' : '마음에 남은 말씀을 적어요.',
  );
  await tester.ensureVisible(find.text('저장하기'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('저장하기'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('기도 표시 중 중복 탭을 막고 성공 시 시각 피드백을 유지한다', (tester) async {
    final repository = _FakePersonalDevotionRepository([
      sampleDevotion(id: 'prayer-a', kind: PersonalDevotionKind.prayer),
    ])
      ..prayerMarkCompleter = Completer<PersonalPrayerDay>();

    await tester.pumpWidget(_buttonHarness(repository));
    expect(find.text('오늘 기도하기'), findsOneWidget);

    await tester.tap(find.text('오늘 기도하기'));
    await tester.pump();
    expect(repository.prayerMarkCalls, 1);
    expect(find.text('오늘 기도했어요'), findsOneWidget);

    await tester.tap(
      find.byType(PersonalPrayerMarkButton),
      warnIfMissed: false,
    );
    expect(repository.prayerMarkCalls, 1);

    repository.prayerMarkCompleter!.complete(
      samplePrayerDay(devotionId: 'prayer-a'),
    );
    await tester.pumpAndSettle();
    expect(find.text('오늘 기도했어요'), findsOneWidget);
    expect(find.text('누적 1일 · 최근 7일'), findsOneWidget);
  });

  testWidgets('개인기도의 일별 누적과 최근 7일 상태를 보여준다', (tester) async {
    final repository = _FakePersonalDevotionRepository([
      sampleDevotion(id: 'prayer-a', kind: PersonalDevotionKind.prayer),
    ])
      ..prayerDays.addAll([
        samplePrayerDay(devotionId: 'prayer-a'),
        PersonalPrayerDay(
          devotionId: 'prayer-a',
          prayerDate: PersonalPrayerDay.seoulToday().subtract(
            const Duration(days: 1),
          ),
          ownerProfileId: 'profile-a',
          createdAt: DateTime(2026, 9, 7, 1, 4),
        ),
      ]);

    await tester.pumpWidget(_buttonHarness(repository));
    await tester.pumpAndSettle();

    expect(find.text('오늘 기도했어요'), findsOneWidget);
    expect(find.text('누적 2일 · 최근 7일'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
  });

  testWidgets('기도 표시 저장 실패 시 낙관적 상태를 되돌린다', (tester) async {
    final repository = _FakePersonalDevotionRepository([
      sampleDevotion(id: 'prayer-a', kind: PersonalDevotionKind.prayer),
    ])
      ..prayerMarkError = StateError('synthetic failure');

    await tester.pumpWidget(_buttonHarness(repository));
    await tester.tap(find.text('오늘 기도하기'));
    await tester.pumpAndSettle();

    expect(repository.prayerMarkCalls, 1);
    expect(find.text('오늘 기도하기'), findsOneWidget);
  });

  testWidgets('개인 기록은 기도와 예배를 따로 선택하고 종류에 맞는 기록을 보여준다', (tester) async {
    final repository = _FakePersonalDevotionRepository([
      sampleDevotion(id: 'prayer-a', kind: PersonalDevotionKind.prayer),
      sampleDevotion(id: 'sermon-a', kind: PersonalDevotionKind.sermonNote),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          personalDevotionRepositoryProvider.overrideWithValue(repository),
          personalDevotionsProvider.overrideWith(
            (ref) async => repository.devotions,
          ),
          personalPrayerDaysProvider('prayer-a').overrideWith(
            (ref) async => repository.prayerDays,
          ),
        ],
        child: const MaterialApp(home: PersonalDevotionScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('나만 보는 기록'), findsOneWidget);
    expect(find.text('기도 1'), findsOneWidget);
    expect(find.text('예배 1'), findsOneWidget);
    expect(find.text('아침 기도'), findsOneWidget);
    expect(find.text('주일 설교 메모'), findsNothing);
    expect(find.text('오늘 기도하기'), findsOneWidget);
    expect(find.text('기도 쓰기'), findsOneWidget);
    expect(find.text('예배 기록하기'), findsNothing);

    await tester.tap(find.text('오늘 기도하기'));
    await tester.pumpAndSettle();
    expect(repository.prayerMarkCalls, 1);
    expect(find.text('오늘 기도했어요'), findsOneWidget);
    expect(find.text('개인 기록 수정'), findsNothing);

    await tester.tap(find.text('예배 1'));
    await tester.pumpAndSettle();
    expect(find.text('기도 쓰기'), findsNothing);
    expect(find.text('예배 기록하기'), findsOneWidget);
    expect(find.text('주일 설교 메모'), findsOneWidget);
    expect(find.text('아침 기도'), findsNothing);
  });

  testWidgets('기도 필터의 명시적 버튼은 종류 선택 없이 기도로 저장한다', (tester) async {
    final repository = _FakePersonalDevotionRepository([]);

    await tester.pumpWidget(_screenHarness(repository));
    await tester.pumpAndSettle();
    await _createRecordThroughSelectedFilter(
      tester,
      PersonalDevotionKind.prayer,
    );

    expect(repository.createdDrafts, hasLength(1));
    expect(repository.createdDrafts.single.kind, PersonalDevotionKind.prayer);
  });

  testWidgets('예배 필터의 명시적 버튼은 종류 선택 없이 예배 기록으로 저장한다', (tester) async {
    final repository = _FakePersonalDevotionRepository([]);

    await tester.pumpWidget(_screenHarness(repository));
    await tester.pumpAndSettle();
    await _createRecordThroughSelectedFilter(
      tester,
      PersonalDevotionKind.sermonNote,
    );

    expect(repository.createdDrafts, hasLength(1));
    expect(
      repository.createdDrafts.single.kind,
      PersonalDevotionKind.sermonNote,
    );
  });

  testWidgets('예배 메모 수정은 기존 종류를 유지하고 종류 선택을 노출하지 않는다', (tester) async {
    final repository = _FakePersonalDevotionRepository([
      sampleDevotion(id: 'sermon-a', kind: PersonalDevotionKind.sermonNote),
    ]);

    await tester.pumpWidget(_screenHarness(repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text('예배 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('주일 설교 메모'));
    await tester.pumpAndSettle();

    final editor = find.byType(PersonalDevotionEditorSheet);
    expect(editor, findsOneWidget);
    expect(
      find.descendant(of: editor, matching: find.text('예배 기록 수정')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: editor, matching: find.text('종류')),
      findsNothing,
    );

    await tester.ensureVisible(find.text('수정하기'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('수정하기'));
    await tester.pumpAndSettle();

    expect(repository.lastUpdatedId, 'sermon-a');
    expect(repository.lastUpdatedDraft?.kind, PersonalDevotionKind.sermonNote);
  });
}
