/* eslint-disable @typescript-eslint/no-explicit-any */

export type CanonicalDirectoryRow = Record<string, any>;
export type DirectoryRouteIdentity = 'legacy' | 'membership';

// The view is one row per canonical memberships row. The route compatibility
// id is intentionally selected separately below; membership_id must not be
// used as a substitute for an old member_directory route.
export const PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT = [
    'membership_id',
    'legacy_member_directory_id',
    'person_id',
    'church_id',
    'department_id',
    'department_name',
    'group_id',
    'group_name',
    'profile_id',
    'display_name',
    'full_name',
    'phone',
    'normalized_phone',
    'role',
    'role_in_group',
    'status',
    'membership_state',
    'is_current',
    'is_dormant',
    'is_ended',
    'is_scheduled',
    'is_active',
    'starts_at',
    'ends_at',
    'joined_at',
    'left_at',
    'created_at',
    'updated_at',
    'detail_created_at',
    'family_name',
    'spouse_name',
    'children_info',
    'notes',
    'birth_date',
    'wedding_anniversary',
    'avatar_url',
    'is_linked',
].join(', ');

const nonEmpty = (value: unknown): string | null => {
    const text = value == null ? '' : String(value).trim();
    return text.length > 0 ? text : null;
};

/**
 * Resolves the route identity for a row already returned by the canonical
 * directory view. A non-empty legacy id keeps the compatibility route;
 * canonical-only rows use their membership route. This does not inspect or
 * guess an id from a URL.
 */
export const routeIdentityForCanonicalRow = (
    row: CanonicalDirectoryRow,
): DirectoryRouteIdentity => (
    nonEmpty(row.legacy_member_directory_id) ? 'legacy' : 'membership'
);

/**
 * Builds a member detail URL only when the mapped row has an explicit route
 * identity and its corresponding canonical key. Missing keys fail closed so
 * callers never navigate to `/members/null` or reinterpret a membership id as
 * a legacy directory id.
 */
export const getCanonicalMemberDetailHref = (
    row: CanonicalDirectoryRow,
): string | null => {
    const routeIdentity = row.route_identity;
    if (routeIdentity !== 'legacy' && routeIdentity !== 'membership') return null;

    const routeId = routeIdentity === 'legacy'
        ? nonEmpty(row.legacy_member_directory_id)
        : nonEmpty(row.membership_id);
    if (!routeId) return null;

    const encodedRouteId = encodeURIComponent(routeId);
    return routeIdentity === 'membership'
        ? `/members/${encodedRouteId}?identity=membership`
        : `/members/${encodedRouteId}`;
};

const timestamp = (value: unknown): number | null => {
    const text = nonEmpty(value);
    if (!text) return null;
    const parsed = new Date(text).getTime();
    return Number.isFinite(parsed) ? parsed : null;
};

const statePriority = (row: CanonicalDirectoryRow): number => {
    if (row.membership_state === 'current' || row.is_current === true) return 0;
    // Once there is no current period, the route represents the latest
    // visible period regardless of whether it is scheduled, dormant, or
    // ended. The route must not silently prefer a state over chronology.
    return 1;
};

const selectCanonicalRouteRow = (
    rows: readonly CanonicalDirectoryRow[],
    routeColumn: 'legacy_member_directory_id' | 'membership_id',
    routeId: string,
): CanonicalDirectoryRow | null => {
    const normalizedRouteId = nonEmpty(routeId);
    if (!normalizedRouteId) return null;

    const candidates = rows
        .filter((row) => nonEmpty(row[routeColumn]) === normalizedRouteId)
        .map((row) => ({ row, index: rows.indexOf(row) }))
        .sort((left, right) => {
            const priorityDiff = statePriority(left.row) - statePriority(right.row);
            if (priorityDiff !== 0) return priorityDiff;

            const leftStart = timestamp(left.row.starts_at) ?? Number.NEGATIVE_INFINITY;
            const rightStart = timestamp(right.row.starts_at) ?? Number.NEGATIVE_INFINITY;
            if (leftStart !== rightStart) return rightStart - leftStart;

            const leftUpdated = timestamp(left.row.updated_at) ?? timestamp(left.row.created_at) ?? Number.NEGATIVE_INFINITY;
            const rightUpdated = timestamp(right.row.updated_at) ?? timestamp(right.row.created_at) ?? Number.NEGATIVE_INFINITY;
            if (leftUpdated !== rightUpdated) return rightUpdated - leftUpdated;

            const membershipDiff = String(left.row.membership_id || '').localeCompare(
                String(right.row.membership_id || ''),
            );
            return membershipDiff || left.index - right.index;
        });

    return candidates[0]?.row || null;
};

/**
 * Selects a detail row only for the legacy route key. A person_id or
 * membership_id match is deliberately not a route fallback.
 */
export const selectCanonicalDirectoryRow = (
    rows: readonly CanonicalDirectoryRow[],
    legacyDirectoryId: string,
): CanonicalDirectoryRow | null => (
    selectCanonicalRouteRow(rows, 'legacy_member_directory_id', legacyDirectoryId)
);

