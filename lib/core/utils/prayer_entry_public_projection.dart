import 'package:supabase_flutter/supabase_flutter.dart';

/// Columns granted to ordinary prayer-entry reads.
///
/// Pending draft columns are intentionally absent. Editors fetch those values
/// through [fetchPrayerPendingDrafts], which is guarded by the server RPC.
const prayerEntryPublicSelectColumns =
    'id, week_id, group_id, author_id, member_id, content, ai_refined_content, '
    'status, is_refining, created_at, updated_at, directory_member_id, '
    'together_count, first_published_at, person_id, membership_id, '
    'recorded_group_id, recorded_department_id, weekly_joint_group_id';

/// Fetches editor-authorized pending drafts in the server-enforced batches.
///
/// The RPC returns only rows the current account may edit. A missing row is
/// deliberately omitted from the merge so a public prayer read cannot gain a
/// draft through client-side assumptions.
Future<List<Map<String, dynamic>>> fetchPrayerPendingDrafts(
  SupabaseClient client,
  Iterable<String> prayerIds,
) async {
  final ids = prayerIds
      .map((id) => id.trim())
      .where((id) => id.isNotEmpty)
      .toSet()
      .toList(growable: false);
  if (ids.isEmpty) return const [];

  final drafts = <Map<String, dynamic>>[];
  for (var offset = 0; offset < ids.length; offset += 500) {
    final end = (offset + 500 < ids.length) ? offset + 500 : ids.length;
    final response = await client.rpc(
      'get_prayer_pending_drafts',
      params: {'p_prayer_ids': ids.sublist(offset, end)},
    );
    if (response is! List) {
      throw const FormatException('기도 초안 응답이 목록 형식이 아닙니다.');
    }
    drafts.addAll(
      response.map((row) => Map<String, dynamic>.from(row as Map)),
    );
  }
  return drafts;
}

/// Removes secret draft keys from a public row and overlays only an
/// editor-authorized draft returned by [fetchPrayerPendingDrafts].
Future<List<Map<String, dynamic>>> mergePrayerPendingDrafts(
  SupabaseClient client,
  List<Map<String, dynamic>> publicRows,
) async {
  final publicRowsWithoutDrafts = publicRows.map((row) {
    final sanitized = Map<String, dynamic>.from(row)
      ..remove('draft_content')
      ..remove('draft_updated_at');
    return sanitized;
  }).toList(growable: false);
  final prayerIds = publicRowsWithoutDrafts
      .map((row) => row['id']?.toString())
      .whereType<String>();
  final drafts = await fetchPrayerPendingDrafts(client, prayerIds);
  final draftsById = <String, Map<String, dynamic>>{
    for (final draft in drafts)
      if (draft['id'] != null) draft['id'].toString(): draft,
  };

  return publicRowsWithoutDrafts.map((row) {
    final draft = draftsById[row['id']?.toString()];
    if (draft == null) return row;
    return {
      ...row,
      'draft_content': draft['draft_content'],
      'draft_updated_at': draft['draft_updated_at'],
    };
  }).toList(growable: false);
}
