// Candidate classification uses canonical memberships, never legacy roster fallbacks.
// The directory link is retained only to recognize older attendance records.
export async function getLeaderIdentitySetsByGroup(
  client: any,
  groupId: string,
): Promise<{ personIds: Set<string>; legacyDirectoryIds: Set<string> }> {
  const { data, error } = await client.from('memberships')
    .select('person_id, legacy_member_directory_id')
    .eq('group_id', groupId).eq('role', 'leader').eq('status', 'active');
  if (error) throw new Error('조장 소속 조회 실패로 출석 알림 후보 계산을 중단했습니다.');
  const personIds = new Set<string>();
  const legacyDirectoryIds = new Set<string>();
  for (const row of data ?? []) {
    if (row.person_id) personIds.add(row.person_id);
    if (row.legacy_member_directory_id) legacyDirectoryIds.add(row.legacy_member_directory_id);
  }
  return { personIds, legacyDirectoryIds };
}
