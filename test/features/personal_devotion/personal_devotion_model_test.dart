import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/features/personal_devotion/domain/personal_devotion.dart';

void main() {
  test('개인 기록은 기도 표시 시각을 포함해 JSON에서 복원된다', () {
    final devotion = PersonalDevotion.fromJson(const {
      'id': 'devotion-a',
      'owner_profile_id': 'profile-a',
      'person_id': 'person-a',
      'kind': 'prayer',
      'title': '감사 기도',
      'body': '오늘의 감사를 적습니다.',
      'entry_date': '2026-09-08',
      'created_at': '2026-09-08T01:02:03Z',
      'updated_at': '2026-09-08T01:03:04Z',
    });

    expect(devotion.kind, PersonalDevotionKind.prayer);
    expect(devotion.entryDate, DateTime(2026, 9, 8));
    expect(devotion.toInsertJson(), const {
      'kind': 'prayer',
      'title': '감사 기도',
      'body': '오늘의 감사를 적습니다.',
      'entry_date': '2026-09-08',
    });
  });

  test('기도 일자는 JSON에서 복원되고 서울 오늘 날짜를 계산한다', () {
    final day = PersonalPrayerDay.fromJson(const {
      'devotion_id': 'devotion-a',
      'prayer_date': '2026-09-08',
      'owner_profile_id': 'profile-a',
      'created_at': '2026-09-08T01:04:05Z',
    });

    expect(day.prayerDate, DateTime(2026, 9, 8));
    expect(
      PersonalPrayerDay.seoulToday(DateTime.parse('2026-09-07T15:00:00Z')),
      DateTime(2026, 9, 8),
    );
    expect(
      PersonalPrayerDay.seoulToday(DateTime.parse('2026-09-08T15:00:00Z')),
      DateTime(2026, 9, 9),
    );
  });

  test('개인 기록 초안은 제목과 본문 길이를 검증한다', () {
    final draft = PersonalDevotionDraft(
      kind: PersonalDevotionKind.sermonNote,
      title: '  ',
      body: '본문',
      entryDate: DateTime(2026, 9, 8),
    );
    expect(draft.validationMessage, '제목을 입력해 주세요.');

    final tooLongTitle = PersonalDevotionDraft(
      kind: PersonalDevotionKind.prayer,
      title: 'a' * 121,
      body: '본문',
      entryDate: DateTime(2026, 9, 8),
    );
    expect(tooLongTitle.validationMessage, '제목은 120자 이내로 입력해 주세요.');

    final tooLongBody = PersonalDevotionDraft(
      kind: PersonalDevotionKind.prayer,
      title: '제목',
      body: 'a' * 20001,
      entryDate: DateTime(2026, 9, 8),
    );
    expect(tooLongBody.validationMessage, '내용은 20,000자 이내로 입력해 주세요.');
  });
}
