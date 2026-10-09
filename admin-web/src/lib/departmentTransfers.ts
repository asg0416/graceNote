import type { SupabaseClient } from '@supabase/supabase-js';

export type DepartmentTransferStatus = 'pending' | 'partial' | 'completed';

export type TransferAssignment = {
    personId: string;
    destinationDepartmentId: string;
    destinationGroupId?: string | null;
};

export type GraduationResult = {
    transferId: string;
    memberCount: number;
    status: DepartmentTransferStatus;
};

export type AcceptanceResult = {
    accepted: Array<{
        personId: string;
        membershipId: string;
        destinationDepartmentId: string;
        destinationGroupId: string | null;
    }>;
};

type RpcClientLike = Pick<SupabaseClient, 'rpc'>;

const asTrimmed = (value: string | null | undefined) => (value || '').trim();

export function transferErrorMessage(message: string) {
    if (/Graduation year|graduation_year|1900/.test(message)) return '졸업 연도를 확인해 주세요.';
    if (/Department belongs to another church|source department|Source department/.test(message)) {
        return '출발 부서가 선택한 교회에 속하지 않습니다.';
    }
    if (/Destination department|destination department|Destination group|destination group/.test(message)) {
        return '인수 부서 또는 조가 같은 교회의 활성 항목인지 확인해 주세요.';
    }
    if (/already accepted|Duplicate transfer assignment|already has an active membership|duplicate/i.test(message)) {
        return '이미 처리된 인수 항목이 있습니다. 목록을 새로고침한 뒤 다시 확인해 주세요.';
    }
    if (/different church|cross-church|church period|overlap/i.test(message)) {
        return '다른 교회의 현재 소속과 겹쳐 인수할 수 없습니다.';
    }
    if (/Approved church administrator|administrator required|permission|42501/i.test(message)) {
        return '승인 상태와 해당 부서 담당 범위를 확인해 주세요.';
    }
    if (/not found|Person not found|Transfer not found/i.test(message)) {
        return '대상 소속이 이미 변경되었거나 인수 대상을 찾을 수 없습니다. 목록을 새로고침해 주세요.';
    }
    return '졸업·부서 인수를 완료하지 못했습니다. 최신 목록을 확인한 뒤 다시 시도해 주세요.';
}

export function normalizeTransferAssignments(assignments: TransferAssignment[]) {
    const normalized = assignments.map((assignment) => ({
        personId: asTrimmed(assignment.personId),
        destinationDepartmentId: asTrimmed(assignment.destinationDepartmentId),
        destinationGroupId: asTrimmed(assignment.destinationGroupId) || null,
    }));

    if (normalized.length === 0) throw new Error('인수할 사람과 목적 부서를 선택해 주세요.');
    if (normalized.some((assignment) => !assignment.personId || !assignment.destinationDepartmentId)) {
        throw new Error('인수할 사람과 목적 부서를 선택해 주세요.');
    }

    const personIds = new Set<string>();
    for (const assignment of normalized) {
        if (personIds.has(assignment.personId)) {
            throw new Error('같은 사람을 한 번에 두 번 인수할 수 없습니다.');
        }
        personIds.add(assignment.personId);
    }

    return normalized;
}

export async function graduateDepartmentMembers(
    client: RpcClientLike,
    input: {
        churchId: string;
        sourceDepartmentId: string;
        graduationYear: number;
        personIds: string[];
    }
): Promise<GraduationResult> {
    if (!asTrimmed(input.churchId) || !asTrimmed(input.sourceDepartmentId)) {
        throw new Error('교회와 출발 부서를 선택해 주세요.');
    }
    if (!Number.isInteger(input.graduationYear) || input.graduationYear < 1900 || input.graduationYear > 2200) {
        throw new Error('졸업 연도는 1900년부터 2200년 사이로 입력해 주세요.');
    }
    const personIds = [...new Set(input.personIds.map(asTrimmed).filter(Boolean))];
    if (personIds.length === 0) throw new Error('졸업할 사람을 한 명 이상 선택해 주세요.');

    const { data, error } = await client.rpc('graduate_department_members', {
        p_church_id: input.churchId,
        p_source_department_id: input.sourceDepartmentId,
        p_graduation_year: input.graduationYear,
        p_person_ids: personIds,
    });

    if (error) throw new Error(transferErrorMessage(error.message || ''));
    const row = Array.isArray(data) ? data[0] : data;
    if (!row?.transfer_id) throw new Error('졸업 배치 결과를 확인하지 못했습니다. 목록을 새로고침해 주세요.');

    return {
        transferId: String(row.transfer_id),
        memberCount: Number(row.member_count || 0),
        status: row.status as DepartmentTransferStatus,
    };
}

export async function acceptDepartmentTransferMembers(
    client: RpcClientLike,
    input: {
        transferId: string;
        assignments: TransferAssignment[];
        startedAt?: string | null;
    }
): Promise<AcceptanceResult> {
    if (!asTrimmed(input.transferId)) throw new Error('인수 배치를 선택해 주세요.');
    const assignments = normalizeTransferAssignments(input.assignments);
    const payload = assignments.map((assignment) => ({
        person_id: assignment.personId,
        destination_department_id: assignment.destinationDepartmentId,
        destination_group_id: assignment.destinationGroupId,
    }));

    const { data, error } = await client.rpc('accept_department_transfer_members', {
        p_transfer_id: input.transferId,
        p_assignments: payload,
        p_started_at: input.startedAt || null,
    });

    if (error) throw new Error(transferErrorMessage(error.message || ''));
    const rows = (Array.isArray(data) ? data : data ? [data] : []) as Array<Record<string, unknown>>;
    return {
        accepted: rows
            .filter((row) => row.person_id && row.membership_id && row.destination_department_id)
            .map((row) => ({
                personId: String(row.person_id),
                membershipId: String(row.membership_id),
                destinationDepartmentId: String(row.destination_department_id),
                destinationGroupId: row.destination_group_id ? String(row.destination_group_id) : null,
            })),
    };
}
