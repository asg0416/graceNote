/** A prayer's person_id identifies its subject; member_id is not a directory ID. */
export async function getPrayerPersonName(client: any, personId: unknown): Promise<string> {
  if (typeof personId !== 'string' || !personId.trim()) return '성도';
  const { data, error } = await client.from('people').select('display_name')
    .eq('id', personId).maybeSingle();
  if (error || typeof data?.display_name !== 'string') return '성도';
  return data.display_name.trim() || '성도';
}
