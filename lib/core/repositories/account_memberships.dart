import 'package:supabase_flutter/supabase_flutter.dart';

/// Account roles come from the canonical person and current church only.
/// Empty results and read errors must never revive legacy group assignments.
Future<List<Map<String, dynamic>>> fetchAccountMembershipRows(
    SupabaseClient client, String profileId) async {
  final profile = await client
      .from('profiles')
      .select('person_id,church_id')
      .eq('id', profileId)
      .maybeSingle();
  final personId = profile?['person_id'] as String?;
  final churchId = profile?['church_id'] as String?;
  if (personId == null ||
      personId.isEmpty ||
      churchId == null ||
      churchId.isEmpty) {
    return [];
  }
  final response = await client
      .from('memberships')
      .select(
          'id,person_id,church_id,department_id,group_id,role,status,starts_at,ends_at,groups!memberships_group_id_fkey(name,church_id,department_id,color_hex,is_new_member_group,climbing_threshold,is_active,active_from,ended_at,departments(name,profile_mode))')
      .eq('person_id', personId)
      .eq('church_id', churchId)
      .inFilter('status', ['active', 'ended'])
      .not('group_id', 'is', null)
      .order('starts_at', ascending: false);
  return List<Map<String, dynamic>>.from(response).where((row) {
    final group = row['groups'];
    return row['person_id'] == personId &&
        row['church_id'] == churchId &&
        group is Map &&
        group['church_id'] == churchId &&
        row['department_id'] == group['department_id'];
  }).toList();
}
