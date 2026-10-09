import { createClient } from '@supabase/supabase-js';

export class ApiRequestError extends Error {
    readonly status: number;
    constructor(message: string, status: number) {
        super(message);
        this.status = status;
    }
}

export async function requireAdminAiUser(req: Request): Promise<void> {
    const token = req.headers.get('authorization')?.match(/^Bearer (\S+)$/i)?.[1];
    if (!token) throw new ApiRequestError('로그인이 필요합니다.', 401);
    const url = process.env.NEXT_PUBLIC_SUPABASE_URL;
    const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
    if (!url || !key) throw new ApiRequestError('AI 서버 설정이 필요합니다.', 503);
    const client = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: { user }, error } = await client.auth.getUser(token);
    if (error || !user) throw new ApiRequestError('다시 로그인해 주세요.', 401);
    const { data: profile } = await client.from('profiles')
        .select('role,admin_status,is_master,church_id').eq('id', user.id).maybeSingle();
    if (!profile || (!profile.is_master && !(profile.church_id && profile.role === 'admin' && profile.admin_status === 'approved'))) {
        throw new ApiRequestError('승인된 관리자만 사용할 수 있습니다.', 403);
    }
    const { data: consent, error: consentError } = await client.rpc('has_policy_consent', { p_user_id: user.id, p_kind: 'ai' });
    if (consentError) throw new ApiRequestError('AI 동의 확인을 잠시 후 다시 시도해 주세요.', 503);
    if (!consent) throw new ApiRequestError('이용 동의 설정에서 외부 AI 전송에 동의한 후 사용할 수 있습니다.', 403);
    if (url === 'https://eftdfxmdiefdduksdpwg.supabase.co') {
        throw new ApiRequestError('개발 환경에서는 외부 AI 전송을 차단하고 있습니다. 원문을 직접 입력해 주세요.', 503);
    }
    const { data: allowed, error: quotaError } = await client.rpc('consume_ai_request_quota', { p_user_id: user.id });
    if (quotaError) throw new ApiRequestError('사용량 확인을 잠시 후 다시 시도해 주세요.', 503);
    if (!allowed) throw new ApiRequestError('AI 사용량 한도를 초과했습니다. 잠시 후 다시 시도해 주세요.', 429);
}

export async function readBoundedJson(req: Request, maxBytes: number): Promise<Record<string, unknown>> {
    const reader = req.body?.getReader();
    if (!reader) throw new ApiRequestError('요청 내용이 필요합니다.', 400);
    const chunks: Uint8Array[] = [];
    let size = 0;
    while (true) {
        const { value, done } = await reader.read();
        if (done) break;
        size += value.byteLength;
        if (size > maxBytes) {
            await reader.cancel();
            throw new ApiRequestError('요청 파일이나 텍스트가 너무 큽니다.', 413);
        }
        chunks.push(value);
    }
    try {
        const body = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        if (!body || typeof body !== 'object' || Array.isArray(body)) throw new Error('object required');
        return body;
    } catch {
        throw new ApiRequestError('올바른 JSON 요청이 필요합니다.', 400);
    }
}
