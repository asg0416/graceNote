/// Account metadata enriches an already-authorized roster; it never identifies
/// people by contact/name or changes the roster's historical person/membership.
List<Map<String, dynamic>> attachVerifiedRosterAccounts(
    List<Map<String, dynamic>> members, List<Map<String, dynamic>> accounts) {
  return members.map((member) {
    final personId = member['person_id'];
    final explicitAccountId = member['profile_id'];
    final candidates = accounts
        .where((account) =>
            personId is String &&
            personId.isNotEmpty &&
            account['person_id'] == personId &&
            account['id'] != null &&
            (explicitAccountId == null || account['id'] == explicitAccountId))
        .toList();
    final profile = candidates.length == 1 ? candidates.single : null;
    return <String, dynamic>{
      ...member,
      'profiles': profile,
      'profile_id': profile?['id'],
    };
  }).toList();
}
