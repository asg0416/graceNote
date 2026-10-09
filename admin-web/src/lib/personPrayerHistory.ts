import type { SupabaseClient } from '@supabase/supabase-js';
import { PRAYER_ENTRY_PUBLIC_COLUMNS } from './prayerEntryProjection.ts';

export async function fetchPersonPrayerHistory(
    client: SupabaseClient,
    member: { id: string; person_id?: string | null; church_id: string },
    page: number,
    pageSize: number,
) {
    let query = client.from('prayer_entries')
        .select(`${PRAYER_ENTRY_PUBLIC_COLUMNS}, weeks!prayer_entries_week_id_fkey!inner(week_date, church_id), groups!prayer_entries_group_id_fkey(name)`)
        .eq('weeks.church_id', member.church_id)
        .eq('status', 'published');
    query = member.person_id
        ? query.eq('person_id', member.person_id)
        : query.eq('directory_member_id', member.id);
    const { data, error } = await query
        .order('first_published_at', { ascending: false })
        .order('id', { ascending: false })
        .range(page * pageSize, (page + 1) * pageSize - 1);
    if (error) throw error;
    return data || [];
}
