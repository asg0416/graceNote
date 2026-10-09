import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/services/structured_prayer_memo.dart';
import 'package:grace_note/core/services/ai_service.dart';

void main() {
  const names = ['가상성도', '가상조원'];
  test('명확한 이름별 블록과 반복 항목을 원문대로 연결한다', () {
    expect(
        parseStructuredPrayerMemo(
            '가상성도: 면접\n  - 평안\n가상조원 — 건강\n가상성도：감사', names),
        {'가상성도': '면접\n- 평안\n감사', '가상조원': '건강'});
  });
  test('다른 이름이나 애매한 문장이 있으면 부분 결과를 적용하지 않는다', () {
    for (final memo in [
      '가상성도: 면접\n다른사람: 건강',
      '가상성도: 면접\n다른사람 건강',
      '가상성도: 면접\n - 다른사람: 건강',
      '제목\n가상성도: 면접',
      '가상성도:',
    ]) {
      expect(parseStructuredPrayerMemo(memo, names), isNull);
    }
  });
  test('동명이인은 자동 적용하지 않는다', () {
    expect(parseStructuredPrayerMemo('가상성도: 면접', ['가상성도', '가상성도']), isNull);
  });
  test('구조화된 메모는 Supabase와 AI 초기화 없이 실제 서비스에서 처리된다', () async {
    expect(
        await AIService().parsePrayerMemo('가상성도: 면접', names), {'가상성도': '면접'});
  });
}
