import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:grace_note/features/personal_devotion/data/personal_devotion_repository.dart';
import 'package:grace_note/features/personal_devotion/domain/personal_devotion.dart';

Map<String, dynamic> devotionJson({
  String id = 'devotion-a',
  String kind = 'prayer',
}) {
  return {
    'id': id,
    'owner_profile_id': 'profile-a',
    'person_id': 'person-a',
    'kind': kind,
    'title': '기도 제목',
    'body': '기도할 내용을 적습니다.',
    'entry_date': '2026-09-08',
    'created_at': '2026-09-08T01:02:03Z',
    'updated_at': '2026-09-08T01:03:04Z',
  };
}

Map<String, dynamic> prayerDayJson({
  String devotionId = 'devotion-a',
  String prayerDate = '2026-09-08',
}) {
  return {
    'devotion_id': devotionId,
    'prayer_date': prayerDate,
    'owner_profile_id': 'profile-a',
    'created_at': '2026-09-08T01:04:05Z',
  };
}

String dateText(DateTime date) => '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

http.Response jsonResponse(
  Object? body,
  http.BaseRequest request, {
  int status = 200,
}) {
  return http.Response(
    jsonEncode(body),
    status,
    request: request,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  test('개인 기록 생성은 계정·person 식별자를 클라이언트에서 보내지 않는다', () async {
    late http.Request capturedRequest;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        capturedRequest = request;
        expect(request.method, 'POST');
        final payload = jsonDecode(request.body) as Map<String, dynamic>;
        expect(
            payload.keys,
            containsAll(<String>{
              'kind',
              'title',
              'body',
              'entry_date',
            }));
        expect(payload.containsKey('owner_profile_id'), isFalse);
        expect(payload.containsKey('person_id'), isFalse);
        expect(payload.containsKey('prayed_at'), isFalse);
        return jsonResponse(devotionJson(), request);
      }),
    );
    addTearDown(client.dispose);

    final result =
        await SupabasePersonalDevotionRepository(client: client).createDevotion(
      PersonalDevotionDraft(
        kind: PersonalDevotionKind.prayer,
        title: ' 기도 제목 ',
        body: ' 기도할 내용을 적습니다. ',
        entryDate: DateTime(2026, 9, 8),
      ),
    );

    expect(capturedRequest.url.path, endsWith('/personal_devotions'));
    expect(result.id, 'devotion-a');
  });

  test('개인기도 일자 목록은 개인기도 일자 테이블에서 조회한다', () async {
    late http.Request capturedRequest;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        capturedRequest = request;
        expect(request.method, 'GET');
        return jsonResponse(<Map<String, dynamic>>[
          prayerDayJson(),
          prayerDayJson(prayerDate: '2026-09-07'),
        ], request);
      }),
    );
    addTearDown(client.dispose);

    final result = await SupabasePersonalDevotionRepository(client: client)
        .listPrayerDays('  devotion-a  ');

    expect(
      capturedRequest.url.path,
      endsWith('/personal_devotion_prayer_days'),
    );
    expect(capturedRequest.url.queryParameters['devotion_id'], 'eq.devotion-a');
    expect(result, hasLength(2));
    expect(result.first.prayerDate, DateTime(2026, 9, 8));
  });

  test('개인기도 표시는 오늘 일자만 보내고 서버가 소유자와 날짜를 채운다', () async {
    late http.Request capturedRequest;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        capturedRequest = request;
        expect(request.method, 'POST');
        return jsonResponse(prayerDayJson(), request);
      }),
    );
    addTearDown(client.dispose);

    final result = await SupabasePersonalDevotionRepository(client: client)
        .markDevotionPrayer('  devotion-a  ');

    expect(
      capturedRequest.url.path,
      endsWith('/personal_devotion_prayer_days'),
    );
    final payload = jsonDecode(capturedRequest.body) as Map<String, dynamic>;
    expect(payload, const {'devotion_id': 'devotion-a'});
    expect(payload.containsKey('prayer_date'), isFalse);
    expect(payload.containsKey('owner_profile_id'), isFalse);
    expect(result.prayerDate, DateTime(2026, 9, 8));
  });

  test('중복 표시 응답은 오늘 일자를 재조회해 성공으로 처리한다', () async {
    // Keep the mocked database row aligned with the Seoul date used by the
    // repository. A fixed fixture date becomes stale when the test runs after
    // local midnight.
    final today = PersonalPrayerDay.seoulToday();
    final todayText = dateText(today);
    final requests = <http.BaseRequest>[];
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST') {
          return jsonResponse(
            const {
              'message': 'duplicate prayer day',
              'code': '23505',
              'details': 'duplicate key value violates unique constraint',
            },
            request,
            status: 409,
          );
        }
        expect(request.method, 'GET');
        return jsonResponse(
          <Map<String, dynamic>>[
            prayerDayJson(prayerDate: todayText),
          ],
          request,
        );
      }),
    );
    addTearDown(client.dispose);

    final result = await SupabasePersonalDevotionRepository(client: client)
        .markDevotionPrayer('devotion-a');

    expect(requests.map((request) => request.method), ['POST', 'GET']);
    expect(result.prayerDate, today);
  });

  test('유효하지 않은 초안은 저장 요청 전에 거절된다', () async {
    var requests = 0;
    final client = SupabaseClient(
      'https://test.invalid',
      'test-key',
      httpClient: MockClient((request) async {
        requests++;
        throw StateError('네트워크 요청이 발생하면 안 됩니다.');
      }),
    );
    addTearDown(client.dispose);

    await expectLater(
      SupabasePersonalDevotionRepository(client: client).createDevotion(
        PersonalDevotionDraft(
          kind: PersonalDevotionKind.prayer,
          title: '',
          body: '본문',
          entryDate: DateTime(2026, 9, 8),
        ),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(requests, 0);
  });
}
