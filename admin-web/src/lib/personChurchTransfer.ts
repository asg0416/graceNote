import type { SupabaseClient } from '@supabase/supabase-js';

export function personTransferError(message: string) {
    if (/future source-church season/.test(message)) return '이전 교회의 미래 조편성에서 이 성도를 제외한 뒤 다시 이동해 주세요.';
    if (/Revoke church administrator/.test(message)) return '교회 관리자 권한을 먼저 해제한 뒤 이동해 주세요.';
    if (/already belongs/.test(message)) return '이미 해당 교회에 소속되어 있습니다. 새 교회 명부를 확인해 주세요.';
    if (/Only the platform/.test(message)) return '플랫폼 최고관리자만 교회를 이동할 수 있습니다.';
    if (/multiple linked accounts|Conflicting canonical/.test(message)) return '계정 연결이 충돌합니다. 인물·계정 연결을 먼저 확인해 주세요.';
    if (/Destination department|Destination group/.test(message)) return '선택한 부서 또는 조를 사용할 수 없습니다. 다시 선택해 주세요.';
    if (/different church membership period|current church|overlaps the transfer/.test(message)) return '현재 교회 소속 기간이 겹칩니다. 기존 소속을 먼저 정리해 주세요.';
    return '교회 이동을 완료하지 못했습니다. 현재 소속을 확인한 뒤 다시 시도해 주세요.';
}

export type CanonicalChurchTransferResult = {
    membership_id: string;
    person_id: string;
    church_id: string;
    department_id: string;
    group_id: string | null;
    role: string;
    status: string;
    starts_at: string;
    ends_at: string | null;
    /** Existing member detail routes still consume this compatibility alias. */
    id: string;
};

export async function transferPersonChurch(client: SupabaseClient, input: {
    personId: string; churchId: string; departmentId: string; groupId?: string; reason: string;
}) {
    if (!input.personId || !input.churchId || !input.departmentId || !input.reason.trim()) {
        throw new Error('이동할 교회·부서와 이동 사유를 입력해 주세요.');
    }
    const { data, error } = await client.rpc('transfer_person_to_church_canonical', {
        p_person_id: input.personId,
        p_destination_church_id: input.churchId,
        p_destination_department_id: input.departmentId,
        p_destination_group_id: input.groupId || null,
        p_reason: input.reason.trim(),
    });
    if (error) throw new Error(personTransferError(error.message));
    const row = Array.isArray(data) ? data[0] : data;
    if (!row?.membership_id || !row?.person_id || !row?.church_id || !row?.department_id) {
        throw new Error('이동 결과를 확인하지 못했습니다. 새 교회 소속을 확인해 주세요.');
    }
    return { ...row, id: row.membership_id } as CanonicalChurchTransferResult;
}
