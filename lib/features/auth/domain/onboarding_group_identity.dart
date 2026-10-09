// Names are display labels and may repeat across departments.
String? resolveOnboardingGroupId(
  Map<String, dynamic> match,
  List<Map<String, dynamic>> groups,
) {
  final groupId = match['group_id']?.toString();
  final departmentId = match['department_id']?.toString();
  if (groupId == null || groupId.isEmpty) return null;
  final matching = groups.where((group) =>
      group['id']?.toString() == groupId &&
      (departmentId == null ||
          group['department_id']?.toString() == departmentId));
  return matching.length == 1 ? groupId : null;
}