/**
 * Selects a detail row for an explicitly requested canonical membership
 * route. Callers must opt into this identity mode; no ID type is inferred.
 */
export const selectCanonicalMembershipRow = (
    rows: readonly CanonicalDirectoryRow[],
    membershipId: string,
): CanonicalDirectoryRow | null => (
    selectCanonicalRouteRow(rows, 'membership_id', membershipId)
);

/**
 * Selects one roster row per explicit route identity. Legacy directory rows
 * remain grouped by their legacy id so multiple membership periods collapse
 * to the current/latest period. Canonical-only rows have no legacy id, so
 * each membership id gets its own explicit membership route instead of being
 * dropped from the roster.
 */
export const selectCanonicalRosterRows = (
    rows: readonly CanonicalDirectoryRow[],
): CanonicalDirectoryRow[] => {
    const rowsByRoute = new Map<string, {
        identity: DirectoryRouteIdentity;
        routeId: string;
        rows: CanonicalDirectoryRow[];
    }>();

    rows.forEach((row) => {
        const legacyId = nonEmpty(row.legacy_member_directory_id);
        const membershipId = nonEmpty(row.membership_id);
        const identity = routeIdentityForCanonicalRow(row);
        const routeId = legacyId || membershipId;
        if (!routeId) return;

        const routeKey = `${identity}:${routeId}`;
        const route = rowsByRoute.get(routeKey);
        if (route) {
            route.rows.push(row);
            return;
        }

        rowsByRoute.set(routeKey, {
            identity,
            routeId,
            rows: [row],
        });
    });

    return Array.from(rowsByRoute.values())
        .map(({ identity, routeId, rows: matchingRows }) => identity === 'legacy'
            ? selectCanonicalDirectoryRow(matchingRows, routeId)
            : selectCanonicalMembershipRow(matchingRows, routeId))
        .filter((selection): selection is CanonicalDirectoryRow => Boolean(selection));
};

const displayStatus = (row: CanonicalDirectoryRow): string => {
    if (row.membership_state === 'ended' || row.is_ended === true) return 'ended';
    if (row.membership_state === 'dormant' || row.is_dormant === true) return 'inactive';
    return nonEmpty(row.status) || 'active';
};

const departmentAlias = (row: CanonicalDirectoryRow) => (
    row.department_name
        ? { name: row.department_name, color_hex: row.department_color_hex ?? null }
        : null
);

const groupAlias = (row: CanonicalDirectoryRow) => (
    row.group_name
        ? {
            name: row.group_name,
            color_hex: row.group_color_hex ?? null,
            // The view's state is authoritative when the old nested group
            // fields are absent.
            is_active: row.membership_state === 'current',
        }
        : null
);

/**
 * Maps a canonical view row to the flat member shape consumed by this page
 * and by the prayer-history helper. The route identity is explicit: legacy
 * routes keep their legacy id, while membership routes use membership_id.
 * A membership id is never silently substituted for a legacy route.
 */
export const mapCanonicalDirectoryRow = (
    row: CanonicalDirectoryRow,
    options: { routeIdentity?: DirectoryRouteIdentity } = {},
): CanonicalDirectoryRow => {
    const legacyId = nonEmpty(row.legacy_member_directory_id);
    const membershipId = nonEmpty(row.membership_id);
    const routeIdentity = options.routeIdentity || 'legacy';
    const displayName = row.display_name ?? row.full_name ?? '';
    return {
        ...row,
        id: routeIdentity === 'membership' ? membershipId : legacyId,
        route_identity: routeIdentity,
        legacy_member_directory_id: legacyId,
        full_name: displayName,
        display_name: displayName,
        phone: row.phone ?? row.normalized_phone ?? null,
        profile_id: row.profile_id ?? null,
        is_linked: row.is_linked ?? Boolean(row.profile_id),
        group_name: row.group_name ?? null,
        departments: departmentAlias(row),
        groups: groupAlias(row),
    };
};

/**
 * Maps a canonical view row to the nested membership shape used by the
 * existing affiliation/history cards. Membership id is the row id here;
 * unlike the detail route, this is not a route compatibility key.
 */
export const mapCanonicalMembershipRow = (
    row: CanonicalDirectoryRow,
): CanonicalDirectoryRow => {
    const membershipId = nonEmpty(row.membership_id);
    const displayName = row.display_name ?? row.full_name ?? '';
    return {
        ...row,
        id: membershipId,
        membership_id: membershipId,
        legacy_member_directory_id: nonEmpty(row.legacy_member_directory_id),
        full_name: displayName,
        display_name: displayName,
        role: row.role ?? row.role_in_group ?? 'member',
        role_in_group: row.role_in_group ?? row.role ?? 'member',
        status: displayStatus(row),
        departments: departmentAlias(row),
        groups: groupAlias(row),
    };
};
