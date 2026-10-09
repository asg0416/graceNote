import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/models/models.dart';
import 'package:grace_note/core/repositories/grace_note_repository.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<http.Response> _jsonResponse(
  http.Request request,
  Object body, {
  int status = 200,
}) async {
  return http.Response(
    jsonEncode(body),
    status,
    request: request,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  test(
      'attendance keeps a person record across directory replacement and splits groups',
      () async {
    final attendanceRows = <Map<String, dynamic>>[];
    final conflictParams = <String>[];
    late SupabaseClient client;
    client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        if (request.method == 'GET' &&
            (table == 'memberships' ||
                table == 'person_department_directory_read' ||
                table == 'groups')) {
          return _jsonResponse(request, []);
        }
        if (request.method == 'POST' && table == 'attendance') {
          conflictParams.add(request.url.queryParameters['on_conflict'] ?? '');
          final decoded = jsonDecode(request.body);
          final rows = decoded is List ? decoded : [decoded];
          for (final raw in rows) {
            final row = Map<String, dynamic>.from(raw as Map);
            final key =
                '${row['week_id']}:${row['person_id']}:${row['recorded_group_id']}';
            final index = attendanceRows.indexWhere((existing) =>
                '${existing['week_id']}:${existing['person_id']}:${existing['recorded_group_id']}' ==
                key);
            if (index < 0) {
              attendanceRows.add(row);
            } else {
              attendanceRows[index] = {...attendanceRows[index], ...row};
            }
          }
          return _jsonResponse(request, [], status: 201);
        }
        throw StateError(
            'Unexpected request: ${request.method} ${request.url}');
      }),
    );
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);

    Future<void> saveAttendance({
      required String directoryId,
      required String recordedGroupId,
      required String status,
    }) {
      return repository.saveAttendanceAndPrayers(
        attendanceList: [
          AttendanceModel(
            weekId: 'week-1',
            groupId: recordedGroupId,
            directoryMemberId: directoryId,
            personId: 'person-1',
            recordedGroupId: recordedGroupId,
            status: status,
          ),
        ],
        prayerList: const [],
      );
    }

    await saveAttendance(
      directoryId: 'directory-old',
      recordedGroupId: 'group-a',
      status: 'present',
    );
    await saveAttendance(
      directoryId: 'directory-new',
      recordedGroupId: 'group-a',
      status: 'absent',
    );
    await saveAttendance(
      directoryId: 'directory-new',
      recordedGroupId: 'group-b',
      status: 'present',
    );

    expect(conflictParams, everyElement('week_id,person_id,recorded_group_id'));
    expect(attendanceRows, hasLength(2));
    expect(
      attendanceRows.firstWhere((row) => row['recorded_group_id'] == 'group-a')[
          'directory_member_id'],
      'directory-new',
    );
    expect(
      attendanceRows.firstWhere(
          (row) => row['recorded_group_id'] == 'group-b')['person_id'],
      'person-1',
    );
  });

  test(
      'prayer draft update matches person and recorded group instead of directory',
      () async {
    final prayerRows = <Map<String, dynamic>>[
      {
        'id': 'prayer-a',
        'week_id': 'week-1',
        'person_id': 'person-1',
        'recorded_group_id': 'group-a',
        'directory_member_id': 'directory-a',
        'status': 'published',
        'content': 'A 공개 기도',
      },
      {
        'id': 'prayer-b',
        'week_id': 'week-1',
        'person_id': 'person-1',
        'recorded_group_id': 'group-b',
        'directory_member_id': 'directory-old-b',
        'status': 'published',
        'content': 'B 공개 기도',
      },
    ];
    Uri? existingQuery;
    final patchedIds = <String>[];
    final conflictParams = <String>[];
    final upsertBodies = <Map<String, dynamic>>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        if (request.method == 'GET' &&
            (table == 'memberships' ||
                table == 'person_department_directory_read' ||
                table == 'groups')) {
          return _jsonResponse(request, []);
        }
        if (request.method == 'GET' && table == 'prayer_entries') {
          existingQuery = request.url;
          return _jsonResponse(request, prayerRows);
        }
        if (request.method == 'POST' && table == 'prayer_entries') {
          conflictParams.add(request.url.queryParameters['on_conflict'] ?? '');
          final decoded = jsonDecode(request.body);
          final rows = decoded is List ? decoded : [decoded];
          upsertBodies.addAll(
            rows.map((row) => Map<String, dynamic>.from(row as Map)),
          );
          return _jsonResponse(request, [], status: 201);
        }
        if (request.method == 'PATCH' && table == 'prayer_entries') {
          final idFilter = request.url.queryParameters['id'] ?? '';
          final id = idFilter.startsWith('eq.') ? idFilter.substring(3) : '';
          patchedIds.add(id);
          final update =
              Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          final index = prayerRows.indexWhere((row) => row['id'] == id);
          if (index >= 0) prayerRows[index] = {...prayerRows[index], ...update};
          return _jsonResponse(request, []);
        }
        throw StateError(
            'Unexpected request: ${request.method} ${request.url}');
      }),
    );
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);

    await repository.saveAttendanceAndPrayers(
      attendanceList: const [],
      prayerList: [
        PrayerEntryModel(
          weekId: 'week-1',
          groupId: 'group-b',
          directoryMemberId: 'directory-new-b',
          personId: 'person-1',
          recordedGroupId: 'group-b',
          content: 'B 새 초안',
          status: 'draft',
        ),
      ],
    );

    expect(
      existingQuery?.queryParameters['person_id'],
      'in.("person-1")',
    );
    expect(
      existingQuery?.queryParameters['recorded_group_id'],
      'in.("group-b")',
    );
    expect(existingQuery?.queryParameters.containsKey('directory_member_id'),
        false);
    expect(conflictParams, isEmpty);
    expect(patchedIds, ['prayer-b']);
    expect(
        prayerRows
            .firstWhere((row) => row['id'] == 'prayer-a')['draft_content'],
        isNull);
    expect(
      prayerRows.firstWhere((row) => row['id'] == 'prayer-b')['draft_content'],
      'B 새 초안',
    );

    await repository.saveAttendanceAndPrayers(
      attendanceList: const [],
      prayerList: [
        PrayerEntryModel(
          weekId: 'week-1',
          groupId: 'group-b',
          directoryMemberId: 'directory-new-b',
          personId: 'person-1',
          recordedGroupId: 'group-b',
          content: 'B 공개 기도',
          draftContent: '업서트에 포함되면 안 되는 초안',
          draftUpdatedAt: DateTime.utc(2026, 9, 9),
          status: 'published',
        ),
      ],
    );

    expect(conflictParams, ['week_id,person_id,recorded_group_id']);
    expect(patchedIds, ['prayer-b']);
    expect(upsertBodies, hasLength(1));
    expect(upsertBodies.single.containsKey('draft_content'), isFalse);
    expect(upsertBodies.single.containsKey('draft_updated_at'), isFalse);
  });

  test('record save rejects unresolved identity before any write', () async {
    var writeCount = 0;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        if (request.method == 'POST' || request.method == 'PATCH') writeCount++;
        throw StateError('No request expected: ${request.url}');
      }),
    );
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);

    await expectLater(
      repository.saveAttendanceAndPrayers(
        attendanceList: [
          AttendanceModel(
            weekId: 'week-1',
            groupId: null,
            directoryMemberId: 'directory-a',
            personId: 'person-1',
            status: 'present',
          ),
        ],
        prayerList: const [],
      ),
      throwsA(
        predicate<Object>((error) =>
            error is StateError &&
            error.toString().contains('person_id, recorded_group_id')),
      ),
    );
    expect(writeCount, 0);
  });

  test('record save validates prayer identity before writing attendance',
      () async {
    var writeCount = 0;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        final table = request.url.path.split('/').last;
        if (request.method == 'GET' &&
            (table == 'memberships' ||
                table == 'person_department_directory_read' ||
                table == 'groups')) {
          return _jsonResponse(request, []);
        }
        if (request.method == 'POST' || request.method == 'PATCH') {
          writeCount++;
        }
        throw StateError('No write expected: ${request.url}');
      }),
    );
    addTearDown(client.dispose);
    final repository = GraceNoteRepository(client: client);

    await expectLater(
      repository.saveAttendanceAndPrayers(
        attendanceList: [
          AttendanceModel(
            weekId: 'week-1',
            groupId: 'group-a',
            directoryMemberId: 'directory-a',
            personId: 'person-1',
            recordedGroupId: 'group-a',
            status: 'present',
          ),
        ],
        prayerList: [
          PrayerEntryModel(
            weekId: 'week-1',
            groupId: 'group-a',
            directoryMemberId: 'directory-a',
            content: '식별되지 않은 기도',
            status: 'published',
          ),
        ],
      ),
      throwsA(
        predicate<Object>((error) =>
            error is StateError &&
            error.toString().contains('person_id, recorded_group_id')),
      ),
    );
    expect(writeCount, 0);
  });
}
