import type { SupabaseClient } from '@supabase/supabase-js';

const messages: Record<string, string> = {
    recent_sign_in_required: '본인 확인을 위해 로그아웃 후 다시 로그인하고 같은 요청을 실행해 주세요.',
    authentication_required: '로그인 상태를 확인하지 못했습니다. 다시 로그인해 주세요.',
    needs_handoff: '삭제 요청은 접수되어 있습니다. 관리자 권한 이관 또는 공용 파일 인계를 먼저 완료해 주세요.',
    account_erasure_not_ready: '삭제 처리기가 아직 준비되지 않았습니다. 요청은 유지되며 완료된 상태가 아닙니다.',
    account_erasure_not_enabled: '현재 환경에서는 실제 삭제가 아직 활성화되지 않았습니다.',
    development_synthetic_only: '개발 환경에서는 지정된 시험 계정만 실제 삭제할 수 있습니다.',
    erasure_review_required: '계정과 기록의 연결을 먼저 확인해야 합니다. 요청 번호를 보관해 주세요.',
};
const retryMessage = '삭제 완료를 확인하지 못했습니다. 일부 단계가 처리되었을 수 있습니다. 같은 요청의 진행 상태를 확인해 주세요.';

export function canShowErasureExecution(url: string | undefined, publicationReady: boolean, appMetadata: Record<string, unknown> | undefined) {
    if (url === 'https://eftdfxmdiefdduksdpwg.supabase.co') return appMetadata?.groo_erasure_test === true;
    return publicationReady;
}

export async function executeAccountErasure(client: SupabaseClient, requestId: string, confirmed: boolean): Promise<void> {
    if (!confirmed || !/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(requestId)) {
        throw new Error('삭제할 본인 요청과 별도 실행 확인이 필요합니다.');
    }
    let result;
    try {
        result = await client.functions.invoke('delete-account', { body: { request_id: requestId, confirm: 'DELETE' } });
    } catch { throw new Error(retryMessage); }
    if (result.error) {
        let payload: { error?: string; status?: string } = {};
        try {
            const context = result.error.context;
            if (context instanceof Response) payload = await context.json();
        } catch { /* A proxy may return HTML; never display its raw body. */ }
        throw new Error(messages[payload.error ?? payload.status ?? ''] ?? retryMessage);
    }
    if (result.data?.status !== 'completed' || result.data?.request_id !== requestId) {
        throw new Error(messages[result.data?.status] ?? retryMessage);
    }
}
