import type { SupabaseClient } from '@supabase/supabase-js';

function normalizePhone(phone: string): string {
    return phone.replace(/[^0-9]/g, '');
}

export async function checkDirectoryDuplicate(client: SupabaseClient, input: {
    churchId: string;
    departmentId: string;
    personId?: string | null;
    name: string;
    phone: string;
}): Promise<{ decision: 'none' | 'block' | 'confirm'; groupName?: string }> {
    let query = client.from('person_department_directory_read').select('membership_id, group_name')
        .eq('church_id', input.churchId).eq('department_id', input.departmentId)
        .in('membership_state', ['current', 'scheduled']);
    query = input.personId
        ? query.eq('person_id', input.personId)
        : query.eq('full_name', input.name).eq('normalized_phone', normalizePhone(input.phone));
    const { data, error } = await query.limit(1).maybeSingle();
    if (error) throw error;
    if (!data) return { decision: 'none' };
    // Shared names/contact details are a warning, never proof of identity.
    return { decision: input.personId ? 'block' : 'confirm', groupName: data.group_name || undefined };
}

export function directorySuggestionKey(candidate: { id: string; person_id?: string | null }): string {
    return candidate.person_id ? `person:${candidate.person_id}` : `directory:${candidate.id}`;
}
