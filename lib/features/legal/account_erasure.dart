import 'package:supabase_flutter/supabase_flutter.dart';

const _retryMessage =
    '삭제 완료를 확인하지 못했습니다. 일부 단계가 처리되었을 수 있습니다. 같은 요청의 진행 상태를 확인해 주세요.';

class AccountErasureReceipt {
  final String requestId;
  final String cacheCleanupStatus;
  final int publicObjectCount;

  const AccountErasureReceipt({
    required this.requestId,
    required this.cacheCleanupStatus,
    required this.publicObjectCount,
  });
}

String accountErasureCacheStatusMessage(AccountErasureReceipt receipt) {
  final detail = switch (receipt.cacheCleanupStatus) {
    'no_owned_media' => '서버에서 삭제할 개인 사진 파일은 확인되지 않았습니다.',
    'private_media_removed' =>
      '비공개 원본 삭제를 처리했습니다. 이미 발급된 링크나 기기에 저장된 캐시는 즉시 회수되지 않을 수 있습니다.',
    'private_cache_expiry_unconfirmed' =>
      '비공개 원본은 삭제했지만 이미 발급된 링크의 캐시 만료는 확인하지 못했습니다.',
    'public_cache_purge_requested' =>
      '기존 공개 파일의 CDN 캐시 삭제를 요청했습니다. 요청 접수만으로 캐시 삭제 완료를 보장하지는 않습니다.',
    'public_cache_expiry_unconfirmed' =>
      '기존 공개 파일 원본은 삭제했지만 CDN 캐시 만료를 확인하거나 강제하지 못했습니다. 이전 주소가 일정 시간 더 보일 수 있습니다.',
    _ => '캐시 처리 영수증이 없어 기존 이미지 주소의 캐시 상태를 확인하지 못했습니다.',
  };
  final count = receipt.publicObjectCount > 0
      ? '\n공개 이미지 캐시 확인 대상: ${receipt.publicObjectCount}개'
      : '';
  return '계정 삭제는 완료되었습니다. $detail$count';
}

String accountErasureErrorMessage(dynamic payload) {
  final code = payload is Map ? payload['error'] ?? payload['status'] : null;
  return switch (code) {
    'recent_sign_in_required' => '본인 확인을 위해 로그아웃 후 다시 로그인하고 같은 요청을 실행해 주세요.',
    'authentication_required' => '로그인 상태를 확인하지 못했습니다. 다시 로그인해 주세요.',
    'needs_handoff' => '삭제 요청은 접수되어 있습니다. 관리자 권한 이관 또는 공용 파일 인계를 먼저 완료해 주세요.',
    'account_erasure_not_ready' =>
      '삭제 처리기가 아직 준비되지 않았습니다. 요청은 유지되며 완료된 상태가 아닙니다.',
    'account_erasure_not_enabled' => '현재 환경에서는 실제 삭제가 아직 활성화되지 않았습니다.',
    'development_synthetic_only' => '개발 환경에서는 지정된 시험 계정만 실제 삭제할 수 있습니다.',
    'erasure_review_required' => '계정과 기록의 연결을 먼저 확인해야 합니다. 요청 번호를 보관해 주세요.',
    'storage_delete_failed' =>
      '첨부 파일 정리가 완료되지 않아 계정 삭제도 아직 완료되지 않았습니다. 같은 요청을 다시 확인해 주세요.',
    'cache_cleanup_receipt_failed' =>
      '파일 정리 상태를 기록하지 못해 계정 삭제가 아직 완료되지 않았습니다. 같은 요청을 다시 확인해 주세요.',
    _ => _retryMessage,
  };
}

Future<AccountErasureReceipt> executeAccountErasure(
    SupabaseClient client, String requestId, bool confirmed) async {
  if (!confirmed ||
      !RegExp(r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
              caseSensitive: false)
          .hasMatch(requestId)) {
    throw StateError('삭제할 본인 요청과 별도 실행 확인이 필요합니다.');
  }
  FunctionResponse response;
  try {
    response = await client.functions.invoke('delete-account',
        body: {'request_id': requestId, 'confirm': 'DELETE'});
  } on FunctionException catch (error) {
    throw StateError(accountErasureErrorMessage(error.details));
  } catch (_) {
    throw StateError(_retryMessage);
  }
  final data = response.data;
  if (response.status != 200 ||
      data is! Map ||
      data['status'] != 'completed' ||
      data['request_id'] != requestId) {
    throw StateError(accountErasureErrorMessage(data));
  }
  final cacheCleanup = data['cache_cleanup'];
  final cacheStatus = cacheCleanup is Map && cacheCleanup['status'] is String
      ? cacheCleanup['status'] as String
      : 'not_recorded';
  final publicObjectCount =
      cacheCleanup is Map && cacheCleanup['public_object_count'] is num
          ? (cacheCleanup['public_object_count'] as num).toInt()
          : 0;
  return AccountErasureReceipt(
    requestId: requestId,
    cacheCleanupStatus: cacheStatus,
    publicObjectCount: publicObjectCount,
  );
}
