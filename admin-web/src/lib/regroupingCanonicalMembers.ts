import type { CanonicalDirectoryRow } from './personDepartmentDirectoryDetail';

export type CanonicalRegroupingMemberOptions = {
  id?: string;
  groupId?: string | null;
  groupName?: string | null;
  sourceGroupId?: string | null;
  sourceGroupName?: string | null;
  startsWeekDate?: string | null;
  endsWeekDate?: string | null;
};

const nonEmpty = (value: unknown): string | null => {
  const text = value == null ? '' : String(value).trim();
  return text.length > 0 ? text : null;
};

const timestamp = (value: unknown): number => {
  const text = nonEmpty(value);
  if (!text) return Number.NEGATIVE_INFINITY;
  const parsed = new Date(text).getTime();
  return Number.isFinite(parsed) ? parsed : Number.NEGATIVE_INFINITY;
};

const currentPriority = (row: CanonicalDirectoryRow) => (
  row.membership_state === 'current' || row.is_current === true ? 0 : 1
);

/**
 * Resolves a saved season assignment to a canonical membership row. The
 * source membership is preferred; person_id is the only fallback identity.
 * Names and phone numbers are deliberately never used for matching.
 */
export const selectCanonicalRegroupingAssignmentRow = (
  rows: readonly CanonicalDirectoryRow[],
  assignment: Record<string, unknown>,
): CanonicalDirectoryRow | null => {
  const sourceMembershipId = nonEmpty(
    assignment.source_membership_id ??
    assignment.phase2_membership_id ??
    assignment.membership_id,
  );
  const personId = nonEmpty(assignment.person_id ?? assignment.phase2_person_id);

  const byMembership = sourceMembershipId
    ? rows.find((row) => (
      nonEmpty(row.membership_id) === sourceMembershipId &&
      (!personId || nonEmpty(row.person_id) === personId)
    ))
    : null;
  if (byMembership) return byMembership;

  const candidates = personId
    ? rows.filter((row) => nonEmpty(row.person_id) === personId)
    : [];
  return [...candidates].sort((left, right) => {
    const priorityDiff = currentPriority(left) - currentPriority(right);
    if (priorityDiff !== 0) return priorityDiff;

    const startsDiff = timestamp(right.starts_at) - timestamp(left.starts_at);
    if (startsDiff !== 0) return startsDiff;

    return String(left.membership_id || '').localeCompare(String(right.membership_id || ''));
  })[0] || null;
};

/**
 * Maps one canonical view row to the flat member shape used by the
 * regrouping board. `source_member_directory_id` is copied only from the
 * explicit nullable compatibility pointer exposed by the view.
 */
export const mapCanonicalRegroupingMember = (
  row: CanonicalDirectoryRow,
  options: CanonicalRegroupingMemberOptions = {},
): CanonicalDirectoryRow | null => {
  const membershipId = nonEmpty(row.membership_id);
  const personId = nonEmpty(row.person_id);
  if (!membershipId || !personId) return null;

  const displayName = nonEmpty(row.display_name) || nonEmpty(row.full_name) || '이름 없음';
  const groupId = options.groupId !== undefined ? options.groupId : nonEmpty(row.group_id);
  const groupName = options.groupName !== undefined ? options.groupName : nonEmpty(row.group_name);
  const sourceGroupId = options.sourceGroupId !== undefined
    ? options.sourceGroupId
    : nonEmpty(row.group_id);
  const sourceGroupName = options.sourceGroupName !== undefined
    ? options.sourceGroupName
    : nonEmpty(row.group_name);

  return {
    ...row,
    id: options.id || membershipId,
    membership_id: membershipId,
    phase2_membership_id: membershipId,
    source_membership_id: membershipId,
    person_id: personId,
    phase2_person_id: personId,
    source_member_directory_id: nonEmpty(row.legacy_member_directory_id),
    full_name: displayName,
    display_name: displayName,
    phone: nonEmpty(row.phone) || nonEmpty(row.normalized_phone) || '',
    group_id: groupId,
    group_name: groupName,
    role_in_group: nonEmpty(row.role_in_group) || nonEmpty(row.role) || 'member',
    is_active: row.is_active !== false,
    left_at: row.left_at ?? row.ends_at ?? null,
    source_membership_group_id: sourceGroupId,
    source_membership_group_name: sourceGroupName,
    starts_week_date: options.startsWeekDate ?? null,
    ends_week_date: options.endsWeekDate ?? null,
  };
};
