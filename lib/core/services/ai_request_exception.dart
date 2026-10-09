/// Only curated messages may be shown to users; never provider response bodies.
class AIRequestException implements Exception {
  const AIRequestException(this.message);
  final String message;

  static AIRequestException? fromCode(String? code) {
    final message = switch (code) {
      'development_ai_delivery_disabled' =>
        '개발 앱에서는 성도의 개인정보 보호를 위해 외부 AI 분석이 꺼져 있습니다. 메모 자동 불러오기를 사용할 수 없으며, 기도제목을 직접 입력해 주세요.',
      'ai_consent_required' => '더보기 → 이용 동의 설정에서 외부 AI 전송에 동의한 후 사용할 수 있습니다.',
      'authentication_required' => '로그인 상태를 확인한 뒤 다시 시도해 주세요.',
      'membership_required' => '소속 승인 상태를 확인해 주세요.',
      'rate_limit_exceeded' => 'AI 사용 한도에 도달했습니다. 잠시 후 다시 시도해 주세요.',
      'ai_not_configured' => 'AI 서비스 설정이 완료되지 않았습니다. 관리자에게 문의해 주세요.',
      _ => null,
    };
    return message == null ? null : AIRequestException(message);
  }
}
