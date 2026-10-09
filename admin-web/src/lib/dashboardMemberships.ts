import type { SupabaseClient } from '@supabase/supabase-js';

type Membership = { id: string; person_id: string | null; group_id: string | null };

/** Read all scoped canonical rows; a failed page must not become a partial count. */
export async function fetchDashboardMemberships(
    client: SupabaseClient,
    scope: { churchId?: string | null; departmentId?: string | null },
): Promise<Membership[]> {
    const rows: Membership[] = [];
    const pageSize = 500;
    for (let offset = 0; ; offset += pageSize) {
        let query = client.from('memberships').select('id, person_id, group_id')
            .eq('status', 'active').order('id', { ascending: true });
        if (scope.churchId) query = query.eq('church_id', scope.churchId);
        if (scope.departmentId) query = query.eq('department_id', scope.departmentId);
        const { data, error } = await query.range(offset, offset + pageSize - 1);
        if (error) throw error;
        const page = (data ?? []) as Membership[];
        rows.push(...page);
        if (page.length < pageSize) return rows;
    }
}
