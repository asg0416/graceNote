'use client';

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { supabase } from '@/lib/supabase';
import {
    Loader2,
    Calendar,
    Download,
    ChevronDown,
    CheckCircle2,
    XCircle,
    AlertCircle,
    Users,
    Church as ChurchIcon,
    Layers,
    Trophy,
    HeartPulse,
    TrendingUp,
    ChevronLeft,
    ChevronRight,
    Filter,
    BarChart3,
    CalendarDays
} from 'lucide-react';
import { cn } from '@/lib/utils';
import { Modal } from '@/components/Modal';
import { dialog } from '@/components/DialogProvider';
import { SeasonBadge } from '@/components/SeasonBadge';
import {
    addSnapshotMember,
    ensureAttendanceRosterSnapshot,
    fetchAttendanceRosterSnapshotMembers,
    loadGroupRosterIntoSnapshot,
    loadMissingGroupRostersIntoSnapshot,
    setSnapshotMemberIncluded,
    setSnapshotMemberStatus,
    type AttendanceRosterSnapshotMembersClient,
    type AttendanceRosterSnapshotRpcClient,
    type AttendanceRosterSnapshotMember,
    type SnapshotAttendanceStatus,
    type SnapshotAttendanceMetrics,
} from '@/lib/attendanceRosterSnapshots';
import {
    buildAttendanceTargetExplanation,
    calculateWeekAttendanceMetrics,
    getActiveRosterForWeek,
    getWeekAttendanceTargetDetails,
    type AttendanceRosterMember,
} from '@/lib/attendanceMetrics';
import { applyAttendanceWeekGroupDisplayNames } from '@/lib/attendanceGroupDisplay';
import {
    buildSubmittedRecordKeys,
    buildWeekGroupKey,
    type GroupWeekRecordSubmissionRow,
} from '@/lib/groupWeekRecordSubmissions';
import {
    buildSeasonPlanAttendanceRoster,
    type SeasonPlanAssignment,
    type SeasonPlanDirectoryMember,
    type SeasonPlanGroup,
} from '@/lib/attendanceSeasonRoster';
import {
    PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT,
    type CanonicalDirectoryRow,
} from '@/lib/personDepartmentDirectoryDetail';
import * as XLSX from 'xlsx';

type AttendanceDirectoryMember = {
    id: string;
    membership_id?: string | null;
    legacy_member_directory_id?: string | null;
    full_name?: string | null;
    group_id?: string | null;
    group_name?: string | null;
    person_id?: string | null;
    phase2_membership_source?: string | null;
    role_in_group?: string | null;
    family_name?: string | null;
    spouse_name?: string | null;
    children_info?: string | null;
    starts_at?: string | null;
    ends_at?: string | null;
    membership_status?: string | null;
    is_active?: boolean | null;
    [key: string]: unknown;
};

type AttendanceRosterIdentityMember = AttendanceRosterMember & {
    legacyMemberDirectoryId?: string | null;
    membershipId?: string | null;
};

type AttendanceDashboardItem = {
    id: string;
    snapshotMemberId?: string | null;
    personId?: string | null;
    legacyMemberDirectoryId?: string | null;
    membershipId?: string | null;
    groupId?: string | null;
    name: string;
    department: string;
    group: string;
    role: string;
    status: string;
    updatedAt: string | null;
    spouseName?: string | null;
    familyName?: string | null;
    included?: boolean;
    submittedStatus?: SnapshotAttendanceStatus | null;
    hasSubmissionConflict?: boolean;
    reason?: string | null;
    isTargetMember?: boolean;
    isOutOfPeriodRecord?: boolean;
};

type AttendanceGroupRow = {
    id: string;
    name: string;
    created_at?: string | null;
    active_from?: string | null;
    ended_at?: string | null;
    is_active?: boolean | null;
};

type SnapshotAddCandidate = {
    personId: string;
    name: string;
    groupName?: string | null;
    scopeLabel: string;
};

type ExportAttendancePerson = {
    name: string;
    role: string;
    groupName: string;
    spouseName?: string | null;
    familyName?: string | null;
    weeks: Map<string, AttendanceRosterSnapshotMember>;
};

const SUBMISSION_CONFLICT_KEEP_ADMIN_REASON = 'admin attendance dashboard keep admin over submitted attendance';

const toDateOnly = (value?: string | null) => (
    value ? value.slice(0, 10) : null
);

const isGroupActiveOnWeek = (group: AttendanceGroupRow, weekDate: string) => {
    const activeFrom = toDateOnly(group.active_from) || toDateOnly(group.created_at);
    const endedAt = toDateOnly(group.ended_at);

    return (!activeFrom || activeFrom <= weekDate) && (!endedAt || endedAt >= weekDate);
};

const applySeasonGroupPeriodsForWeek = async (
    departmentId: string,
    weekDate: string,
    groups: AttendanceGroupRow[]
) => {
    if (!departmentId || !weekDate || groups.length === 0) return groups;

    const { data: seasons, error: seasonsError } = await supabase
        .from('regrouping_seasons')
        .select('id')
        .eq('department_id', departmentId)
        .eq('status', 'applied')
        .lte('effective_week_date', weekDate)
        .or(`end_week_date.is.null,end_week_date.gte.${weekDate}`)
        .order('effective_week_date', { ascending: false })
        .limit(1);

    if (seasonsError) throw buildQueryError('attendance season lookup failed', seasonsError);
    const seasonId = (seasons || [])[0]?.id as string | undefined;
    if (!seasonId) return groups;

    const sourceGroupIds = groups.map((group) => group.id).filter(Boolean);
    if (sourceGroupIds.length === 0) return groups;

    const { data: planGroups, error: planGroupsError } = await supabase
        .from('regrouping_plan_groups')
        .select('source_group_id, name, starts_week_date, ends_week_date, plan_status')
        .eq('season_id', seasonId)
        .in('source_group_id', sourceGroupIds);

    if (planGroupsError) throw buildQueryError('attendance season group periods lookup failed', planGroupsError);
    const planByGroupId = new Map(
        (planGroups || [])
            .filter((row) => row.source_group_id)
            .map((row) => [row.source_group_id as string, row])
    );

    if (planByGroupId.size === 0) return groups;

    return groups.map((group) => {
        const plan = planByGroupId.get(group.id);
        if (!plan) return group;

        return {
            ...group,
            name: plan.name || group.name,
            active_from: plan.starts_week_date || group.active_from,
            ended_at: plan.ends_week_date || group.ended_at,
            is_active: plan.plan_status === 'ended' ? false : group.is_active,
        };
    });
};

const createSeasonGroupPeriodResolver = async (
    departmentId: string,
    weekDates: string[],
    groups: AttendanceGroupRow[]
) => {
    const uniqueWeekDates = Array.from(new Set(weekDates.map(toDateOnly).filter((value): value is string => Boolean(value))));
    if (!departmentId || uniqueWeekDates.length === 0 || groups.length === 0) {
        return (weekDate: string) => groups.filter((group) => isGroupActiveOnWeek(group, weekDate));
    }

    const sortedWeekDates = [...uniqueWeekDates].sort((a, b) => a.localeCompare(b));
    const minWeekDate = sortedWeekDates[0];
    const maxWeekDate = sortedWeekDates[sortedWeekDates.length - 1];

    const { data: seasons, error: seasonsError } = await supabase
        .from('regrouping_seasons')
        .select('id, effective_week_date, end_week_date')
        .eq('department_id', departmentId)
        .eq('status', 'applied')
        .lte('effective_week_date', maxWeekDate)
        .or(`end_week_date.is.null,end_week_date.gte.${minWeekDate}`)
        .order('effective_week_date', { ascending: false });

    if (seasonsError) throw buildQueryError('attendance season resolver lookup failed', seasonsError);

    const seasonRows = (seasons || []) as Array<{
        id: string;
        effective_week_date?: string | null;
        end_week_date?: string | null;
    }>;

    if (seasonRows.length === 0) {
        return (weekDate: string) => groups.filter((group) => isGroupActiveOnWeek(group, weekDate));
    }

    const sourceGroupIds = groups.map((group) => group.id).filter(Boolean);
    const seasonIds = seasonRows.map((season) => season.id).filter(Boolean);
    if (sourceGroupIds.length === 0 || seasonIds.length === 0) {
        return (weekDate: string) => groups.filter((group) => isGroupActiveOnWeek(group, weekDate));
    }

    const { data: planGroups, error: planGroupsError } = await supabase
        .from('regrouping_plan_groups')
        .select('season_id, source_group_id, name, starts_week_date, ends_week_date, plan_status')
        .in('season_id', seasonIds)
        .in('source_group_id', sourceGroupIds);

    if (planGroupsError) throw buildQueryError('attendance season resolver group periods lookup failed', planGroupsError);

    const planBySeasonAndGroupId = new Map<string, Map<string, {
        name?: string | null;
        starts_week_date?: string | null;
        ends_week_date?: string | null;
        plan_status?: string | null;
    }>>();

    (planGroups || []).forEach((row) => {
        const seasonId = row.season_id as string | null;
        const groupId = row.source_group_id as string | null;
        if (!seasonId || !groupId) return;
        const groupPlan = planBySeasonAndGroupId.get(seasonId) || new Map<string, {
            name?: string | null;
            starts_week_date?: string | null;
            ends_week_date?: string | null;
            plan_status?: string | null;
        }>();
        groupPlan.set(groupId, {
            name: row.name as string | null,
            starts_week_date: row.starts_week_date as string | null,
            ends_week_date: row.ends_week_date as string | null,
            plan_status: row.plan_status as string | null,
        });
        planBySeasonAndGroupId.set(seasonId, groupPlan);
    });

    return (weekDate: string) => {
        const normalizedWeekDate = toDateOnly(weekDate) || weekDate;
        const season = seasonRows.find((row) => {
            const startsAt = toDateOnly(row.effective_week_date);
            const endsAt = toDateOnly(row.end_week_date);
            return (!startsAt || startsAt <= normalizedWeekDate) && (!endsAt || endsAt >= normalizedWeekDate);
        });

        if (!season) {
            return groups.filter((group) => isGroupActiveOnWeek(group, normalizedWeekDate));
        }

        const planByGroupId = planBySeasonAndGroupId.get(season.id);
        const seasonAwareGroups = groups.map((group) => {
            const plan = planByGroupId?.get(group.id);
            if (!plan) return group;

            return {
                ...group,
                name: plan.name || group.name,
                active_from: plan.starts_week_date || group.active_from,
                ended_at: plan.ends_week_date || group.ended_at,
                is_active: plan.plan_status === 'ended' ? false : group.is_active,
            };
        });

        return seasonAwareGroups.filter((group) => isGroupActiveOnWeek(group, normalizedWeekDate));
    };
};

const toDateKey = (value?: string | null) => value?.slice(0, 10) || '';
const getRecordGroupId = (row: { group_id?: string | null; recorded_group_id?: string | null }) =>
    row.recorded_group_id || row.group_id || null;
const getAttendanceIdentityKey = (row: Pick<AttendanceRow, 'directory_member_id' | 'membership_id'>) => (
    row.directory_member_id || row.membership_id || null
);
const getAttendancePersonGroupKey = (
    groupId: string | null | undefined,
    personId: string | null | undefined
) => `${groupId || '미편성'}::${personId || 'unknown'}`;

const getAttendanceRosterIdentityKey = (
    row: AttendanceRow,
    roster: readonly AttendanceRosterMember[]
) => {
    const recordGroupId = getRecordGroupId(row);
    const rosterMember = row.person_id
        ? roster.find((member) => (
            member.personId === row.person_id &&
            (recordGroupId ? member.groupId === recordGroupId : !member.groupId)
        ))
        : undefined;
    return rosterMember?.directoryMemberId || getAttendanceIdentityKey(row);
};

type AttendanceStatusRow = {
    status?: string | null;
};

type AttendanceRow = AttendanceStatusRow & {
    week_id?: string | null;
    directory_member_id?: string | null;
    group_id?: string | null;
    person_id?: string | null;
    membership_id?: string | null;
    recorded_group_id?: string | null;
    updated_at?: string | null;
    groups?: {
        id?: string | null;
        name?: string | null;
    } | null;
};

type WeekRow = {
    id: string;
    week_date: string;
};

type ProfileRow = {
    id: string;
    full_name?: string | null;
    role?: string | null;
    admin_status?: string | null;
    is_master?: boolean | null;
    church_id?: string | null;
    department_id?: string | null;
    churches?: { name?: string | null } | { name?: string | null }[] | null;
};

type ChurchRow = {
    id: string;
    name: string;
};

type DepartmentRow = {
    id: string;
    name: string;
    church_id?: string | null;
};

type GroupStat = {
    name: string;
    present: number;
    total: number;
    outOfPeriodPresent?: number;
    outOfPeriodTotal?: number;
};

const getGroupAttendanceRate = (group: GroupStat) => (
    group.total > 0 ? Math.round((group.present / group.total) * 100) : null
);

type UnlinkedAttendanceGroupWarning = {
    groupName: string;
    count: number;
};

type WeeklyTrendDatum = {
    id: string;
    date: string;
    present: number;
    total: number;
    rate: number | null;
    isNoMeetingDay: boolean;
    hasError?: boolean;
};

type InsightPersonReport = {
    id: string;
    directoryMemberId?: string | null;
    membershipId?: string | null;
    full_name: string;
    group_name: string;
    presentWeekIds: Set<string>;
    totalWeekIds: Set<string>;
    rate: number;
    presentCount: number;
    consecutiveAbsences: boolean;
    totalWeeks: number;
};

type InsightReportMember = AttendanceRosterSnapshotMember & {
    membershipId?: string | null;
};

type InsightGroupRanking = {
    name: string;
    presentSum: number;
    totalAttCount: number;
    rate: number;
    weekCount: number;
    dataWeekCount: number;
    periodWeekCount: number;
    averagePresent: number;
    averageTarget: number;
};

type InsightSubmissionRiskGroup = {
    id: string;
    name: string;
    expectedWeeks: number;
    submittedWeeks: number;
    missedWeeks: number;
    missedWeekLabels: string[];
    missedWeekDates: string[];
    noAttendanceWeeks: number;
    noAttendanceWeekLabels: string[];
    noAttendanceWeekDates: string[];
    noPrayerWeeks: number;
    noPrayerWeekLabels: string[];
    noPrayerWeekDates: string[];
    averageTarget: number;
    riskRate: number;
};

type SupabaseErrorLike = {
    message?: string;
    code?: string;
    details?: string;
    hint?: string;
};

const buildQueryError = (label: string, error: unknown) => {
    const supabaseError = error as SupabaseErrorLike | null | undefined;
    const parts = [
        supabaseError?.message,
        supabaseError?.code ? `code=${supabaseError.code}` : null,
        supabaseError?.details ? `details=${supabaseError.details}` : null,
        supabaseError?.hint ? `hint=${supabaseError.hint}` : null,
    ].filter(Boolean);

    return new Error(`${label}: ${parts.join(' / ') || 'unknown error'}`);
};

const normalizeAttendanceIdentity = (value: unknown): string | null => {
    const text = value == null ? '' : String(value).trim();
    return text.length > 0 ? text : null;
};

const mapCanonicalAttendanceDirectoryMember = (
    row: CanonicalDirectoryRow
): AttendanceDirectoryMember | null => {
    const membershipId = normalizeAttendanceIdentity(row.membership_id);
    const legacyMemberDirectoryId = normalizeAttendanceIdentity(row.legacy_member_directory_id);
    const personId = normalizeAttendanceIdentity(row.person_id);
    const id = legacyMemberDirectoryId || membershipId;
    if (!id || !personId) return null;

    const membershipState = normalizeAttendanceIdentity(row.membership_state);
    return {
        ...row,
        id,
        membership_id: membershipId,
        legacy_member_directory_id: legacyMemberDirectoryId,
        person_id: personId,
        full_name: row.display_name ?? row.full_name ?? '이름 없음',
        group_id: normalizeAttendanceIdentity(row.group_id),
        group_name: row.group_name ?? null,
        role_in_group: row.role_in_group ?? row.role ?? 'member',
        membership_status: membershipState || normalizeAttendanceIdentity(row.status) || 'active',
        starts_at: row.starts_at ?? null,
        ends_at: row.ends_at ?? null,
        is_active: row.is_active ?? membershipState === 'current',
        phase2_membership_source: 'person_department_directory_read',
    };
};

const isAttendanceMemberInPeriod = (
    member: AttendanceDirectoryMember,
    weekDate: string
) => {
    const week = toDateOnly(weekDate);
    if (!week) return false;

    const starts = toDateOnly(member.starts_at);
    const ends = toDateOnly(member.ends_at);
    return (!starts || starts <= week) && (!ends || ends >= week);
};

const attendanceMembershipStateRank = (
    member: Pick<AttendanceDirectoryMember, 'membership_status'>
) => {
    switch (member.membership_status) {
        case 'current':
            return 0;
        case 'scheduled':
            return 1;
        case 'dormant':
            return 2;
        case 'ended':
            return 3;
        default:
            return 4;
    }
};

const selectCanonicalAttendanceMember = (
    candidates: readonly AttendanceDirectoryMember[],
    weekDate: string,
    preferredGroupId?: string | null,
): AttendanceDirectoryMember | null => {
    const groupCandidates = preferredGroupId !== undefined
        ? candidates.filter((candidate) => candidate.group_id === preferredGroupId)
        : [];
    const pool = groupCandidates.length > 0 ? groupCandidates : [...candidates];

    return [...pool].sort((left, right) => {
        const leftInPeriod = isAttendanceMemberInPeriod(left, weekDate);
        const rightInPeriod = isAttendanceMemberInPeriod(right, weekDate);
        if (leftInPeriod !== rightInPeriod) return leftInPeriod ? -1 : 1;

        const stateDiff = attendanceMembershipStateRank(left) - attendanceMembershipStateRank(right);
        if (stateDiff !== 0) return stateDiff;

        const leftStarts = toDateOnly(left.starts_at) || '';
        const rightStarts = toDateOnly(right.starts_at) || '';
        if (leftStarts !== rightStarts) return rightStarts.localeCompare(leftStarts);

        const leftUpdated = String(left.updated_at || left.created_at || '');
        const rightUpdated = String(right.updated_at || right.created_at || '');
        if (leftUpdated !== rightUpdated) return rightUpdated.localeCompare(leftUpdated);

        return left.id.localeCompare(right.id);
    })[0] || null;
};

const fetchMembershipRoster = async (
    departmentId: string
): Promise<AttendanceDirectoryMember[]> => {
    const { data, error } = await supabase
        .from('person_department_directory_read')
        .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
        .eq('department_id', departmentId)
        .in('membership_state', ['current', 'scheduled'])
        .order('full_name', { ascending: true });

    if (error) throw buildQueryError('canonical attendance roster query failed', error);

    return ((data || []) as CanonicalDirectoryRow[])
        .map(mapCanonicalAttendanceDirectoryMember)
        .filter((member): member is AttendanceDirectoryMember => Boolean(member));
};

type AttendanceSeasonContext = {
    id: string;
    title?: string | null;
    status?: string | null;
    effective_week_date?: string | null;
    end_week_date?: string | null;
};

type RegroupingSeasonRow = AttendanceSeasonContext;

type RegroupingPlanGroupRow = {
    id: string;
    source_group_id?: string | null;
    name?: string | null;
    starts_week_date?: string | null;
    ends_week_date?: string | null;
    plan_status?: string | null;
    sort_order?: number | null;
};

type RegroupingPlanAssignmentRow = {
    id: string;
    plan_group_id?: string | null;
    person_id?: string | null;
    role_in_group?: string | null;
    starts_week_date?: string | null;
    ends_week_date?: string | null;
    sort_order?: number | null;
    source_member_directory_id?: string | null;
};

const fetchSeasonPlanRoster = async (
    departmentId: string,
    weekDate: string
): Promise<AttendanceDirectoryMember[] | null> => {
    const { data: seasons, error: seasonsError } = await supabase
        .from('regrouping_seasons')
        .select('id')
        .eq('department_id', departmentId)
        .eq('status', 'applied')
        .lte('effective_week_date', weekDate)
        .or(`end_week_date.is.null,end_week_date.gte.${weekDate}`)
        .order('effective_week_date', { ascending: false })
        .limit(1);

    if (seasonsError) throw buildQueryError('attendance season roster season lookup failed', seasonsError);
    const seasonId = ((seasons || []) as RegroupingSeasonRow[])[0]?.id;
    if (!seasonId) return null;

    const { data: planGroups, error: planGroupsError } = await supabase
        .from('regrouping_plan_groups')
        .select('id, source_group_id, name, starts_week_date, ends_week_date, plan_status, sort_order')
        .eq('season_id', seasonId)
        .order('sort_order', { ascending: true })
        .order('name', { ascending: true });

    if (planGroupsError) throw buildQueryError('attendance season roster group lookup failed', planGroupsError);

    const { data: assignments, error: assignmentsError } = await supabase
        .from('regrouping_plan_assignments')
        .select('id, plan_group_id, person_id, role_in_group, starts_week_date, ends_week_date, sort_order, source_member_directory_id')
        .eq('season_id', seasonId)
        .not('plan_group_id', 'is', null)
        .order('sort_order', { ascending: true });

    if (assignmentsError) throw buildQueryError('attendance season roster assignment lookup failed', assignmentsError);

    const typedAssignments = (assignments || []) as RegroupingPlanAssignmentRow[];
    if (typedAssignments.length === 0) return null;

    const directoryIds = Array.from(new Set(
        typedAssignments
            .map((assignment) => assignment.source_member_directory_id)
            .filter((id): id is string => Boolean(id))
    ));
    const personIds = Array.from(new Set(
        typedAssignments
            .map((assignment) => assignment.person_id)
            .filter((id): id is string => Boolean(id))
    ));
    const seasonPlanGroups: SeasonPlanGroup[] = ((planGroups || []) as RegroupingPlanGroupRow[]).map((group) => ({
        id: group.id,
        sourceGroupId: group.source_group_id || null,
        name: group.name || null,
        startsWeekDate: group.starts_week_date || null,
        endsWeekDate: group.ends_week_date || null,
        planStatus: group.plan_status || null,
        sortOrder: group.sort_order ?? null,
    }));
    const sourceGroupIdByPlanGroupId = new Map(
        seasonPlanGroups.map((group) => [group.id, group.sourceGroupId || null])
    );

    const canonicalRowsByLegacyId = new Map<string, AttendanceDirectoryMember[]>();
    const canonicalRowsByPersonId = new Map<string, AttendanceDirectoryMember[]>();
    const canonicalLookupIds = directoryIds.length > 0 || personIds.length > 0;

    if (canonicalLookupIds) {
        const { data: canonicalRows, error: canonicalRowsError } = await supabase
            .from('person_department_directory_read')
            .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
            .eq('department_id', departmentId);

        if (canonicalRowsError) {
            throw buildQueryError('attendance season roster canonical directory lookup failed', canonicalRowsError);
        }

        ((canonicalRows || []) as CanonicalDirectoryRow[])
            .map(mapCanonicalAttendanceDirectoryMember)
            .filter((member): member is AttendanceDirectoryMember => Boolean(member))
            .forEach((member) => {
                const legacyId = member.legacy_member_directory_id;
                if (legacyId) {
                    canonicalRowsByLegacyId.set(legacyId, [
                        ...(canonicalRowsByLegacyId.get(legacyId) || []),
                        member,
                    ]);
                }

                const personId = member.person_id;
                if (personId) {
                    canonicalRowsByPersonId.set(personId, [
                        ...(canonicalRowsByPersonId.get(personId) || []),
                        member,
                    ]);
                }
            });
    }

    const seasonAssignments: SeasonPlanAssignment[] = typedAssignments.map((assignment) => ({
        id: assignment.id,
        planGroupId: assignment.plan_group_id || null,
        personId: assignment.person_id || null,
        sourceMemberDirectoryId: assignment.source_member_directory_id || null,
        role: assignment.role_in_group || null,
        startsWeekDate: assignment.starts_week_date || null,
        endsWeekDate: assignment.ends_week_date || null,
        sortOrder: assignment.sort_order ?? null,
    }));
    // Resolve each assignment against its explicit canonical membership row.
    // Building one assignment at a time keeps two canonical memberships for
    // the same person in different groups distinct when no legacy id exists.
    const rosterByGroupPerson = new Map<string, AttendanceDirectoryMember>();
    typedAssignments.forEach((assignment, index) => {
        const preferredGroupId = assignment.plan_group_id
            ? sourceGroupIdByPlanGroupId.get(assignment.plan_group_id) || null
            : null;
        const legacyId = assignment.source_member_directory_id;
        const personId = assignment.person_id;
        const legacyRow = legacyId
            ? selectCanonicalAttendanceMember(canonicalRowsByLegacyId.get(legacyId) || [], weekDate, preferredGroupId)
            : null;
        const personRow = personId
            ? selectCanonicalAttendanceMember(canonicalRowsByPersonId.get(personId) || [], weekDate, preferredGroupId)
            : null;
        const sourceRow = legacyRow || personRow;
        if (!sourceRow) return;

        const assignmentRoster = buildSeasonPlanAttendanceRoster({
            weekDate,
            planGroups: seasonPlanGroups,
            assignments: [seasonAssignments[index]],
            directoryMembers: [sourceRow as SeasonPlanDirectoryMember],
        }) as AttendanceDirectoryMember[];
        assignmentRoster.forEach((member) => {
            const key = `${member.group_id || member.group_name || '미편성'}::${member.person_id}`;
            const previous = rosterByGroupPerson.get(key);
            if (!previous || (previous.role_in_group !== 'leader' && member.role_in_group === 'leader')) {
                rosterByGroupPerson.set(key, member);
            }
        });
    });

    return Array.from(rosterByGroupPerson.values());
};

const fetchAttendanceSeasonContext = async (
    departmentId: string,
    weekDate: string
): Promise<AttendanceSeasonContext | null> => {
    const { data: coveringSeasons, error } = await supabase
        .from('regrouping_seasons')
        .select('id, title, status, effective_week_date, end_week_date')
        .eq('department_id', departmentId)
        .in('status', ['applied', 'archived'])
        .lte('effective_week_date', weekDate)
        .or(`end_week_date.is.null,end_week_date.gte.${weekDate}`)
        .order('effective_week_date', { ascending: false })
        .limit(1);

    if (error) {
        throw buildQueryError('attendance season context lookup failed', error);
    }

    const coveringSeason = ((coveringSeasons || []) as AttendanceSeasonContext[])[0] || null;
    if (coveringSeason) return coveringSeason;

    const { data: latestSeasons, error: latestError } = await supabase
        .from('regrouping_seasons')
        .select('id, title, status, effective_week_date, end_week_date')
        .eq('department_id', departmentId)
        .in('status', ['applied', 'archived'])
        .lte('effective_week_date', weekDate)
        .order('effective_week_date', { ascending: false })
        .limit(1);

    if (latestError) {
        throw buildQueryError('attendance latest season context lookup failed', latestError);
    }

    return ((latestSeasons || []) as AttendanceSeasonContext[])[0] || null;
};

const fetchAttendanceRoster = async (
    departmentId: string
): Promise<AttendanceDirectoryMember[]> => {
    return fetchMembershipRoster(departmentId);
};

const toAttendanceRosterMembers = (
    roster: AttendanceDirectoryMember[]
): AttendanceRosterIdentityMember[] => {
    const byGroupPerson = new Map<string, AttendanceRosterIdentityMember>();

    roster
        .filter((member) => member.person_id && member.id)
        .forEach((member) => {
            const rosterMember: AttendanceRosterIdentityMember = {
                // This remains the stable UI/metrics key for compatibility.
                // For canonical-only memberships it is membership_id; it is
                // never written back as legacy_member_directory_id.
                directoryMemberId: member.id,
                personId: String(member.person_id),
                fullName: member.full_name || '이름 없음',
                groupId: member.group_id || null,
                groupName: member.group_name || null,
                role: member.role_in_group || null,
                spouseName: member.spouse_name || null,
                familyName: member.family_name || null,
                startsAt: member.starts_at || null,
                endsAt: member.ends_at || null,
                status: String(member.membership_status || (member.is_active === false ? 'inactive' : 'active')),
                legacyMemberDirectoryId: member.legacy_member_directory_id || null,
                membershipId: member.membership_id || null,
            };
            const key = `${rosterMember.groupId || rosterMember.groupName || '미편성'}::${rosterMember.personId}`;
            const previous = byGroupPerson.get(key);
            if (!previous) {
                byGroupPerson.set(key, rosterMember);
                return;
            }

            const previousRoleRank = previous.role === 'leader' ? 0 : 1;
            const nextRoleRank = rosterMember.role === 'leader' ? 0 : 1;
            const previousStateRank = attendanceMembershipStateRank({
                membership_status: previous.status,
            });
            const nextStateRank = attendanceMembershipStateRank({
                membership_status: rosterMember.status,
            });
            const shouldReplace = (
                nextStateRank < previousStateRank ||
                (
                    nextStateRank === previousStateRank &&
                    (
                        nextRoleRank < previousRoleRank ||
                        (
                            nextRoleRank === previousRoleRank &&
                            (rosterMember.startsAt || '') > (previous.startsAt || '')
                        )
                    )
                )
            );
            if (shouldReplace) {
                byGroupPerson.set(key, rosterMember);
            }
        });

    return Array.from(byGroupPerson.values());
};

const getRosterLegacyMemberDirectoryId = (member: AttendanceRosterMember) => (
    (member as AttendanceRosterIdentityMember).legacyMemberDirectoryId || null
);

const getRosterMembershipId = (member: AttendanceRosterMember) => (
    (member as AttendanceRosterIdentityMember).membershipId || null
);

const getAttendanceItemFamilyKey = (item: AttendanceDashboardItem) => {
    if (item.familyName) return `family:${item.familyName}`;
    if (item.spouseName) return `spouse:${[item.name, item.spouseName].sort().join('_')}`;
    return `person:${item.name}`;
};

const sortAttendanceItemsForDisplay = (
    items: AttendanceDashboardItem[],
    groupOrder = new Map<string, number>()
) => {
    return [...items].sort((a, b) => {
        const aGroupOrder = groupOrder.get(a.group) ?? 9999;
        const bGroupOrder = groupOrder.get(b.group) ?? 9999;
        const groupOrderDiff = aGroupOrder - bGroupOrder;
        if (groupOrderDiff !== 0) return groupOrderDiff;

        const groupDiff = a.group.localeCompare(b.group);
        if (groupDiff !== 0) return groupDiff;

        const familyDiff = getAttendanceItemFamilyKey(a).localeCompare(getAttendanceItemFamilyKey(b));
        if (familyDiff !== 0) return familyDiff;

        return a.name.localeCompare(b.name);
    });
};

const applyAttendanceRowsToSnapshotMembers = (
    snapshotMembers: AttendanceRosterSnapshotMember[],
    attendanceRows: AttendanceRow[]
) => {
    const attendanceByIdentity = new Map<string, AttendanceRow>();
    const attendanceByPersonGroup = new Map<string, AttendanceRow>();
    attendanceRows.forEach((row) => {
        const identityKey = getAttendanceIdentityKey(row);
        if (identityKey) attendanceByIdentity.set(identityKey, row);

        const groupId = getRecordGroupId(row);
        if (row.person_id) {
            attendanceByPersonGroup.set(getAttendancePersonGroupKey(groupId, row.person_id), row);
        }
    });

    return snapshotMembers.map((member) => {
        // Snapshot display fields remain immutable here. Attendance status
        // can be hydrated by its opaque legacy key, canonical membership key,
        // or the persisted person/recorded-group pair for canonical-only rows.
        const attendance = (member.legacyMemberDirectoryId
            ? attendanceByIdentity.get(member.legacyMemberDirectoryId)
            : undefined)
            || attendanceByPersonGroup.get(getAttendancePersonGroupKey(member.groupId, member.personId));

        return {
            ...member,
            attendanceStatus: member.attendanceStatus === 'unknown' && (
                attendance?.status === 'present' || attendance?.status === 'late' || attendance?.status === 'absent'
            )
                ? attendance.status
                : member.attendanceStatus,
        };
    });
};

const normalizeSubmittedAttendanceStatus = (
    status?: string | null
): SnapshotAttendanceStatus | null => {
    if (status === 'present' || status === 'late' || status === 'absent') {
        return status;
    }

    return null;
};

const isLinkedAttendanceRow = (row: AttendanceRow) => (
    Boolean(row.person_id || row.directory_member_id || row.membership_id)
);

const hasMeaningfulSnapshotEvidence = (member: AttendanceRosterSnapshotMember) => (
    member.attendanceStatus !== 'unknown' ||
    member.source !== 'auto_membership' ||
    Boolean(member.reason)
);

const hasAdminSnapshotDecision = (member?: AttendanceRosterSnapshotMember | null) => {
    if (!member) return false;
    if (member.included === false) return true;
    if (member.reason) return true;
    return Boolean(member.source && member.source !== 'attendance_snapshot' && member.source !== 'auto_membership');
};

const getCompactAttendanceLabel = (status?: SnapshotAttendanceStatus | null) => {
    switch (status) {
        case 'present':
            return '출석';
        case 'late':
            return '지각';
        case 'absent':
            return '결석';
        default:
            return '미확인';
    }
};

const getExportAttendanceMark = (status?: SnapshotAttendanceStatus | null) => {
    switch (status) {
        case 'present':
            return 'O';
        case 'late':
            return 'L';
        case 'absent':
        case 'unknown':
            return 'X';
        default:
            return '-';
    }
};

const mergeExportAttendanceStatus = (
    current: SnapshotAttendanceStatus,
    incoming: SnapshotAttendanceStatus
): SnapshotAttendanceStatus => {
    if (current === 'present' || incoming === 'present') return 'present';
    if (current === 'late' || incoming === 'late') return 'late';
    return 'absent';
};

const formatRosterMemberNames = (
    members: AttendanceRosterMember[],
    personIds: Set<string>,
    limit = 5
) => {
    const names = Array.from(new Set(members
        .filter((member) => personIds.has(member.personId))
        .map((member) => member.fullName)
    )).filter(Boolean);

    if (names.length <= limit) return names.join(', ');
    return `${names.slice(0, limit).join(', ')} 외 ${names.length - limit}명`;
};

const formatShortWeekDate = (date: string) => {
    const [, month, day] = date.split('-');
    return month && day ? `${Number(month)}/${Number(day)}` : date;
};

const InsightSummarySkeleton = () => (
    <div className="rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-950/30">
        <div className="flex items-center justify-between">
            <div className="h-3 w-20 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
            <div className="h-4 w-4 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
        </div>
        <div className="mt-4 h-8 w-16 animate-pulse rounded-2xl bg-slate-100 dark:bg-slate-800" />
        <div className="mt-3 h-3 w-28 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
    </div>
);

const InsightPanelSkeleton = () => (
    <div className="space-y-5 rounded-[2rem] border border-slate-100 bg-slate-50/60 p-5 dark:border-slate-800 dark:bg-slate-950/30">
        <div className="flex items-center gap-3">
            <div className="h-9 w-9 animate-pulse rounded-2xl bg-slate-100 dark:bg-slate-800" />
            <div className="space-y-2">
                <div className="h-4 w-28 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
                <div className="h-3 w-40 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
            </div>
        </div>
        <div className="space-y-3">
            {[0, 1, 2, 3].map((item) => (
                <div key={item} className="rounded-3xl bg-white p-4 shadow-sm ring-1 ring-slate-100 dark:bg-slate-900/70 dark:ring-slate-800">
                    <div className="flex items-center justify-between">
                        <div className="flex items-center gap-4">
                            <div className="h-9 w-9 animate-pulse rounded-2xl bg-slate-100 dark:bg-slate-800" />
                            <div className="space-y-2">
                                <div className="h-3.5 w-24 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
                                <div className="h-3 w-16 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
                            </div>
                        </div>
                        <div className="h-4 w-10 animate-pulse rounded-full bg-slate-100 dark:bg-slate-800" />
                    </div>
                </div>
            ))}
        </div>
    </div>
);

const getSnapshotMembersForWeek = async (
    departmentId: string,
    weekId: string
) => {
    const snapshotRpcClient = supabase as unknown as AttendanceRosterSnapshotRpcClient;
    const snapshotMembersClient = supabase as unknown as AttendanceRosterSnapshotMembersClient;
    const snapshotId = await ensureAttendanceRosterSnapshot(snapshotRpcClient, departmentId, weekId);
    const snapshotMembers = await fetchAttendanceRosterSnapshotMembers(snapshotMembersClient, snapshotId);

    const { data: departmentGroups, error: departmentGroupsError } = await supabase
        .from('groups')
        .select('id')
        .eq('department_id', departmentId);

    if (departmentGroupsError) {
        throw buildQueryError('attendance department groups query failed', departmentGroupsError);
    }

    const departmentGroupIds = ((departmentGroups || []) as { id: string }[]).map((group) => group.id);
    if (departmentGroupIds.length === 0) {
        return {
            snapshotId,
            snapshotMembers,
            snapshotMembersWithAttendance: snapshotMembers,
            attendanceRows: [],
        };
    }

    const { data: attendance, error } = await supabase
        .from('attendance')
        .select('*')
        .eq('week_id', weekId)
        .in('group_id', departmentGroupIds);

    if (error) throw buildQueryError('attendance rows query failed', error);

    return {
        snapshotId,
        snapshotMembers,
        snapshotMembersWithAttendance: applyAttendanceRowsToSnapshotMembers(snapshotMembers, (attendance || []) as AttendanceRow[]),
        attendanceRows: (attendance || []) as AttendanceRow[],
    };
};

export default function AttendancePage() {
    const [loading, setLoading] = useState(true);
    const [profile, setProfile] = useState<ProfileRow | null>(null);

    // Selection States
    const [churches, setChurches] = useState<ChurchRow[]>([]);
    const [selectedChurchId, setSelectedChurchId] = useState<string>('');
    const [departments, setDepartments] = useState<DepartmentRow[]>([]);
    const [selectedDeptId, setSelectedDeptId] = useState<string>('');
    const [weeks, setWeeks] = useState<WeekRow[]>([]);
    const [selectedWeekId, setSelectedWeekId] = useState<string>('');

    // Data States
    const [attendanceData, setAttendanceData] = useState<AttendanceDashboardItem[]>([]);
    const [groupStats, setGroupStats] = useState<GroupStat[]>([]);
    const [selectedWeekMetrics, setSelectedWeekMetrics] = useState<SnapshotAttendanceMetrics | null>(null);
    const [selectedAttendanceSeason, setSelectedAttendanceSeason] = useState<AttendanceSeasonContext | null>(null);
    const [targetExplanation, setTargetExplanation] = useState<string[]>([]);
    const [snapshotEditLoadingId, setSnapshotEditLoadingId] = useState<string | null>(null);
    const [ignoredSubmissionConflictKeys, setIgnoredSubmissionConflictKeys] = useState<Set<string>>(new Set());
    const [selectedWeekNoMeetingReason, setSelectedWeekNoMeetingReason] = useState<string | null>(null);
    const [selectedWeekHasSubmittedAttendance, setSelectedWeekHasSubmittedAttendance] = useState(false);
    const [unlinkedAttendanceGroups, setUnlinkedAttendanceGroups] = useState<UnlinkedAttendanceGroupWarning[]>([]);
    const [isNoMeetingMutationLoading, setIsNoMeetingMutationLoading] = useState(false);
    const [attendanceView, setAttendanceView] = useState<'weekly' | 'insights'>('weekly');

    // Stats View States
    const [statsPeriod, setStatsPeriod] = useState<'quarter' | 'year'>('year');
    const [allInsightReports, setAllInsightReports] = useState<InsightPersonReport[]>([]);
    const [hallOfFame, setHallOfFame] = useState<InsightPersonReport[]>([]);
    const [careList, setCareList] = useState<InsightPersonReport[]>([]);

    const [selectedYear, setSelectedYear] = useState<number>(new Date().getFullYear());
    const [selectedMonth, setSelectedMonth] = useState<number>(new Date().getMonth() + 1);
    const [weeklyTrendData, setWeeklyTrendData] = useState<WeeklyTrendDatum[]>([]);
    const [isTrendLoading, setIsTrendLoading] = useState(false);
    const [attendanceSnapshotVersion, setAttendanceSnapshotVersion] = useState(0);

    // Insight Report Specific States (Independent)
    const [insightYear, setInsightYear] = useState<number>(new Date().getFullYear());
    const [insightQuarter, setInsightQuarter] = useState<number>(Math.floor(new Date().getMonth() / 3) + 1);
    const [groupRankings, setGroupRankings] = useState<InsightGroupRanking[]>([]);
    const [submissionRiskGroups, setSubmissionRiskGroups] = useState<InsightSubmissionRiskGroup[]>([]);

    // Hall of Fame & Care List Filter Settings
    const [hallOfFameTarget] = useState<'rate' | 'count'>('rate');
    const [hallOfFameValue, setHallOfFameValue] = useState<number>(80);
    const [careTarget] = useState<'rate' | 'consecutive'>('consecutive');
    const [careValue] = useState<number>(3); // 3 weeks or 30%

    // Detail View Toggle
    const [isDetailExpanded, setIsDetailExpanded] = useState(false);

    // Export States
    const [isExportModalOpen, setIsExportModalOpen] = useState(false);
    const [startYear, setStartYear] = useState(new Date().getFullYear());
    const [startMonth, setStartMonth] = useState(1);
    const [endYear, setEndYear] = useState(new Date().getFullYear());
    const [endMonth, setEndMonth] = useState(new Date().getMonth() + 1);
    const [isExportLoading, setIsExportLoading] = useState(false);
    const [isSubmissionRiskExportModalOpen, setIsSubmissionRiskExportModalOpen] = useState(false);
    const [submissionRiskStartYear, setSubmissionRiskStartYear] = useState(new Date().getFullYear());
    const [submissionRiskStartMonth, setSubmissionRiskStartMonth] = useState(1);
    const [submissionRiskEndYear, setSubmissionRiskEndYear] = useState(new Date().getFullYear());
    const [submissionRiskEndMonth, setSubmissionRiskEndMonth] = useState(new Date().getMonth() + 1);
    const [isSubmissionRiskExportLoading, setIsSubmissionRiskExportLoading] = useState(false);
    const [isInsightsLoading, setIsInsightsLoading] = useState(false);
    const [currentSnapshotId, setCurrentSnapshotId] = useState<string | null>(null);
    const [attendanceGroups, setAttendanceGroups] = useState<AttendanceGroupRow[]>([]);
    const [isAddSnapshotMemberModalOpen, setIsAddSnapshotMemberModalOpen] = useState(false);
    const [addSnapshotGroupId, setAddSnapshotGroupId] = useState<string | null>(null);
    const [addSnapshotSearch, setAddSnapshotSearch] = useState('');
    const [addSnapshotCandidates, setAddSnapshotCandidates] = useState<SnapshotAddCandidate[]>([]);
    const latestTrendRequestKey = useRef('');
    const latestAttendanceRequestKey = useRef('');
    const latestInsightRequestKey = useRef('');
    const attendanceRosterCacheRef = useRef(new Map<string, AttendanceDirectoryMember[]>());
    const selectedWeekTargetPersonIdsRef = useRef<Set<string>>(new Set());
    const selectedWeekTargetPersonIdsByGroupRef = useRef<Map<string, Set<string>>>(new Map());
    const router = useRouter();

    const getCachedAttendanceRoster = async (departmentId: string, weekDate?: string | null) => {
        const cacheKey = weekDate ? `${departmentId}:${weekDate}` : departmentId;
        const cachedRoster = attendanceRosterCacheRef.current.get(cacheKey);
        if (cachedRoster) return cachedRoster;

        const seasonRoster = weekDate
            ? await fetchSeasonPlanRoster(departmentId, weekDate)
            : null;
        const roster = seasonRoster ?? await fetchAttendanceRoster(departmentId);
        attendanceRosterCacheRef.current.set(cacheKey, roster);
        return roster;
    };

    useEffect(() => {
        const checkUser = async () => {
            const { data: { session } } = await supabase.auth.getSession();
            if (!session) {
                router.push('/login');
                return;
            }

            const { data } = await supabase
                .from('profiles')
                .select('id, full_name, role, admin_status, is_master, church_id, department_id, churches(name)')
                .eq('id', session.user.id)
                .single();

            const isAuthorized = data && (data.is_master || (data.role === 'admin' && data.admin_status === 'approved'));

            if (!isAuthorized) {
                await supabase.auth.signOut();
                router.push('/login?error=unauthorized');
                return;
            }

            setProfile(data);

            // Master: Load Churches, Admin: Set Church and Load Departments
            if (data.is_master) {
                const { data: churchList } = await supabase.from('churches').select('*').order('name');
                setChurches(churchList || []);
                if (churchList && churchList.length > 0) {
                    setSelectedChurchId(churchList[0].id);
                }
            } else {
                setSelectedChurchId(data.church_id);
            }

            setLoading(false);
        };

        checkUser();
    }, [router]);

    useEffect(() => {
        setAttendanceData([]);
        setGroupStats([]);
        setSelectedWeekMetrics(null);
        setSelectedAttendanceSeason(null);
        setTargetExplanation([]);
        setSelectedWeekNoMeetingReason(null);
        setSelectedWeekHasSubmittedAttendance(false);
        setWeeklyTrendData([]);
        setCurrentSnapshotId(null);
        setAttendanceGroups([]);
        setIgnoredSubmissionConflictKeys(new Set());
        setAllInsightReports([]);
        setHallOfFame([]);
        setCareList([]);
        setGroupRankings([]);
        setSubmissionRiskGroups([]);
        setIsTrendLoading(false);
        setIsInsightsLoading(false);
        attendanceRosterCacheRef.current.clear();
        selectedWeekTargetPersonIdsRef.current = new Set();
        selectedWeekTargetPersonIdsByGroupRef.current = new Map();
        latestTrendRequestKey.current = '';
        latestAttendanceRequestKey.current = '';
        latestInsightRequestKey.current = '';
        if (selectedChurchId || selectedDeptId) {
            setSelectedWeekId('');
        }
    }, [selectedChurchId, selectedDeptId]);

    // Handle Church Change
    useEffect(() => {
        if (selectedChurchId) {
            const fetchData = async () => {
                // 1. Load Departments
                let deptQuery = supabase
                    .from('departments')
                    .select('*')
                    .eq('church_id', selectedChurchId)
                    .eq('is_active', true);

                if (profile?.department_id) {
                    deptQuery = deptQuery.eq('id', profile.department_id);
                }

                const { data: deptList } = await deptQuery.order('name');
                setDepartments(deptList || []);

                if (profile?.department_id) {
                    setSelectedDeptId(profile.department_id);
                } else if (deptList && deptList.length > 0) {
                    setSelectedDeptId(deptList[0].id);
                } else {
                    setSelectedDeptId('');
                }
            };
            fetchData();
        }
    }, [selectedChurchId]);

    // Handle Dept/Year/Month Change -> Update Weeks and Trend
    useEffect(() => {
        if (selectedChurchId && selectedDeptId) {
            const fetchTrendAndWeeks = async () => {
                const requestKey = [
                    selectedChurchId,
                    selectedDeptId,
                    selectedYear,
                    selectedMonth,
                    attendanceSnapshotVersion,
                ].join(':');
                latestTrendRequestKey.current = requestKey;
                setIsTrendLoading(true);
                try {
                    // 1. Fetch weeks for the selected year/month
                    const startOfMonth = `${selectedYear}-${selectedMonth.toString().padStart(2, '0')}-01`;
                    const lastDay = new Date(selectedYear, selectedMonth, 0).getDate();
                    const endOfMonth = `${selectedYear}-${selectedMonth.toString().padStart(2, '0')}-${lastDay.toString().padStart(2, '0')}`;

                    const { data: monthWeeksList, error: monthWeeksError } = await supabase
                        .from('weeks')
                        .select('*')
                        .eq('church_id', selectedChurchId)
                        .eq('is_active', true)
                        .gte('week_date', startOfMonth)
                        .lte('week_date', endOfMonth)
                        .order('week_date', { ascending: true });

                    if (monthWeeksError) throw buildQueryError('attendance month weeks query failed', monthWeeksError);

                    const monthWeeks = monthWeeksList || [];
                    if (latestTrendRequestKey.current !== requestKey) return;
                    setWeeks(monthWeeks);
                    if (monthWeeks.length > 0) {
                        setSelectedWeekId((currentWeekId) => (
                            currentWeekId && monthWeeks.some((week) => week.id === currentWeekId)
                                ? currentWeekId
                                : monthWeeks[monthWeeks.length - 1].id
                        ));
                    } else {
                        setSelectedWeekId('');
                    }

                    // 2. Fetch Weekly Trend (Last 5 weeks for the vertical chart)
                    const { data: trendWeeks, error: trendWeeksError } = await supabase
                        .from('weeks')
                        .select('id, week_date')
                        .eq('church_id', selectedChurchId)
                        .eq('is_active', true)
                        .gte('week_date', startOfMonth)
                        .lte('week_date', endOfMonth)
                        .order('week_date', { ascending: true });

                    if (trendWeeksError) throw buildQueryError('attendance trend weeks query failed', trendWeeksError);

                    const { data: monthNoMeetingDays, error: noMeetingDaysError } = await supabase
                        .from('no_meeting_days')
                        .select('week_date')
                        .eq('department_id', selectedDeptId)
                        .gte('week_date', startOfMonth)
                        .lte('week_date', endOfMonth);

                    if (noMeetingDaysError) throw buildQueryError('attendance no-meeting days query failed', noMeetingDaysError);

                    const monthNoMeetingDateSet = new Set<string>(
                        ((monthNoMeetingDays || []) as { week_date: string }[]).map((day) => day.week_date)
                    );

                    if (trendWeeks && trendWeeks.length > 0) {
                        const rosterMembersByWeekId = new Map<string, AttendanceRosterMember[]>();
                        for (const week of trendWeeks as WeekRow[]) {
                            rosterMembersByWeekId.set(
                                week.id,
                                toAttendanceRosterMembers(
                                    await getCachedAttendanceRoster(selectedDeptId, week.week_date)
                                )
                            );
                        }
                        const trendWeekIds = trendWeeks.map((week) => week.id);
                        const { data: trendGroups, error: trendGroupsError } = await supabase
                            .from('groups')
                            .select('id')
                            .eq('department_id', selectedDeptId);

                        if (trendGroupsError) throw buildQueryError('attendance trend groups query failed', trendGroupsError);

                        const trendGroupIds = ((trendGroups || []) as { id: string }[]).map((group) => group.id);
                        const attendanceRowsByWeekId = new Map<string, AttendanceRow[]>();

                        if (trendWeekIds.length > 0 && trendGroupIds.length > 0) {
                            const { data: trendAttendanceRows, error: trendAttendanceError } = await supabase
                                .from('attendance')
                                .select('week_id, directory_member_id, membership_id, person_id, status, group_id, recorded_group_id')
                                .in('week_id', trendWeekIds)
                                .in('group_id', trendGroupIds);

                            if (trendAttendanceError) throw buildQueryError('attendance trend rows query failed', trendAttendanceError);

                            ((trendAttendanceRows || []) as AttendanceRow[]).forEach((row) => {
                                if (!row.week_id) return;
                                const rows = attendanceRowsByWeekId.get(row.week_id) || [];
                                rows.push(row);
                                attendanceRowsByWeekId.set(row.week_id, rows);
                            });
                        }

                        const trendData = trendWeeks.map((w) => {
                            const isNoMeetingDay = monthNoMeetingDateSet.has(w.week_date);
                            const weekRosterMembers = rosterMembersByWeekId.get(w.id) || [];
                            const metrics = isNoMeetingDay
                                ? { totalPeople: 0, presentPeople: 0, absentPeople: 0, rate: null }
                                : calculateWeekAttendanceMetrics({
                                    weekDate: w.week_date,
                                    roster: weekRosterMembers,
                                    attendance: (attendanceRowsByWeekId.get(w.id) || [])
                                        .map((row) => {
                                            const identityKey = getAttendanceRosterIdentityKey(row, weekRosterMembers);
                                            return identityKey
                                                ? { directoryMemberId: identityKey, status: row.status }
                                                : null;
                                        })
                                        .filter((row): row is { directoryMemberId: string; status: string | null | undefined } => Boolean(row)),
                                    noMeetingDates: monthNoMeetingDateSet,
                                });

                            return {
                                id: w.id,
                                date: w.week_date.substring(5), // MM-DD
                                present: metrics.presentPeople,
                                total: metrics.totalPeople,
                                rate: metrics.rate,
                                isNoMeetingDay,
                                hasError: false,
                            };
                        });
                        if (latestTrendRequestKey.current !== requestKey) return;
                        setWeeklyTrendData(trendData);
                    } else {
                        if (latestTrendRequestKey.current !== requestKey) return;
                        setWeeklyTrendData([]);
                    }
                } catch (error) {
                    if (latestTrendRequestKey.current !== requestKey) return;
                    console.error('Attendance trend fetch error:', error);
                    setWeeklyTrendData([]);
                } finally {
                    if (latestTrendRequestKey.current === requestKey) {
                        setIsTrendLoading(false);
                    }
                }
            };
            fetchTrendAndWeeks();
        }
    }, [selectedChurchId, selectedDeptId, selectedYear, selectedMonth, attendanceSnapshotVersion]);

    const prevMonth = () => {
        if (selectedMonth === 1) {
            setSelectedYear(prev => prev - 1);
            setSelectedMonth(12);
        } else {
            setSelectedMonth(prev => prev - 1);
        }
    };

    const nextMonth = () => {
        const now = new Date();
        const nowYear = now.getFullYear();
        const nowMonth = now.getMonth() + 1;
        if (selectedYear === nowYear && selectedMonth === nowMonth) return;

        if (selectedMonth === 12) {
            setSelectedYear(prev => prev + 1);
            setSelectedMonth(1);
        } else {
            setSelectedMonth(prev => prev + 1);
        }
    };

    // Handle Week Change
    useEffect(() => {
        if (selectedWeekId) {
            fetchAttendance();
        } else {
            latestAttendanceRequestKey.current = '';
            setAttendanceData([]);
            setGroupStats([]);
            setSelectedWeekMetrics(null);
            setSelectedAttendanceSeason(null);
            setTargetExplanation([]);
            setCurrentSnapshotId(null);
            setAttendanceGroups([]);
            setUnlinkedAttendanceGroups([]);
            setSelectedWeekNoMeetingReason(null);
            setSelectedWeekHasSubmittedAttendance(false);
        }
    }, [selectedWeekId]);

    const markGroupWeekRecordSubmitted = async (
        groupId: string | null | undefined,
        kind: 'attendance' | 'prayer',
        source: 'admin_web' | 'manual' = 'admin_web'
    ) => {
        if (!groupId || !selectedChurchId || !selectedDeptId || !selectedWeekId) return;

        const submittedAt = new Date().toISOString();
        const payload = {
            church_id: selectedChurchId,
            department_id: selectedDeptId,
            week_id: selectedWeekId,
            group_id: groupId,
            ...(kind === 'attendance'
                ? {
                    attendance_submitted_at: submittedAt,
                    attendance_submitted_by: profile?.id || null,
                    attendance_source: source,
                    attendance_submission_kind: 'records',
                }
                : {
                    prayer_submitted_at: submittedAt,
                    prayer_submitted_by: profile?.id || null,
                    prayer_source: source,
                    prayer_submission_kind: 'records',
                }),
        };

        const { error } = await supabase
            .from('group_week_record_submissions')
            .upsert(payload, {
                onConflict: 'week_id,group_id',
            });

        if (error) {
            throw buildQueryError('group week record submission marker upsert failed', error);
        }
        if (kind === 'attendance') {
            setSelectedWeekHasSubmittedAttendance(true);
        }
    };

    const fetchAttendance = async () => {
        if (!selectedDeptId || !selectedWeekId) return;
        const requestKey = `${selectedDeptId}:${selectedWeekId}`;
        latestAttendanceRequestKey.current = requestKey;

        try {
            const selectedWeek = weeks.find((week) => week.id === selectedWeekId) as WeekRow | undefined;
            if (!selectedWeek) return;
            const seasonContext = await fetchAttendanceSeasonContext(selectedDeptId, selectedWeek.week_date);
            if (latestAttendanceRequestKey.current !== requestKey) return;
            setSelectedAttendanceSeason(seasonContext);

            // 1. Ensure explicit week+department roster snapshot.
            const {
                snapshotId,
                snapshotMembers,
                snapshotMembersWithAttendance,
                attendanceRows,
            } = await getSnapshotMembersForWeek(selectedDeptId, selectedWeekId);
            if (latestAttendanceRequestKey.current !== requestKey) return;
            setCurrentSnapshotId(snapshotId);

            const { data: selectedNoMeetingDays, error: selectedNoMeetingDaysError } = await supabase
                .from('no_meeting_days')
                .select('week_date, reason')
                .eq('department_id', selectedDeptId)
                .eq('week_date', selectedWeek.week_date);

            if (selectedNoMeetingDaysError) {
                throw buildQueryError('selected week no-meeting query failed', selectedNoMeetingDaysError);
            }
            if (latestAttendanceRequestKey.current !== requestKey) return;

            const selectedNoMeetingDateSet = new Set<string>(
                ((selectedNoMeetingDays || []) as { week_date: string }[]).map((day) => day.week_date)
            );
            const selectedNoMeetingDay = ((selectedNoMeetingDays || []) as { week_date: string; reason?: string | null }[])[0];

            const isNoMeetingDay = selectedNoMeetingDateSet.has(selectedWeek.week_date);
            const linkedAttendanceRows = attendanceRows.filter(isLinkedAttendanceRow);
            const { data: selectedWeekSubmissionRows, error: selectedWeekSubmissionRowsError } = await supabase
                .from('group_week_record_submissions')
                .select('id')
                .eq('department_id', selectedDeptId)
                .eq('week_id', selectedWeekId)
                .not('attendance_submitted_at', 'is', null)
                .limit(1);
            if (selectedWeekSubmissionRowsError) {
                throw buildQueryError('selected week attendance submission marker query failed', selectedWeekSubmissionRowsError);
            }
            if (latestAttendanceRequestKey.current !== requestKey) return;

            setSelectedWeekNoMeetingReason(isNoMeetingDay ? selectedNoMeetingDay?.reason || '' : null);
            setSelectedWeekHasSubmittedAttendance((selectedWeekSubmissionRows || []).length > 0);
            const rosterForAttendance = await getCachedAttendanceRoster(selectedDeptId, selectedWeek.week_date);
            if (latestAttendanceRequestKey.current !== requestKey) return;
            const rosterMembers = toAttendanceRosterMembers(rosterForAttendance);
            const linkedAttendanceRecords = linkedAttendanceRows
                .map((row) => {
                    const identityKey = getAttendanceRosterIdentityKey(row, rosterMembers);
                    return identityKey
                        ? { directoryMemberId: identityKey, status: row.status }
                        : null;
                })
                .filter((row): row is { directoryMemberId: string; status: string | null | undefined } => Boolean(row));
            const rawSnapshotMemberById = new Map(
                snapshotMembers.map((member) => [member.id, member])
            );
            const submittedAttendanceByIdentity = new Map(
                linkedAttendanceRows
                    .map((row) => {
                        const identityKey = getAttendanceIdentityKey(row);
                        return identityKey
                            ? [identityKey, normalizeSubmittedAttendanceStatus(row.status)] as const
                            : null;
                    })
                    .filter((entry): entry is readonly [string, SnapshotAttendanceStatus | null] => Boolean(entry))
            );
            const submittedAttendanceByPersonGroup = new Map(
                linkedAttendanceRows
                    .map((row) => {
                        const groupId = getRecordGroupId(row);
                        return row.person_id && groupId
                            ? [getAttendancePersonGroupKey(groupId, row.person_id), normalizeSubmittedAttendanceStatus(row.status)] as const
                            : null;
                    })
                    .filter((entry): entry is readonly [string, SnapshotAttendanceStatus | null] => Boolean(entry))
            );
            const metrics = calculateWeekAttendanceMetrics({
                weekDate: selectedWeek.week_date,
                roster: rosterMembers,
                attendance: linkedAttendanceRecords,
                noMeetingDates: selectedNoMeetingDateSet,
            });
            setSelectedWeekMetrics(metrics);
            const selectedTargetDetails = getWeekAttendanceTargetDetails({
                weekDate: selectedWeek.week_date,
                roster: rosterMembers,
                attendance: linkedAttendanceRecords,
                noMeetingDates: selectedNoMeetingDateSet,
            });
            const selectedTargetPersonIds = selectedTargetDetails.targetPersonIds;
            const activeRosterForSelectedWeek = getActiveRosterForWeek(rosterMembers, selectedWeek.week_date);
            const activeTargetGroupPersonKeysById = new Set(
                activeRosterForSelectedWeek
                    .filter((member) => member.groupId)
                    .map((member) => `${member.groupId}::${member.personId}`)
            );
            const activeTargetGroupPersonKeysByName = new Set(
                activeRosterForSelectedWeek
                    .filter((member) => member.groupName)
                    .map((member) => `${member.groupName}::${member.personId}`)
            );
            const targetPersonIdsByGroupName = new Map<string, Set<string>>();
            activeRosterForSelectedWeek.forEach((member) => {
                const groupName = member.groupName || '미편성';
                const personIds = targetPersonIdsByGroupName.get(groupName) || new Set<string>();
                personIds.add(member.personId);
                targetPersonIdsByGroupName.set(groupName, personIds);
            });
            selectedWeekTargetPersonIdsRef.current = new Set(selectedTargetPersonIds);
            selectedWeekTargetPersonIdsByGroupRef.current = targetPersonIdsByGroupName;
            const explanation: string[] = buildAttendanceTargetExplanation(metrics);

            const previousWeek = [...weeks]
                .filter((week) => week.week_date < selectedWeek.week_date)
                .sort((a, b) => b.week_date.localeCompare(a.week_date))[0] as WeekRow | undefined;

            if (previousWeek) {
                const previousRosterMembers = toAttendanceRosterMembers(
                    await getCachedAttendanceRoster(selectedDeptId, previousWeek.week_date)
                );
                if (latestAttendanceRequestKey.current !== requestKey) return;
                const previousTargetPersonIds = getWeekAttendanceTargetDetails({
                    weekDate: previousWeek.week_date,
                    roster: previousRosterMembers,
                    attendance: [],
                }).targetPersonIds;

                const addedPeople = new Set(
                    Array.from(selectedTargetPersonIds)
                        .filter((personId) => !previousTargetPersonIds.has(personId))
                );
                const removedPeople = new Set(
                    Array.from(previousTargetPersonIds)
                        .filter((personId) => !selectedTargetPersonIds.has(personId))
                );

                if (addedPeople.size > 0) {
                    explanation.push(`전주 대비 추가 ${addedPeople.size}명: ${formatRosterMemberNames(rosterMembers, addedPeople)}`);
                }
                if (removedPeople.size > 0) {
                    explanation.push(`전주 대비 제외 ${removedPeople.size}명: ${formatRosterMemberNames(previousRosterMembers, removedPeople)}`);
                }
            }
            setTargetExplanation(explanation);

            // 3. Merge & Reconstruct Data
            // 선택 주차에 운영 중이었거나 실제 기록/snapshot이 있는 조만 표시한다.
            const { data: deptGroups, error: deptGroupsError } = await supabase
                .from('groups')
                .select('id, name, created_at, active_from, ended_at, is_active')
                .eq('department_id', selectedDeptId)
                .order('created_at', { ascending: true })
                .order('name', { ascending: true });
            if (deptGroupsError) throw buildQueryError('attendance week groups query failed', deptGroupsError);
            if (latestAttendanceRequestKey.current !== requestKey) return;

            const snapshotMembersWithGroupEvidence = snapshotMembersWithAttendance
                .filter(hasMeaningfulSnapshotEvidence);
            const snapshotGroupIds = new Set(
                snapshotMembersWithGroupEvidence
                    .map((member) => member.groupId)
                    .filter((groupId): groupId is string => Boolean(groupId))
            );
            const snapshotGroupNames = new Set(
                snapshotMembersWithGroupEvidence
                    .map((member) => member.groupName)
                    .filter((groupName): groupName is string => Boolean(groupName && groupName !== '조 없음'))
            );
            const submittedGroupIds = new Set(
                linkedAttendanceRows
                    .map((row) => row.group_id)
                    .filter((groupId): groupId is string => Boolean(groupId))
            );
            const unlinkedAttendanceCountByGroupId = new Map<string, number>();
            attendanceRows
                .filter((row) => !row.person_id && !row.directory_member_id && !row.membership_id)
                .forEach((row) => {
                    const groupId = row.group_id || row.recorded_group_id;
                    if (!groupId) return;
                    unlinkedAttendanceCountByGroupId.set(
                        groupId,
                        (unlinkedAttendanceCountByGroupId.get(groupId) || 0) + 1
                    );
                });

            const departmentGroupRows = await applySeasonGroupPeriodsForWeek(
                selectedDeptId,
                selectedWeek.week_date,
                (deptGroups || []) as AttendanceGroupRow[]
            );
            const groupActiveById = new Map(
                departmentGroupRows.map((group) => [group.id, isGroupActiveOnWeek(group, selectedWeek.week_date)])
            );
            const groupActiveByName = new Map(
                departmentGroupRows.map((group) => [group.name, isGroupActiveOnWeek(group, selectedWeek.week_date)])
            );
            const selectedWeekGroupNameSources = [
                ...activeRosterForSelectedWeek.map((member) => ({
                    groupId: member.groupId,
                    groupName: member.groupName,
                })),
                ...snapshotMembersWithAttendance.map((member) => ({
                    groupId: member.groupId,
                    groupName: member.groupName,
                })),
            ];
            const orderedGroups = applyAttendanceWeekGroupDisplayNames(
                departmentGroupRows
                    .filter((group) => (
                        isGroupActiveOnWeek(group, selectedWeek.week_date) ||
                        snapshotGroupIds.has(group.id) ||
                        snapshotGroupNames.has(group.name) ||
                        submittedGroupIds.has(group.id)
                    )),
                selectedWeekGroupNameSources
            );
            const groupOrder = new Map(orderedGroups.map((group, index) => [group.name, index]));
            setAttendanceGroups(orderedGroups);
            setUnlinkedAttendanceGroups(
                orderedGroups
                    .map((group) => ({
                        groupName: group.name,
                        count: unlinkedAttendanceCountByGroupId.get(group.id) || 0,
                    }))
                    .filter((warning) => warning.count > 0)
            );

            const familySortByPersonId = new Map(
                rosterForAttendance
                    .filter((member) => member.person_id)
                    .map((member) => [
                        String(member.person_id),
                        {
                            spouseName: member.spouse_name || null,
                            familyName: member.family_name || null,
                        },
                    ])
            );
            const selectedDepartmentName = departments.find(d => d.id === selectedDeptId)?.name || '부서 없음';
            const getGroupPersonKey = (groupId: string | null | undefined, groupName: string | null | undefined, personId: string | null | undefined) => (
                `${groupId || groupName || '미편성'}::${personId || 'unknown'}`
            );
            const snapshotMemberByGroupPerson = new Map(
                snapshotMembersWithAttendance.map((member) => [
                    getGroupPersonKey(member.groupId, member.groupName, member.personId),
                    member,
                ])
            );
            const attendanceStatusByDirectoryGroup = new Map<string, SnapshotAttendanceStatus>();
            const attendanceStatusByPersonGroup = new Map<string, SnapshotAttendanceStatus>();
            const submittedStatusByDirectoryGroup = new Map<string, SnapshotAttendanceStatus>();
            linkedAttendanceRows.forEach((row) => {
                const identityKey = getAttendanceIdentityKey(row);
                const groupId = row.recorded_group_id || row.group_id || null;
                const status = normalizeSubmittedAttendanceStatus(row.status);
                if (!status) return;
                if (identityKey) {
                    const key = `${identityKey}::${groupId || '미편성'}`;
                    attendanceStatusByDirectoryGroup.set(key, status);
                    submittedStatusByDirectoryGroup.set(key, status);
                }
                if (row.person_id) {
                    const personGroupKey = getAttendancePersonGroupKey(groupId, row.person_id);
                    attendanceStatusByPersonGroup.set(personGroupKey, status);
                }
            });
            const getSubmittedStatusForSnapshotMember = (
                member: AttendanceRosterSnapshotMember
            ) => (
                (member.legacyMemberDirectoryId
                    ? submittedAttendanceByIdentity.get(member.legacyMemberDirectoryId) || null
                    : null)
                || submittedAttendanceByPersonGroup.get(
                    getAttendancePersonGroupKey(member.groupId, member.personId)
                )
                || null
            );

            const finalMerged = sortAttendanceItemsForDisplay(
                [
                    ...activeRosterForSelectedWeek.map((member) => {
                        const snapshotMember = snapshotMemberByGroupPerson.get(
                            getGroupPersonKey(member.groupId, member.groupName, member.personId)
                        );
                        const groupKey = `${member.directoryMemberId}::${member.groupId || '미편성'}`;
                        const submittedStatus = submittedStatusByDirectoryGroup.get(groupKey)
                            || attendanceStatusByPersonGroup.get(getAttendancePersonGroupKey(member.groupId, member.personId))
                            || (snapshotMember ? getSubmittedStatusForSnapshotMember(snapshotMember) : null);
                        const rawSnapshotStatus = snapshotMember
                            ? rawSnapshotMemberById.get(snapshotMember.id)?.attendanceStatus || 'unknown'
                            : 'unknown';
                        const status = attendanceStatusByDirectoryGroup.get(groupKey)
                            || attendanceStatusByPersonGroup.get(getAttendancePersonGroupKey(member.groupId, member.personId))
                            || 'absent';
                        const isSubmittedConflictResolved = snapshotMember?.reason === SUBMISSION_CONFLICT_KEEP_ADMIN_REASON;
                        const hasAdminDecision = hasAdminSnapshotDecision(snapshotMember);
                        const hasSubmissionConflict = Boolean(
                            snapshotMember &&
                            !isSubmittedConflictResolved &&
                            hasAdminDecision &&
                            submittedStatus &&
                            rawSnapshotStatus !== 'unknown' &&
                            rawSnapshotStatus !== submittedStatus
                        );
                        // Keep the selected week's snapshot label when a
                        // live canonical person row has since changed. The
                        // roster still supplies identity and period scope;
                        // snapshot history supplies the historical display.
                        const displayName = snapshotMember?.displayName || member.fullName || '이름 없음';
                        const displayGroupName = snapshotMember?.groupName || member.groupName || '미편성';
                        const displayRole = snapshotMember?.role || member.role || 'member';

                        return {
                            id: member.directoryMemberId,
                            snapshotMemberId: snapshotMember?.id || null,
                            personId: member.personId,
                            legacyMemberDirectoryId: getRosterLegacyMemberDirectoryId(member),
                            membershipId: getRosterMembershipId(member),
                            groupId: member.groupId || null,
                            name: displayName,
                            department: selectedDepartmentName,
                            group: displayGroupName,
                            role: displayRole,
                            status,
                            updatedAt: null,
                            spouseName: member.spouseName || null,
                            familyName: member.familyName || null,
                            included: snapshotMember?.included !== false,
                            submittedStatus,
                            hasSubmissionConflict,
                            reason: snapshotMember?.reason || null,
                            isTargetMember: true,
                            isOutOfPeriodRecord: false,
                        } satisfies AttendanceDashboardItem;
                    }),
                    ...snapshotMembersWithAttendance
                    .filter((member) => (
                        (
                            member.included ||
                            Boolean(getSubmittedStatusForSnapshotMember(member))
                        ) && (
                            !member.groupId ||
                            groupActiveById.get(member.groupId) ||
                            (member.groupName ? groupActiveByName.get(member.groupName) : false) ||
                            hasMeaningfulSnapshotEvidence(member)
                        )
                    ))
                    .filter((member) => !activeTargetGroupPersonKeysById.has(`${member.groupId}::${member.personId}`))
                    .filter((member) => !(member.groupName && activeTargetGroupPersonKeysByName.has(`${member.groupName}::${member.personId}`)))
                    .map((member) => {
                        const familySort = familySortByPersonId.get(member.personId);
                        const submittedStatus = getSubmittedStatusForSnapshotMember(member);
                        const rawSnapshotStatus = rawSnapshotMemberById.get(member.id)?.attendanceStatus || 'unknown';
                        const isExcludedButSubmitted = member.included === false && Boolean(submittedStatus);
                        const isSubmittedConflictResolved = member.reason === SUBMISSION_CONFLICT_KEEP_ADMIN_REASON;
                        const hasAdminDecision = hasAdminSnapshotDecision(member);
                        const hasSubmissionConflict = Boolean(
                            !isSubmittedConflictResolved &&
                            (
                                isExcludedButSubmitted ||
                                (
                                    hasAdminDecision &&
                                    submittedStatus &&
                                    rawSnapshotStatus !== 'unknown' &&
                                    rawSnapshotStatus !== submittedStatus
                                )
                            )
                        );
                        const isTargetMember = Boolean(
                            member.included !== false &&
                            member.personId &&
                            (
                                (member.groupId && activeTargetGroupPersonKeysById.has(`${member.groupId}::${member.personId}`)) ||
                                (member.groupName && activeTargetGroupPersonKeysByName.has(`${member.groupName}::${member.personId}`)) ||
                                (!member.groupId && !member.groupName && selectedTargetPersonIds.has(member.personId))
                            )
                        );
                        const isOutOfPeriodRecord = Boolean(
                            !isTargetMember &&
                            member.attendanceStatus !== 'unknown' &&
                            hasMeaningfulSnapshotEvidence(member)
                        );

                        return {
                            id: member.legacyMemberDirectoryId || member.id,
                            snapshotMemberId: member.id,
                            personId: member.personId,
                            groupId: member.groupId || null,
                            name: member.displayName || '이름 없음',
                            department: selectedDepartmentName,
                            group: member.groupName || '미편성',
                            role: member.role || 'member',
                            status: member.attendanceStatus === 'unknown' ? 'absent' : member.attendanceStatus,
                            updatedAt: null,
                            spouseName: familySort?.spouseName || null,
                            familyName: familySort?.familyName || null,
                            included: member.included,
                            submittedStatus,
                            hasSubmissionConflict,
                            reason: member.reason,
                            isTargetMember,
                            isOutOfPeriodRecord,
                        };
                    }),
                ],
                groupOrder
            );
            setAttendanceData(finalMerged);
            updateLocalAttendanceSummary(finalMerged, isNoMeetingDay, orderedGroups);

        } catch (err) {
            if (latestAttendanceRequestKey.current !== requestKey) return;
            console.error('Attendance Fetch Error:', err);
        }
    };

    const updateLocalAttendanceSummary = (
        items: AttendanceDashboardItem[],
        isNoMeetingOverride = selectedWeekNoMeetingReason !== null,
        groupsForSummary = attendanceGroups
    ) => {
        if (isNoMeetingOverride) {
            setSelectedWeekMetrics({
                totalPeople: 0,
                presentPeople: 0,
                absentPeople: 0,
                rate: null,
            });
        } else {
            const targetPersonIds = selectedWeekTargetPersonIdsRef.current;
            const presentPersonIds = new Set<string>();
            items.forEach((item) => {
                if (!item.personId || item.included === false || !item.isTargetMember) return;
                if (item.status === 'present' || item.status === 'late') {
                    presentPersonIds.add(item.personId);
                }
            });
            const totalPeople = targetPersonIds.size;
            const presentPeople = Array.from(presentPersonIds)
                .filter((personId) => targetPersonIds.has(personId))
                .length;
            setSelectedWeekMetrics({
                totalPeople,
                presentPeople,
                absentPeople: Math.max(totalPeople - presentPeople, 0),
                rate: totalPeople > 0 ? Math.round((presentPeople / totalPeople) * 100) : null,
            });
        }

        const groupOrder = new Map(groupsForSummary.map((group, index) => [group.name, index]));
        const groupsMap = new Map<string, GroupStat>();
        const targetPersonIdsByGroup = new Map(
            Array.from(selectedWeekTargetPersonIdsByGroupRef.current.entries())
                .map(([groupName, personIds]) => [groupName, new Set(personIds)] as const)
        );
        groupsForSummary.forEach((group) => {
            groupsMap.set(group.name, {
                name: group.name,
                total: targetPersonIdsByGroup.get(group.name)?.size || 0,
                present: 0,
                outOfPeriodPresent: 0,
                outOfPeriodTotal: 0,
            });
        });
        targetPersonIdsByGroup.forEach((personIds, groupName) => {
            if (!groupsMap.has(groupName)) {
                groupsMap.set(groupName, {
                    name: groupName,
                    total: personIds.size,
                    present: 0,
                    outOfPeriodPresent: 0,
                    outOfPeriodTotal: 0,
                });
            }
        });
        const countedTargetPresentKeys = new Set<string>();
        items.forEach((item) => {
            if (!groupsMap.has(item.group)) {
                return;
            }
            const group = groupsMap.get(item.group);
            if (!group || item.included === false) return;
            if (item.isOutOfPeriodRecord) {
                group.outOfPeriodTotal = (group.outOfPeriodTotal || 0) + 1;
                if (item.status === 'present' || item.status === 'late') {
                    group.outOfPeriodPresent = (group.outOfPeriodPresent || 0) + 1;
                }
                return;
            }
            if (!item.isTargetMember) return;
            if (item.personId) {
                const targetPersonIdsForGroup = targetPersonIdsByGroup.get(item.group) || new Set<string>();
                if (!targetPersonIdsForGroup.has(item.personId)) {
                    targetPersonIdsForGroup.add(item.personId);
                    targetPersonIdsByGroup.set(item.group, targetPersonIdsForGroup);
                    group.total += 1;
                }
            } else {
                group.total += 1;
            }
            if (item.status === 'present' || item.status === 'late') {
                const presentKey = `${item.group}::${item.personId || item.id}`;
                if (countedTargetPresentKeys.has(presentKey)) return;
                countedTargetPresentKeys.add(presentKey);
                group.present += 1;
            }
        });

        setGroupStats(Array.from(groupsMap.values()).sort((a, b) => {
            const aOrder = groupOrder.get(a.name) ?? 9999;
            const bOrder = groupOrder.get(b.name) ?? 9999;
            if (aOrder !== bOrder) return aOrder - bOrder;
            return a.name.localeCompare(b.name);
        }));
    };

    const updateSnapshotMemberStatus = async (
        snapshotMemberId: string,
        status: SnapshotAttendanceStatus,
        groupId?: string | null
    ) => {
        try {
            setSnapshotEditLoadingId(snapshotMemberId);
            await setSnapshotMemberStatus(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                snapshotMemberId,
                status,
                'admin attendance dashboard edit'
            );
            await markGroupWeekRecordSubmitted(groupId, 'attendance');
            const nextAttendanceData = attendanceData.map((item) => (
                item.snapshotMemberId === snapshotMemberId
                    ? {
                        ...item,
                        status,
                        hasSubmissionConflict: item.submittedStatus
                            ? item.submittedStatus !== status
                            : item.hasSubmissionConflict,
                    }
                    : item
            ));
            setAttendanceData(nextAttendanceData);
            updateLocalAttendanceSummary(nextAttendanceData);
            setAttendanceSnapshotVersion((value) => value + 1);
        } catch (err) {
            console.error('Snapshot status update error:', err);
            await dialog.alert(err instanceof Error ? err.message : '출석 상태 수정 중 오류가 발생했습니다.');
            await fetchAttendance();
        } finally {
            setSnapshotEditLoadingId(null);
        }
    };

    const excludeSnapshotMember = async (snapshotMemberId: string, name: string) => {
        if (!(await dialog.confirm(`${name} 성도를 이 주차 출석 대상에서 제외할까요? 성도 명부에서는 삭제되지 않습니다.`, { destructive: true }))) {
            return;
        }

        try {
            setSnapshotEditLoadingId(snapshotMemberId);
            await setSnapshotMemberIncluded(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                snapshotMemberId,
                false,
                'admin attendance dashboard exclude'
            );
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
        } catch (err) {
            console.error('Snapshot exclude error:', err);
            await dialog.alert(err instanceof Error ? err.message : '출석 대상 제외 중 오류가 발생했습니다.');
        } finally {
            setSnapshotEditLoadingId(null);
        }
    };

    const restoreSnapshotMemberWithSubmittedStatus = async (member: AttendanceDashboardItem) => {
        if (!member.snapshotMemberId || !member.submittedStatus) return;

        try {
            setSnapshotEditLoadingId(member.snapshotMemberId);
            await setSnapshotMemberIncluded(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                member.snapshotMemberId,
                true,
                'admin attendance dashboard restore submitted member'
            );
            await setSnapshotMemberStatus(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                member.snapshotMemberId,
                member.submittedStatus,
                'admin attendance dashboard apply submitted status'
            );
            await markGroupWeekRecordSubmitted(member.groupId, 'attendance');
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
        } catch (err) {
            console.error('Snapshot restore submitted member error:', err);
            await dialog.alert(err instanceof Error ? err.message : '조장 제출값 적용 중 오류가 발생했습니다.');
        } finally {
            setSnapshotEditLoadingId(null);
        }
    };

    const applySubmittedStatusesForGroup = async (
        groupName: string,
        members: AttendanceDashboardItem[]
    ) => {
        const targets = members.filter((member) => member.snapshotMemberId && member.submittedStatus);
        if (targets.length === 0) return;
        if (!(await dialog.confirm(`${groupName} 조의 조장 제출 출석부를 관리자 확정값으로 적용할까요?`))) return;

        const loadingKey = `group-submission:${groupName}`;
        try {
            setSnapshotEditLoadingId(loadingKey);
            for (const member of targets) {
                if (!member.snapshotMemberId || !member.submittedStatus) continue;

                if (member.included === false) {
                    await setSnapshotMemberIncluded(
                        supabase as unknown as AttendanceRosterSnapshotRpcClient,
                        member.snapshotMemberId,
                        true,
                        'admin attendance dashboard restore group submitted member'
                    );
                }

                await setSnapshotMemberStatus(
                    supabase as unknown as AttendanceRosterSnapshotRpcClient,
                    member.snapshotMemberId,
                    member.submittedStatus,
                    'admin attendance dashboard apply group submitted status'
                );
            }
            for (const groupId of new Set(targets.map((member) => member.groupId).filter(Boolean))) {
                await markGroupWeekRecordSubmitted(groupId, 'attendance');
            }
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
        } catch (err) {
            console.error('Apply group submitted statuses error:', err);
            await dialog.alert(err instanceof Error ? err.message : '조장 제출 출석부 적용 중 오류가 발생했습니다.');
        } finally {
            setSnapshotEditLoadingId(null);
        }
    };

    const mergeSubmittedStatusesForGroup = async (
        groupName: string,
        members: AttendanceDashboardItem[]
    ) => {
        const excludedSubmittedTargets = members
            .filter((member) => member.included === false)
            .filter((member) => member.snapshotMemberId && member.submittedStatus);
        const keepAdminTargets = members
            .filter((member) => member.included !== false)
            .filter((member) => member.hasSubmissionConflict && member.snapshotMemberId);
        if (excludedSubmittedTargets.length === 0 && keepAdminTargets.length === 0) {
            await dialog.alert('병합할 조장 제출 변경사항이 없습니다.');
            return;
        }
        if (!(await dialog.confirm(`${groupName} 조에서 조장이 제출한 새 인원은 추가하고, 기존 관리자 수정값은 유지할까요?`))) return;

        const loadingKey = `group-submission:${groupName}`;
        try {
            setSnapshotEditLoadingId(loadingKey);
            for (const member of excludedSubmittedTargets) {
                if (!member.snapshotMemberId || !member.submittedStatus) continue;
                await setSnapshotMemberIncluded(
                    supabase as unknown as AttendanceRosterSnapshotRpcClient,
                    member.snapshotMemberId,
                    true,
                    'admin attendance dashboard merge submitted member'
                );
                await setSnapshotMemberStatus(
                    supabase as unknown as AttendanceRosterSnapshotRpcClient,
                    member.snapshotMemberId,
                    member.submittedStatus,
                    'admin attendance dashboard merge submitted status'
                );
            }
            for (const member of keepAdminTargets) {
                if (!member.snapshotMemberId) continue;
                await setSnapshotMemberStatus(
                    supabase as unknown as AttendanceRosterSnapshotRpcClient,
                    member.snapshotMemberId,
                    (member.status as SnapshotAttendanceStatus) || 'absent',
                    SUBMISSION_CONFLICT_KEEP_ADMIN_REASON
                );
            }
            for (const groupId of new Set([...excludedSubmittedTargets, ...keepAdminTargets].map((member) => member.groupId).filter(Boolean))) {
                await markGroupWeekRecordSubmitted(groupId, 'attendance');
            }
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
        } catch (err) {
            console.error('Merge group submitted statuses error:', err);
            await dialog.alert(err instanceof Error ? err.message : '조장 제출 출석부 병합 중 오류가 발생했습니다.');
        } finally {
            setSnapshotEditLoadingId(null);
        }
    };

    const getSubmissionConflictKey = (groupName: string) => `${selectedWeekId}:${groupName}`;

    const keepAdminAttendanceForGroup = async (groupName: string) => {
        const targets = attendanceData
            .filter((member) => member.group === groupName)
            .filter((member) => member.hasSubmissionConflict)
            .filter((member) => member.snapshotMemberId);

        if (targets.length === 0) return;
        if (!(await dialog.confirm(`${groupName} 조는 현재 관리자 화면을 확정하고 조장 제출본을 무시할까요?`))) return;

        const loadingKey = `group-submission:${groupName}`;
        const persistKeepAdminChoice = async () => {
            try {
                setSnapshotEditLoadingId(loadingKey);
                for (const member of targets) {
                    if (!member.snapshotMemberId) continue;

                    if (member.included === false) {
                        await setSnapshotMemberIncluded(
                            supabase as unknown as AttendanceRosterSnapshotRpcClient,
                            member.snapshotMemberId,
                            false,
                            SUBMISSION_CONFLICT_KEEP_ADMIN_REASON
                        );
                    } else {
                        await setSnapshotMemberStatus(
                            supabase as unknown as AttendanceRosterSnapshotRpcClient,
                            member.snapshotMemberId,
                            (member.status as SnapshotAttendanceStatus) || 'absent',
                            SUBMISSION_CONFLICT_KEEP_ADMIN_REASON
                        );
                    }
                }
                for (const groupId of new Set(targets.map((member) => member.groupId).filter(Boolean))) {
                    await markGroupWeekRecordSubmitted(groupId, 'attendance');
                }
                setIgnoredSubmissionConflictKeys((previous) => {
                    const next = new Set(previous);
                    next.add(getSubmissionConflictKey(groupName));
                    return next;
                });
                setAttendanceSnapshotVersion((value) => value + 1);
                await fetchAttendance();
            } catch (err) {
                console.error('Keep admin attendance conflict resolution error:', err);
                await dialog.alert(err instanceof Error ? err.message : '관리자 화면 유지 처리 중 오류가 발생했습니다.');
            } finally {
                setSnapshotEditLoadingId(null);
            }
        };

        await persistKeepAdminChoice();
    };

    const refreshAttendanceDashboard = async () => {
        setAttendanceSnapshotVersion((value) => value + 1);
        await fetchAttendance();
    };

    const markSelectedWeekAsNoMeetingDay = async () => {
        if (!selectedDeptId || !selectedWeekId) return;

        const selectedWeek = weeks.find((week) => week.id === selectedWeekId) as WeekRow | undefined;
        if (!selectedWeek) return;

        const reason = await dialog.prompt('모임없는 날 사유를 입력하세요.', {
            defaultValue: '모임 없음',
            title: '모임없는 날 지정',
            inputLabel: '사유',
            required: true,
        });
        if (reason === null) return;

        try {
            setIsNoMeetingMutationLoading(true);
            const { error } = await supabase
                .from('no_meeting_days')
                .upsert({
                    department_id: selectedDeptId,
                    week_date: selectedWeek.week_date,
                    reason: reason.trim() || '모임 없음',
                    created_by: profile?.id || null,
                }, {
                    onConflict: 'department_id,week_date',
                });

            if (error) throw error;

            await refreshAttendanceDashboard();
        } catch (err) {
            console.error('No meeting day set error:', err);
            await dialog.alert(err instanceof Error ? err.message : '모임없는 날 지정 중 오류가 발생했습니다.');
        } finally {
            setIsNoMeetingMutationLoading(false);
        }
    };

    const cancelSelectedWeekNoMeetingDay = async () => {
        if (!selectedDeptId || !selectedWeekId) return;

        const selectedWeek = weeks.find((week) => week.id === selectedWeekId) as WeekRow | undefined;
        if (!selectedWeek) return;
        if (!(await dialog.confirm('이 주차의 모임없는 날 지정을 취소할까요?', { destructive: true }))) return;

        try {
            setIsNoMeetingMutationLoading(true);
            const { error } = await supabase
                .from('no_meeting_days')
                .delete()
                .eq('department_id', selectedDeptId)
                .eq('week_date', selectedWeek.week_date);

            if (error) throw error;

            await refreshAttendanceDashboard();
        } catch (err) {
            console.error('No meeting day cancel error:', err);
            await dialog.alert(err instanceof Error ? err.message : '모임없는 날 지정 취소 중 오류가 발생했습니다.');
        } finally {
            setIsNoMeetingMutationLoading(false);
        }
    };

    const toggleSnapshotMemberAttendance = async (member: AttendanceDashboardItem) => {
        const nextStatus: SnapshotAttendanceStatus = member.status === 'present' || member.status === 'late' ? 'absent' : 'present';
        if (!member.snapshotMemberId) {
            if (
                !selectedWeekId ||
                !member.personId ||
                !member.groupId ||
                (!member.legacyMemberDirectoryId && !member.membershipId)
            ) {
                await dialog.alert('출석 기록을 저장할 수 없습니다. 주차·성도(person)·기록 조(recorded group) 정보가 확정되지 않았습니다.');
                return;
            }
            try {
                setSnapshotEditLoadingId(`attendance:${member.id}`);
                const { error } = await supabase
                    .from('attendance')
                    .upsert({
                        week_id: selectedWeekId,
                        directory_member_id: member.legacyMemberDirectoryId || null,
                        membership_id: member.membershipId || null,
                        group_id: member.groupId,
                        recorded_group_id: member.groupId,
                        person_id: member.personId,
                        status: nextStatus,
                        updated_at: new Date().toISOString(),
                    }, {
                        onConflict: 'week_id,person_id,recorded_group_id',
                    });

                if (error) throw error;

                await markGroupWeekRecordSubmitted(member.groupId, 'attendance');
                const nextAttendanceData = attendanceData.map((item) => (
                    item.id === member.id && item.groupId === member.groupId
                        ? { ...item, status: nextStatus, submittedStatus: nextStatus }
                        : item
                ));
                setAttendanceData(nextAttendanceData);
                updateLocalAttendanceSummary(nextAttendanceData);
                setAttendanceSnapshotVersion((value) => value + 1);
            } catch (err) {
                console.error('Attendance direct update error:', err);
                await dialog.alert(err instanceof Error ? err.message : '출석 상태 수정 중 오류가 발생했습니다.');
                await fetchAttendance();
            } finally {
                setSnapshotEditLoadingId(null);
            }
            return;
        }
        if (member.included === false && member.submittedStatus) {
            await restoreSnapshotMemberWithSubmittedStatus(member);
            return;
        }
        await updateSnapshotMemberStatus(
            member.snapshotMemberId,
            nextStatus,
            member.groupId
        );
    };

    const openAddSnapshotMemberModal = async (groupId: string | null) => {
        if (!selectedDeptId || !selectedChurchId) return;
        setAddSnapshotGroupId(groupId);
        setAddSnapshotSearch('');

        const roster = await fetchAttendanceRoster(selectedDeptId);
        const candidatesByPerson = new Map<string, SnapshotAddCandidate>();

        roster
            .filter((member) => member.person_id)
            .forEach((member) => {
                const personId = String(member.person_id);
                if (candidatesByPerson.has(personId)) return;

                candidatesByPerson.set(personId, {
                    personId,
                    name: member.full_name || '이름 없음',
                    groupName: member.group_name,
                    scopeLabel: '현재 부서',
                });
            });

        const { data: churchPeople, error: churchPeopleError } = await supabase
            .from('people')
            .select('id, display_name')
            .eq('church_id', selectedChurchId)
            .order('display_name', { ascending: true });

        if (churchPeopleError) throw churchPeopleError;

        (churchPeople || []).forEach((person) => {
            const personId = String(person.id);
            if (candidatesByPerson.has(personId)) return;

            candidatesByPerson.set(personId, {
                personId,
                name: person.display_name || '이름 없음',
                groupName: null,
                scopeLabel: '같은 교회 / 현재 부서 소속 아님',
            });
        });

        const candidates = Array.from(candidatesByPerson.values())
            .sort((a, b) => a.name.localeCompare(b.name));

        setAddSnapshotCandidates(candidates);
        setIsAddSnapshotMemberModalOpen(true);
    };

    const addPersonToCurrentSnapshot = async (candidate: SnapshotAddCandidate) => {
        if (!currentSnapshotId) return;

        try {
            await addSnapshotMember(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                {
                    snapshotId: currentSnapshotId,
                    personId: candidate.personId,
                    groupId: addSnapshotGroupId,
                    reason: 'admin attendance dashboard add',
                }
            );
            setAttendanceSnapshotVersion((value) => value + 1);
            setIsAddSnapshotMemberModalOpen(false);
            await fetchAttendance();
        } catch (err) {
            console.error('Snapshot add member error:', err);
            await dialog.alert(err instanceof Error ? err.message : '출석 대상 추가 중 오류가 발생했습니다.');
        }
    };

    const loadGroupRoster = async (groupId: string, groupName: string) => {
        if (!currentSnapshotId) return;
        if (!(await dialog.confirm(`${groupName} 현재 조명단을 이 주차 snapshot에 불러올까요?`))) return;

        try {
            const count = await loadGroupRosterIntoSnapshot(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                currentSnapshotId,
                groupId
            );
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
            await dialog.alert(`${count}명의 조명단을 snapshot에 반영했습니다.`);
        } catch (err) {
            console.error('Load group roster error:', err);
            await dialog.alert(err instanceof Error ? err.message : '조명단 불러오기 중 오류가 발생했습니다.');
        }
    };

    const loadMissingGroupRosters = async () => {
        if (!currentSnapshotId) return;
        if (!(await dialog.confirm('이 주차에 출석 대상이 비어 있는 조들의 현재 조명단을 한 번에 불러올까요?'))) return;

        try {
            const count = await loadMissingGroupRostersIntoSnapshot(
                supabase as unknown as AttendanceRosterSnapshotRpcClient,
                currentSnapshotId
            );
            setAttendanceSnapshotVersion((value) => value + 1);
            await fetchAttendance();
            await dialog.alert(`${count}명의 미제출 조명단을 snapshot에 반영했습니다.`);
        } catch (err) {
            console.error('Load missing group rosters error:', err);
            await dialog.alert(err instanceof Error ? err.message : '미제출 조명단 불러오기 중 오류가 발생했습니다.');
        }
    };

    const fetchInsights = async () => {
        if (!selectedChurchId || !selectedDeptId) return;
        const requestKey = [
            selectedChurchId,
            selectedDeptId,
            statsPeriod,
            insightYear,
            insightQuarter,
            hallOfFameTarget,
            careTarget,
            careValue,
            attendanceSnapshotVersion,
        ].join(':');
        latestInsightRequestKey.current = requestKey;
        setIsInsightsLoading(true);
        try {
            let startDate = `${insightYear}-01-01`;
            let endDate = `${insightYear}-12-31`;

            if (statsPeriod === 'quarter') {
                const qStartMonth = (insightQuarter - 1) * 3 + 1;
                const qEndMonth = insightQuarter * 3;
                startDate = `${insightYear}-${qStartMonth.toString().padStart(2, '0')}-01`;
                const lastDayOfQuarter = new Date(insightYear, qEndMonth, 0).getDate();
                endDate = `${insightYear}-${qEndMonth.toString().padStart(2, '0')}-${lastDayOfQuarter.toString().padStart(2, '0')}`;
            }

            // Fetch weeks in the period
            const { data: periodWeeks, error: periodWeeksError } = await supabase
                .from('weeks')
                .select('*')
                .eq('church_id', selectedChurchId)
                .eq('is_active', true)
                .gte('week_date', startDate)
                .lte('week_date', endDate)
                .order('week_date', { ascending: false });

            if (periodWeeksError) throw buildQueryError('attendance insight weeks query failed', periodWeeksError);

            if (!periodWeeks || periodWeeks.length === 0) {
                if (latestInsightRequestKey.current !== requestKey) return;
                setHallOfFame([]);
                setAllInsightReports([]);
                setCareList([]);
                setGroupRankings([]);
                setSubmissionRiskGroups([]);
                return;
            }

            const noMeetingDateSet = new Set<string>();
            const { data: noMeetingDaysForInsight, error: noMeetingDaysForInsightError } = await supabase
                .from('no_meeting_days')
                .select('week_date')
                .eq('department_id', selectedDeptId)
                .gte('week_date', startDate)
                .lte('week_date', endDate);
            if (noMeetingDaysForInsightError) {
                throw buildQueryError('attendance insight no-meeting query failed', noMeetingDaysForInsightError);
            }
            ((noMeetingDaysForInsight || []) as { week_date: string }[]).forEach((day) => {
                const weekDate = toDateKey(day.week_date);
                if (weekDate) noMeetingDateSet.add(weekDate);
            });

            const meetingWeeks = (periodWeeks as WeekRow[]).filter((week) => !noMeetingDateSet.has(toDateKey(week.week_date)));

            const reportByPerson = new Map<string, InsightPersonReport>();
            const groupTotals = new Map<string, { name: string; presentSum: number; totalAttCount: number; weekIds: Set<string> }>();
            const submissionRiskByGroup = new Map<string, {
                id: string;
                name: string;
                expectedWeeks: number;
                submittedWeeks: number;
                missedWeekLabels: string[];
                missedWeekDates: string[];
                noAttendanceWeekLabels: string[];
                noAttendanceWeekDates: string[];
                noPrayerWeekLabels: string[];
                noPrayerWeekDates: string[];
                targetPeopleSum: number;
            }>();

            const { data: periodGroups, error: periodGroupsError } = await supabase
                .from('groups')
                .select('id, name, created_at, active_from, ended_at, is_active')
                .eq('department_id', selectedDeptId);
            if (periodGroupsError) throw buildQueryError('attendance insight groups query failed', periodGroupsError);

            const periodGroupRows = (periodGroups || []) as AttendanceGroupRow[];
            const periodWeekIds = meetingWeeks.map((week) => week.id);
            const periodGroupIds = periodGroupRows.map((group) => group.id);
            const rosterMembersByWeekId = new Map<string, AttendanceRosterMember[]>();
            for (const week of meetingWeeks) {
                rosterMembersByWeekId.set(
                    week.id,
                    toAttendanceRosterMembers(
                        await getCachedAttendanceRoster(selectedDeptId, week.week_date)
                    )
                );
            }
            const attendanceRowsByWeekId = new Map<string, AttendanceRow[]>();

            const submittedAttendanceKeys = new Set<string>();
            const submittedPrayerKeys = new Set<string>();

            if (periodWeekIds.length > 0 && periodGroupIds.length > 0) {
                const periodGroupIdSet = new Set(periodGroupIds);

                const { data: submissionRows, error: submissionRowsError } = await supabase
                    .from('group_week_record_submissions')
                    .select('week_id, group_id, attendance_submitted_at, attendance_submission_kind, prayer_submitted_at, prayer_submission_kind')
                    .in('week_id', periodWeekIds)
                    .in('group_id', periodGroupIds);
                if (submissionRowsError) throw buildQueryError('attendance insight submission marker query failed', submissionRowsError);

                buildSubmittedRecordKeys((submissionRows || []) as GroupWeekRecordSubmissionRow[], 'attendance')
                    .forEach((key) => submittedAttendanceKeys.add(key));
                buildSubmittedRecordKeys((submissionRows || []) as GroupWeekRecordSubmissionRow[], 'prayer')
                    .forEach((key) => submittedPrayerKeys.add(key));

                const { data: attendanceRows, error: attendanceRowsError } = await supabase
                    .from('attendance')
                    .select('week_id, group_id, recorded_group_id, directory_member_id, membership_id, person_id, status')
                    .in('week_id', periodWeekIds);
                if (attendanceRowsError) throw buildQueryError('attendance insight attendance rows query failed', attendanceRowsError);

                ((attendanceRows || []) as AttendanceRow[]).forEach((row) => {
                    if (!row.week_id) return;
                    const recordGroupId = getRecordGroupId(row);
                    if (!recordGroupId || !periodGroupIdSet.has(recordGroupId)) return;
                    const rows = attendanceRowsByWeekId.get(row.week_id) || [];
                    rows.push(row);
                    attendanceRowsByWeekId.set(row.week_id, rows);
                });
            }

            const activeGroupsForWeek = await createSeasonGroupPeriodResolver(
                selectedDeptId,
                meetingWeeks.map((week) => week.week_date),
                periodGroupRows
            );

            meetingWeeks.forEach((week) => {
                const activeRosterForWeek = getActiveRosterForWeek(
                    rosterMembersByWeekId.get(week.id) || [],
                    week.week_date
                );
                const activePersonIdsByGroupId = new Map<string, Set<string>>();
                activeRosterForWeek.forEach((member) => {
                    if (!member.groupId) return;
                    const personIds = activePersonIdsByGroupId.get(member.groupId) || new Set<string>();
                    personIds.add(member.personId);
                    activePersonIdsByGroupId.set(member.groupId, personIds);
                });

                activeGroupsForWeek(week.week_date)
                    .forEach((group) => {
                        const key = buildWeekGroupKey(week.id, group.id);
                        const hasAttendance = submittedAttendanceKeys.has(key);
                        const hasPrayer = submittedPrayerKeys.has(key);
                        const riskGroupKey = `${group.id}::${group.name}`;
                        const existing = submissionRiskByGroup.get(riskGroupKey) || {
                            id: group.id,
                            name: group.name,
                            expectedWeeks: 0,
                            submittedWeeks: 0,
                            missedWeekLabels: [],
                            missedWeekDates: [],
                            noAttendanceWeekLabels: [],
                            noAttendanceWeekDates: [],
                            noPrayerWeekLabels: [],
                            noPrayerWeekDates: [],
                            targetPeopleSum: 0,
                        };

                        existing.expectedWeeks += 1;
                        if (hasAttendance && hasPrayer) {
                            existing.submittedWeeks += 1;
                        } else {
                            const weekLabel = formatShortWeekDate(week.week_date);
                            existing.missedWeekLabels.push(weekLabel);
                            existing.missedWeekDates.push(week.week_date);
                            if (!hasAttendance) {
                                existing.noAttendanceWeekLabels.push(weekLabel);
                                existing.noAttendanceWeekDates.push(week.week_date);
                            }
                            if (!hasPrayer) {
                                existing.noPrayerWeekLabels.push(weekLabel);
                                existing.noPrayerWeekDates.push(week.week_date);
                            }
                        }
                        existing.targetPeopleSum += activePersonIdsByGroupId.get(group.id)?.size || 0;

                        submissionRiskByGroup.set(riskGroupKey, existing);
                    });
            });

            const ensurePersonReport = (member: InsightReportMember) => {
                const existing = reportByPerson.get(member.personId);
                if (existing) {
                    if (!existing.directoryMemberId && member.legacyMemberDirectoryId) {
                        existing.directoryMemberId = member.legacyMemberDirectoryId;
                    }
                    if (!existing.membershipId && member.membershipId) {
                        existing.membershipId = member.membershipId;
                    }
                    if (existing.group_name === '조 없음' && member.groupName) {
                        existing.group_name = member.groupName;
                    }
                    return existing;
                }

                const report: InsightPersonReport = {
                    id: member.personId,
                    directoryMemberId: member.legacyMemberDirectoryId,
                    membershipId: member.membershipId || null,
                    full_name: member.displayName || '이름 없음',
                    group_name: member.groupName || '조 없음',
                    presentWeekIds: new Set<string>(),
                    totalWeekIds: new Set<string>(),
                    rate: 0,
                    presentCount: 0,
                    consecutiveAbsences: false,
                    totalWeeks: 0,
                };
                reportByPerson.set(member.personId, report);
                return report;
            };

            for (const week of meetingWeeks) {
                const activeRoster = getActiveRosterForWeek(
                    rosterMembersByWeekId.get(week.id) || [],
                    week.week_date
                );
                const directoryToPersonId = new Map(
                    activeRoster.map((member) => [member.directoryMemberId, member.personId])
                );
                const activePersonIds = new Set(activeRoster.map((member) => member.personId));
                const attendanceRowsForWeek = attendanceRowsByWeekId.get(week.id) || [];
                const presentPersonIds = new Set<string>();
                const presentGroupPersonKeys = new Set<string>();

                attendanceRowsForWeek.forEach((row) => {
                    if (row.status !== 'present' && row.status !== 'late') return;
                    const personId = row.person_id
                        || (row.directory_member_id ? directoryToPersonId.get(row.directory_member_id) : null)
                        || (row.membership_id ? directoryToPersonId.get(row.membership_id) : null)
                        || null;
                    if (!personId || !activePersonIds.has(personId)) return;

                    presentPersonIds.add(personId);
                    const groupId = row.recorded_group_id || row.group_id;
                    if (groupId) {
                        presentGroupPersonKeys.add(`${groupId}::${personId}`);
                    }
                });

                const weekMembersByPerson = new Map<string, AttendanceRosterMember[]>();
                const weekMembersByGroupAndPerson = new Map<string, AttendanceRosterMember[]>();

                activeRoster.forEach((member) => {
                    weekMembersByPerson.set(member.personId, [
                        ...(weekMembersByPerson.get(member.personId) || []),
                        member,
                    ]);

                    const groupId = member.groupId || 'no-group';
                    const groupPersonKey = `${groupId}::${member.personId}`;
                    weekMembersByGroupAndPerson.set(groupPersonKey, [
                        ...(weekMembersByGroupAndPerson.get(groupPersonKey) || []),
                        member,
                    ]);
                });

                weekMembersByPerson.forEach((membersForPerson) => {
                    const displayMember = membersForPerson[0];
                    const report = ensurePersonReport({
                        personId: displayMember.personId,
                        legacyMemberDirectoryId: getRosterLegacyMemberDirectoryId(displayMember),
                        membershipId: getRosterMembershipId(displayMember),
                        displayName: displayMember.fullName,
                        groupName: displayMember.groupName || '조 없음',
                    } as InsightReportMember);
                    report.totalWeekIds.add(week.id);
                    if (presentPersonIds.has(displayMember.personId)) {
                        report.presentWeekIds.add(week.id);
                    }

                });

                weekMembersByGroupAndPerson.forEach((membersForGroupPerson) => {
                    const displayMember = membersForGroupPerson[0];
                    const groupName = displayMember.groupName || '조 없음';
                    if (!groupName || groupName === '조 없음') return;

                    const group = groupTotals.get(groupName) || {
                        name: groupName,
                        presentSum: 0,
                        totalAttCount: 0,
                        weekIds: new Set<string>(),
                    };
                    group.weekIds.add(week.id);
                    group.totalAttCount += 1;
                    if (presentGroupPersonKeys.has(`${displayMember.groupId || 'no-group'}::${displayMember.personId}`)) {
                        group.presentSum += 1;
                    }
                    groupTotals.set(groupName, group);
                });
            }

            const commonTotalWeeks = meetingWeeks.length;
            const report = Array.from(reportByPerson.values()).map((personReport) => {
                const totalWeeks = personReport.totalWeekIds.size;
                const presentCount = personReport.presentWeekIds.size;
                const rate = totalWeeks > 0 ? (presentCount / totalWeeks) * 100 : 0;
                const last3Weeks = meetingWeeks
                    .filter((week) => personReport.totalWeekIds.has(week.id))
                    .slice(0, 3);
                const consecutiveAbsences = last3Weeks.length >= 3 && last3Weeks.every((week) => (
                    !personReport.presentWeekIds.has(week.id)
                ));

                return {
                    ...personReport,
                    presentCount,
                    rate,
                    consecutiveAbsences,
                    totalWeeks,
                };
            });

            if (latestInsightRequestKey.current !== requestKey) return;

            setAllInsightReports(report);

            setCareList(report.filter(r => {
                if (careTarget === 'consecutive') return r.consecutiveAbsences;
                return r.rate <= careValue;
            }).sort((a, b) => a.rate - b.rate));

            const rankings = Array.from(groupTotals.values())
                .map((g) => {
                    const dataWeekCount = g.weekIds.size;
                    const weekCount = Math.max(1, dataWeekCount);
                    return {
                        name: g.name,
                        presentSum: g.presentSum,
                        totalAttCount: g.totalAttCount,
                        weekCount,
                        dataWeekCount,
                        periodWeekCount: commonTotalWeeks,
                        averagePresent: g.presentSum / weekCount,
                        averageTarget: g.totalAttCount / weekCount,
                        rate: g.totalAttCount > 0 ? (g.presentSum / g.totalAttCount) * 100 : 0
                    };
                })
                .filter(g => g.name && g.name !== '조 없음')
                .sort((a, b) => b.rate - a.rate);

            setGroupRankings(rankings);
            setSubmissionRiskGroups(Array.from(submissionRiskByGroup.values())
                .map((group) => {
                    const missedWeeks = group.expectedWeeks - group.submittedWeeks;
                    return {
                        id: group.id,
                        name: group.name,
                        expectedWeeks: group.expectedWeeks,
                        submittedWeeks: group.submittedWeeks,
                        missedWeeks,
                        missedWeekLabels: group.missedWeekLabels,
                        missedWeekDates: group.missedWeekDates,
                        noAttendanceWeeks: group.noAttendanceWeekDates.length,
                        noAttendanceWeekLabels: group.noAttendanceWeekLabels,
                        noAttendanceWeekDates: group.noAttendanceWeekDates,
                        noPrayerWeeks: group.noPrayerWeekDates.length,
                        noPrayerWeekLabels: group.noPrayerWeekLabels,
                        noPrayerWeekDates: group.noPrayerWeekDates,
                        averageTarget: group.expectedWeeks > 0 ? group.targetPeopleSum / group.expectedWeeks : 0,
                        riskRate: group.expectedWeeks > 0 ? (missedWeeks / group.expectedWeeks) * 100 : 0,
                    };
                })
                .filter((group) => group.missedWeeks > 0)
                .sort((a, b) => {
                    const missedDiff = b.missedWeeks - a.missedWeeks;
                    if (missedDiff !== 0) return missedDiff;
                    return b.riskRate - a.riskRate;
                }));

        } catch (err) {
            if (latestInsightRequestKey.current !== requestKey) return;
            console.error('Insights Error:', err);
            setHallOfFame([]);
            setCareList([]);
            setGroupRankings([]);
            setSubmissionRiskGroups([]);
        } finally {
            if (latestInsightRequestKey.current === requestKey) {
                setIsInsightsLoading(false);
            }
        }
    };

    useEffect(() => {
        fetchInsights();
    }, [statsPeriod, selectedChurchId, selectedDeptId, insightYear, insightQuarter, hallOfFameTarget, careTarget, careValue, attendanceSnapshotVersion]);

    useEffect(() => {
        setHallOfFame(allInsightReports.filter((report) => (
            hallOfFameTarget === 'rate'
                ? report.rate >= hallOfFameValue
                : report.presentCount >= hallOfFameValue
        )).sort((a, b) => b.rate - a.rate));
    }, [allInsightReports, hallOfFameTarget, hallOfFameValue]);

    const buildSubmissionRiskGroupsForRange = async (startDate: string, endDate: string): Promise<InsightSubmissionRiskGroup[]> => {
        if (!selectedChurchId || !selectedDeptId) return [];

        const { data: periodWeeks, error: periodWeeksError } = await supabase
            .from('weeks')
            .select('*')
            .eq('church_id', selectedChurchId)
            .gte('week_date', startDate)
            .lte('week_date', endDate)
            .order('week_date', { ascending: false });
        if (periodWeeksError) throw buildQueryError('submission risk export weeks query failed', periodWeeksError);

        const { data: noMeetingDays, error: noMeetingDaysError } = await supabase
            .from('no_meeting_days')
            .select('week_date')
            .eq('department_id', selectedDeptId)
            .gte('week_date', startDate)
            .lte('week_date', endDate);
        if (noMeetingDaysError) throw buildQueryError('submission risk export no-meeting query failed', noMeetingDaysError);

        const noMeetingDateSet = new Set(
            ((noMeetingDays || []) as { week_date: string }[])
                .map((day) => toDateKey(day.week_date))
                .filter(Boolean)
        );
        const meetingWeeks = ((periodWeeks || []) as WeekRow[]).filter((week) => !noMeetingDateSet.has(toDateKey(week.week_date)));
        const submissionRiskByGroup = new Map<string, {
            id: string;
            name: string;
            expectedWeeks: number;
            submittedWeeks: number;
            missedWeekLabels: string[];
            missedWeekDates: string[];
            noAttendanceWeekLabels: string[];
            noAttendanceWeekDates: string[];
            noPrayerWeekLabels: string[];
            noPrayerWeekDates: string[];
            targetPeopleSum: number;
        }>();

        const { data: periodGroups, error: periodGroupsError } = await supabase
            .from('groups')
            .select('id, name, created_at, active_from, ended_at, is_active')
            .eq('department_id', selectedDeptId);
        if (periodGroupsError) throw buildQueryError('submission risk export groups query failed', periodGroupsError);

        const periodGroupRows = (periodGroups || []) as AttendanceGroupRow[];
        const periodWeekIds = meetingWeeks.map((week) => week.id);
        const periodGroupIds = periodGroupRows.map((group) => group.id);
        const submittedAttendanceKeys = new Set<string>();
        const submittedPrayerKeys = new Set<string>();

        if (periodWeekIds.length > 0 && periodGroupIds.length > 0) {
            const { data: submissionRows, error: submissionRowsError } = await supabase
                .from('group_week_record_submissions')
                .select('week_id, group_id, attendance_submitted_at, attendance_submission_kind, prayer_submitted_at, prayer_submission_kind')
                .in('week_id', periodWeekIds)
                .in('group_id', periodGroupIds);
            if (submissionRowsError) throw buildQueryError('submission risk export marker query failed', submissionRowsError);

            buildSubmittedRecordKeys((submissionRows || []) as GroupWeekRecordSubmissionRow[], 'attendance')
                .forEach((key) => submittedAttendanceKeys.add(key));
            buildSubmittedRecordKeys((submissionRows || []) as GroupWeekRecordSubmissionRow[], 'prayer')
                .forEach((key) => submittedPrayerKeys.add(key));
        }

        const activeGroupsForWeek = await createSeasonGroupPeriodResolver(
            selectedDeptId,
            meetingWeeks.map((week) => week.week_date),
            periodGroupRows
        );

        meetingWeeks.forEach((week) => {
            activeGroupsForWeek(week.week_date)
                .forEach((group) => {
                    const key = buildWeekGroupKey(week.id, group.id);
                    const hasAttendance = submittedAttendanceKeys.has(key);
                    const hasPrayer = submittedPrayerKeys.has(key);
                    const riskGroupKey = `${group.id}::${group.name}`;
                    const existing = submissionRiskByGroup.get(riskGroupKey) || {
                        id: group.id,
                        name: group.name,
                        expectedWeeks: 0,
                        submittedWeeks: 0,
                        missedWeekLabels: [],
                        missedWeekDates: [],
                        noAttendanceWeekLabels: [],
                        noAttendanceWeekDates: [],
                        noPrayerWeekLabels: [],
                        noPrayerWeekDates: [],
                        targetPeopleSum: 0,
                    };

                    existing.expectedWeeks += 1;
                    if (hasAttendance && hasPrayer) {
                        existing.submittedWeeks += 1;
                    } else {
                        const weekLabel = formatShortWeekDate(week.week_date);
                        existing.missedWeekLabels.push(weekLabel);
                        existing.missedWeekDates.push(week.week_date);
                        if (!hasAttendance) {
                            existing.noAttendanceWeekLabels.push(weekLabel);
                            existing.noAttendanceWeekDates.push(week.week_date);
                        }
                        if (!hasPrayer) {
                            existing.noPrayerWeekLabels.push(weekLabel);
                            existing.noPrayerWeekDates.push(week.week_date);
                        }
                    }

                    submissionRiskByGroup.set(riskGroupKey, existing);
                });
        });

        return Array.from(submissionRiskByGroup.values())
            .map((group) => {
                const missedWeeks = group.expectedWeeks - group.submittedWeeks;
                return {
                    id: group.id,
                    name: group.name,
                    expectedWeeks: group.expectedWeeks,
                    submittedWeeks: group.submittedWeeks,
                    missedWeeks,
                    missedWeekLabels: group.missedWeekLabels,
                    missedWeekDates: group.missedWeekDates,
                    noAttendanceWeeks: group.noAttendanceWeekDates.length,
                    noAttendanceWeekLabels: group.noAttendanceWeekLabels,
                    noAttendanceWeekDates: group.noAttendanceWeekDates,
                    noPrayerWeeks: group.noPrayerWeekDates.length,
                    noPrayerWeekLabels: group.noPrayerWeekLabels,
                    noPrayerWeekDates: group.noPrayerWeekDates,
                    averageTarget: group.expectedWeeks > 0 ? group.targetPeopleSum / group.expectedWeeks : 0,
                    riskRate: group.expectedWeeks > 0 ? (missedWeeks / group.expectedWeeks) * 100 : 0,
                };
            })
            .filter((group) => group.missedWeeks > 0)
            .sort((a, b) => {
                const missedDiff = b.missedWeeks - a.missedWeeks;
                if (missedDiff !== 0) return missedDiff;
                return b.riskRate - a.riskRate;
            });
    };

    const downloadSubmissionRiskReport = async () => {
        setIsSubmissionRiskExportLoading(true);
        try {
            const startStr = `${submissionRiskStartYear}-${submissionRiskStartMonth.toString().padStart(2, '0')}-01`;
            const lastDay = new Date(submissionRiskEndYear, submissionRiskEndMonth, 0).getDate();
            const endStr = `${submissionRiskEndYear}-${submissionRiskEndMonth.toString().padStart(2, '0')}-${lastDay.toString().padStart(2, '0')}`;

            if (new Date(startStr) > new Date(endStr)) {
                await dialog.alert('시작 기간이 종료 기간보다 늦습니다.');
                return;
            }

            const reportGroups = await buildSubmissionRiskGroupsForRange(startStr, endStr);
            if (reportGroups.length === 0) {
                await dialog.alert('선택한 기간에 제출 누락 조가 없습니다.');
                return;
            }

            const periodLabel = `${submissionRiskStartYear}년 ${submissionRiskStartMonth}월 ~ ${submissionRiskEndYear}년 ${submissionRiskEndMonth}월`;
            const exportData = reportGroups.map((group) => ({
                교회: selectedChurchName,
                부서: selectedDepartmentName,
                기간: periodLabel,
                조: group.name,
                점검대상주수: group.expectedWeeks,
                제출주수: group.submittedWeeks,
                점검필요주수: group.missedWeeks,
                점검필요주차: group.missedWeekDates.join(', '),
                점검필요주차표시: group.missedWeekLabels.join(', '),
                출석미제출주수: group.noAttendanceWeeks,
                출석미제출주차: group.noAttendanceWeekDates.join(', '),
                기도미제출주수: group.noPrayerWeeks,
                기도미제출주차: group.noPrayerWeekDates.join(', '),
                점검필요비율: `${Math.round(group.riskRate)}%`,
            }));

            const worksheet = XLSX.utils.json_to_sheet(exportData);
            const workbook = XLSX.utils.book_new();
            XLSX.utils.book_append_sheet(workbook, worksheet, '출석제출점검');

            const safeDepartmentName = selectedDepartmentName.replace(/[\\/:*?"<>|]/g, '_');
            const filenamePeriod = `${submissionRiskStartYear}${submissionRiskStartMonth.toString().padStart(2, '0')}_${submissionRiskEndYear}${submissionRiskEndMonth.toString().padStart(2, '0')}`;
            XLSX.writeFile(workbook, `출석제출점검_${safeDepartmentName}_${filenamePeriod}.xlsx`);
            setIsSubmissionRiskExportModalOpen(false);
        } catch (err) {
            console.error('Submission risk export error:', err);
            await dialog.alert('출석 제출 점검 현황을 생성하지 못했습니다.');
        } finally {
            setIsSubmissionRiskExportLoading(false);
        }
    };

    const downloadRangeExcel = async () => {
        setIsExportLoading(true);
        try {
            // 1. Get all weeks in target range
            const startStr = `${startYear}-${startMonth.toString().padStart(2, '0')}-01`;
            const lastDay = new Date(endYear, endMonth, 0).getDate();
            const endStr = `${endYear}-${endMonth.toString().padStart(2, '0')}-${lastDay.toString().padStart(2, '0')}`;

            const { data: rangeWeeks } = await supabase
                .from('weeks')
                .select('*')
                .eq('church_id', selectedChurchId)
                .eq('is_active', true)
                .gte('week_date', startStr)
                .lte('week_date', endStr)
                .order('week_date', { ascending: true });

            if (!rangeWeeks || rangeWeeks.length === 0) {
                await dialog.alert('해당 기간에 등록된 주차 정보가 없습니다.');
                return;
            }

            // 2. 해당 기간의 모임없는 날 조회
            const { data: noMeetingDays } = await supabase
                .from('no_meeting_days')
                .select('week_date, reason')
                .eq('department_id', selectedDeptId)
                .gte('week_date', startStr)
                .lte('week_date', endStr);

            const noMeetingDateSet = new Set<string>(
                ((noMeetingDays || []) as { week_date: string }[]).map((day) => day.week_date)
            );

            const { data: exportGroups } = await supabase
                .from('groups')
                .select('id, name, created_at')
                .eq('department_id', selectedDeptId)
                .order('created_at', { ascending: true })
                .order('name', { ascending: true });

            const exportGroupOrder = new Map(
                ((exportGroups || []) as AttendanceGroupRow[])
                    .map((group, index) => [group.name, index])
            );

            const peopleById = new Map<string, ExportAttendancePerson>();
            const getExportGroupPersonKey = (
                groupId: string | null | undefined,
                groupName: string | null | undefined,
                personId: string | null | undefined
            ) => `${groupId || groupName || '미편성'}::${personId || 'unknown'}`;

            for (const week of rangeWeeks as WeekRow[]) {
                if (noMeetingDateSet.has(week.week_date)) {
                    continue;
                }

                const weekRosterMembers = getActiveRosterForWeek(
                    toAttendanceRosterMembers(
                        await getCachedAttendanceRoster(selectedDeptId, week.week_date)
                    ),
                    week.week_date
                );
                const { snapshotMembersWithAttendance } = await getSnapshotMembersForWeek(
                    selectedDeptId,
                    week.id
                );
                const snapshotByGroupPerson = new Map(
                    snapshotMembersWithAttendance
                        .filter((member) => member.included)
                        .map((member) => [
                            getExportGroupPersonKey(member.groupId, member.groupName, member.personId),
                            member,
                        ])
                );
                const targetMembers = weekRosterMembers.map((member) => {
                    const snapshotMember = snapshotByGroupPerson.get(
                        getExportGroupPersonKey(member.groupId, member.groupName, member.personId)
                    );
                    return snapshotMember || {
                        id: `${week.id}:${member.groupId || member.groupName || 'unassigned'}:${member.personId}`,
                        snapshotId: '',
                        personId: member.personId,
                        legacyMemberDirectoryId: getRosterLegacyMemberDirectoryId(member),
                        displayName: member.fullName,
                        groupId: member.groupId || null,
                        groupName: member.groupName || '조 없음',
                        role: member.role || 'member',
                        attendanceStatus: 'absent',
                        included: true,
                        source: 'season_plan_roster',
                    } satisfies AttendanceRosterSnapshotMember;
                });
                targetMembers.forEach((member) => {
                    const rosterMember = weekRosterMembers.find((candidate) => candidate.personId === member.personId);
                    const existing = peopleById.get(member.personId) || {
                        name: member.displayName || '이름 없음',
                        role: member.role || '성도',
                        groupName: member.groupName || '조 없음',
                        spouseName: rosterMember?.spouseName || null,
                        familyName: rosterMember?.familyName || null,
                        weeks: new Map<string, AttendanceRosterSnapshotMember>(),
                    };

                    const existingWeekMember = existing.weeks.get(week.id);
                    if (existingWeekMember) {
                        existing.weeks.set(week.id, {
                            ...existingWeekMember,
                            attendanceStatus: mergeExportAttendanceStatus(
                                existingWeekMember.attendanceStatus,
                                member.attendanceStatus
                            ),
                        });
                    } else {
                        existing.weeks.set(week.id, member);
                    }
                    if (member.groupName && existing.groupName === '조 없음') {
                        existing.groupName = member.groupName;
                    }
                    if (member.role && existing.role === '성도') {
                        existing.role = member.role;
                    }
                    if (!existing.spouseName && rosterMember?.spouseName) {
                        existing.spouseName = rosterMember.spouseName;
                    }
                    if (!existing.familyName && rosterMember?.familyName) {
                        existing.familyName = rosterMember.familyName;
                    }

                    peopleById.set(member.personId, existing);
                });
            }

            const exportPeople = Array.from(peopleById.values())
                .sort((a, b) => {
                    const aGroupOrder = exportGroupOrder.get(a.groupName) ?? 9999;
                    const bGroupOrder = exportGroupOrder.get(b.groupName) ?? 9999;
                    if (aGroupOrder !== bGroupOrder) return aGroupOrder - bGroupOrder;

                    const groupDiff = a.groupName.localeCompare(b.groupName);
                    if (groupDiff !== 0) return groupDiff;

                    const familyDiff = getAttendanceItemFamilyKey({
                        id: a.name,
                        name: a.name,
                        department: '',
                        group: a.groupName,
                        role: a.role,
                        status: '',
                        updatedAt: null,
                        spouseName: a.spouseName,
                        familyName: a.familyName,
                    }).localeCompare(getAttendanceItemFamilyKey({
                        id: b.name,
                        name: b.name,
                        department: '',
                        group: b.groupName,
                        role: b.role,
                        status: '',
                        updatedAt: null,
                        spouseName: b.spouseName,
                        familyName: b.familyName,
                    }));
                    if (familyDiff !== 0) return familyDiff;

                    return a.name.localeCompare(b.name);
                });

            if (exportPeople.length === 0) {
                await dialog.alert('해당 기간에 추출할 출석 대상 snapshot이 없습니다.');
                return;
            }

            const exportData = exportPeople.map(person => {
                const activeMeetingWeeks = (rangeWeeks as WeekRow[]).filter((week) =>
                    !noMeetingDateSet.has(week.week_date) && person.weeks.has(week.id)
                );
                const row: Record<string, string> = {
                    '조': person.groupName || '조 없음',
                    '이름': person.name,
                    '역할': person.role || '성도'
                };

                (rangeWeeks as WeekRow[]).forEach((w) => {
                    if (noMeetingDateSet.has(w.week_date)) {
                        row[w.week_date] = '모임없음';
                    } else if (!person.weeks.has(w.id)) {
                        row[w.week_date] = '-';
                    } else {
                        const snapshotMember = person.weeks.get(w.id);
                        row[w.week_date] = getExportAttendanceMark(snapshotMember?.attendanceStatus);
                    }
                });

                const presentCount = activeMeetingWeeks.filter((week) => {
                    const status = person.weeks.get(week.id)?.attendanceStatus;
                    return status === 'present' || status === 'late';
                }).length;
                row['출석률'] = activeMeetingWeeks.length > 0
                    ? `${Math.round((presentCount / activeMeetingWeeks.length) * 100)}%`
                    : '-';

                return row;
            });

            const worksheet = XLSX.utils.json_to_sheet(exportData);
            const workbook = XLSX.utils.book_new();
            XLSX.utils.book_append_sheet(workbook, worksheet, `출석현황`);

            const title = `GraceNote_${startYear}${startMonth}_${endYear}${endMonth}_출석.xlsx`;
            XLSX.writeFile(workbook, title);
            setIsExportModalOpen(false);
        } catch (err) {
            console.error('Export Error:', err);
        } finally {
            setIsExportLoading(false);
        }
    };

    const downloadExcel = () => {
        setIsExportModalOpen(true);
    };

    const profileChurchJoin = Array.isArray(profile?.churches)
        ? profile?.churches[0]
        : profile?.churches;
    const selectedChurchName = churches.find((church) => church.id === selectedChurchId)?.name
        || profileChurchJoin?.name
        || '교회 선택 필요';
    const selectedDepartmentName = departments.find((department) => department.id === selectedDeptId)?.name || '부서 선택 필요';
    const selectedWeekForView = weeks.find((week) => week.id === selectedWeekId) as WeekRow | undefined;
    const attendanceSeasonTitle = selectedAttendanceSeason?.title || (selectedWeekForView ? '등록된 시즌 없음' : '주차 선택 필요');
    const attendanceSeasonPeriodLabel = selectedAttendanceSeason?.effective_week_date
        ? `${formatShortWeekDate(selectedAttendanceSeason.effective_week_date)}~${selectedAttendanceSeason.end_week_date ? formatShortWeekDate(selectedAttendanceSeason.end_week_date) : '진행 중'}`
        : selectedWeekForView
            ? '현재 명부 기준'
            : '주차를 먼저 선택하세요';
    const insightPeriodLabel = statsPeriod === 'quarter'
        ? `${insightYear}년 ${insightQuarter}분기`
        : `${insightYear}년`;
    const openAttendanceSeason = () => {
        if (!selectedAttendanceSeason?.id) return;
        const params = new URLSearchParams({
            seasonId: selectedAttendanceSeason.id,
            churchId: selectedChurchId,
            deptId: selectedDeptId,
        });
        router.push(`/regrouping?${params.toString()}`);
    };

    return (
        <div className="space-y-8 sm:space-y-10 max-w-7xl mx-auto">
            {/* Header Area */}
            <header className="space-y-8 px-2">
                <div className="flex flex-col md:flex-row md:items-end justify-between gap-6">
                    <div className="space-y-2">
                        <div className="space-y-1">
                            <h1 className="text-3xl sm:text-4xl font-black text-slate-900 dark:text-white tracking-tighter">
                                출석 현황
                            </h1>
                            <p className="text-xs font-bold text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em]">Attendance Status</p>
                        </div>
                    </div>

                    <div className="flex flex-col items-start gap-3 md:items-end">
                        <SeasonBadge
                            title={attendanceSeasonTitle}
                            periodLabel={attendanceSeasonPeriodLabel}
                            onClick={openAttendanceSeason}
                            disabled={!selectedAttendanceSeason?.id}
                            className="md:self-end"
                        />

                        <div className="inline-flex rounded-2xl border border-slate-200 bg-slate-50 p-1 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
                            <button
                                type="button"
                                onClick={() => setAttendanceView('weekly')}
                                className={cn(
                                    "rounded-xl px-5 py-2.5 text-xs font-black transition-all",
                                    attendanceView === 'weekly'
                                        ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] shadow-sm ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                        : "text-slate-400 hover:text-slate-700 dark:hover:text-slate-200"
                                )}
                            >
                                주차별 출석
                            </button>
                            <button
                                type="button"
                                onClick={() => setAttendanceView('insights')}
                                className={cn(
                                    "rounded-xl px-5 py-2.5 text-xs font-black transition-all",
                                    attendanceView === 'insights'
                                        ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] shadow-sm ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                        : "text-slate-400 hover:text-slate-700 dark:hover:text-slate-200"
                                )}
                            >
                                인사이트 리포트
                            </button>
                        </div>
                    </div>
                </div>
            </header>

            {/* Horizontal Filter Bar - Compact & Glassy */}
            {attendanceView === 'weekly' && (
            <div className="sticky top-20 z-[40] bg-white/70 dark:bg-[#0d1221]/70 backdrop-blur-2xl border border-slate-200/60 dark:border-slate-800/60 p-3 sm:p-4 rounded-2xl shadow-lg flex flex-wrap items-center gap-4">
                <div className="flex flex-wrap items-center gap-3 flex-1">
                    {profile?.is_master && (
                        <div className="relative group min-w-[160px]">
                            <select
                                value={selectedChurchId}
                                onChange={(e) => setSelectedChurchId(e.target.value)}
                                className="w-full pl-10 pr-10 py-2.5 bg-slate-50 dark:bg-slate-800/50 border border-slate-100 dark:border-slate-700/50 rounded-2xl font-bold text-xs text-slate-700 dark:text-slate-200 outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all appearance-none cursor-pointer"
                            >
                                {churches.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                            </select>
                            <ChurchIcon className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                            <ChevronDown className="absolute right-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                        </div>
                    )}

                    <div className="relative group min-w-[160px]">
                        <select
                            value={selectedDeptId}
                            onChange={(e) => setSelectedDeptId(e.target.value)}
                            className="w-full pl-10 pr-10 py-2.5 bg-slate-50 dark:bg-slate-800/50 border border-slate-100 dark:border-slate-700/50 rounded-2xl font-bold text-xs text-slate-700 dark:text-slate-200 outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all appearance-none cursor-pointer"
                        >
                            {departments.map(d => <option key={d.id} value={d.id}>{d.name}</option>)}
                        </select>
                        <Layers className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                        <ChevronDown className="absolute right-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                    </div>

                    <div className="h-6 w-px bg-slate-200 dark:bg-slate-800 mx-1 hidden sm:block" />

                    <div className="flex items-center gap-2">
                        <div className="relative group w-32">
                            <select
                                value={selectedYear}
                                onChange={(e) => setSelectedYear(parseInt(e.target.value))}
                                className="w-full pl-10 pr-10 py-2.5 bg-slate-50 dark:bg-slate-800/50 border border-slate-100 dark:border-slate-700/50 rounded-2xl font-bold text-xs text-slate-700 dark:text-slate-200 outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all appearance-none cursor-pointer"
                            >
                                {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                            </select>
                            <CalendarDays className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                            <ChevronDown className="absolute right-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                        </div>

                        <div className="relative group w-28">
                            <select
                                value={selectedMonth}
                                onChange={(e) => setSelectedMonth(parseInt(e.target.value))}
                                className="w-full pl-10 pr-10 py-2.5 bg-slate-50 dark:bg-slate-800/50 border border-slate-100 dark:border-slate-700/50 rounded-2xl font-bold text-xs text-slate-700 dark:text-slate-200 outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all appearance-none cursor-pointer"
                            >
                                {Array.from({ length: 12 }, (_, i) => i + 1).map(m => <option key={m} value={m}>{m}월</option>)}
                            </select>
                            <Calendar className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                            <ChevronDown className="absolute right-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                        </div>
                    </div>
                </div>

                <div className="flex items-center gap-2">
                    {weeks.length > 0 ? (
                        <div className="relative group min-w-[140px]">
                            <select
                                value={selectedWeekId}
                                onChange={(e) => setSelectedWeekId(e.target.value)}
                                className="w-full pl-10 pr-10 py-2.5 bg-white dark:bg-slate-900 text-slate-700 dark:text-slate-200 border border-slate-200 dark:border-slate-700 rounded-2xl font-black text-xs outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all appearance-none cursor-pointer"
                            >
                                {weeks.map((w, idx) => (
                                    <option key={w.id} value={w.id}>{idx + 1}주차 ({w.week_date.substring(5)})</option>
                                ))}
                            </select>
                            <Filter className="absolute left-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                            <ChevronDown className="absolute right-3.5 top-1/2 -translate-y-1/2 w-4 h-4 text-slate-400" />
                        </div>
                    ) : (
                        <div className="px-4 py-2 bg-slate-100 dark:bg-slate-800/50 rounded-2xl text-[10px] font-black text-slate-400">
                            기간 내 주차 정보 없음
                        </div>
                    )}
                </div>
            </div>
            )}

            {/* Quick Summary Stats Row */}
            {attendanceView === 'weekly' && (
            <div className="grid grid-cols-2 lg:grid-cols-4 gap-4 px-1">
                <div className="bg-white dark:bg-slate-800/40 p-6 rounded-2xl border border-slate-100 dark:border-slate-800/50 shadow-sm flex items-center justify-between group hover:border-[var(--groo-seed-stroke-brand-weak)] transition-all">
                    <div>
                        <p className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest mb-1">선택 주차 대상</p>
                        <h4 className="text-3xl font-black text-slate-900 dark:text-white tracking-tighter">{selectedWeekMetrics?.totalPeople ?? 0}</h4>
                    </div>
                    <div className="w-12 h-12 rounded-2xl bg-slate-50 dark:bg-slate-700/50 flex items-center justify-center text-slate-400 group-hover:bg-groo-500 group-hover:text-white transition-all">
                        <Users className="w-6 h-6" />
                    </div>
                </div>
                <div className="bg-white dark:bg-slate-800/40 p-6 rounded-2xl border border-slate-100 dark:border-slate-800/50 shadow-sm flex items-center justify-between group hover:border-[var(--groo-seed-stroke-positive-weak)] transition-all">
                    <div>
                        <p className="text-[10px] font-black text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)] uppercase tracking-widest mb-1">금주 출석</p>
                        <h4 className="text-3xl font-black text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)] tracking-tighter">
                            {selectedWeekMetrics?.presentPeople ?? 0}
                        </h4>
                    </div>
                    <div className="w-12 h-12 rounded-2xl bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] flex items-center justify-center text-[var(--groo-seed-fg-positive)] group-hover:bg-[var(--groo-seed-bg-positive-solid)] group-hover:text-white transition-all">
                        <CheckCircle2 className="w-6 h-6" />
                    </div>
                </div>
                <div className="bg-white dark:bg-slate-800/40 p-6 rounded-2xl border border-slate-100 dark:border-slate-800/50 shadow-sm flex items-center justify-between group hover:border-rose-500/30 transition-all">
                    <div>
                        <p className="text-[10px] font-black text-rose-600 dark:text-rose-400 uppercase tracking-widest mb-1">금주 결석</p>
                        <h4 className="text-3xl font-black text-rose-600 dark:text-rose-400 tracking-tighter">
                            {selectedWeekMetrics?.absentPeople ?? 0}
                        </h4>
                    </div>
                    <div className="w-12 h-12 rounded-2xl bg-rose-50 dark:bg-rose-500/10 flex items-center justify-center text-rose-500 group-hover:bg-rose-500 group-hover:text-white transition-all">
                        <XCircle className="w-6 h-6" />
                    </div>
                </div>
                <div className="bg-[var(--groo-seed-bg-brand-weak)] dark:bg-[var(--groo-seed-bg-brand-weak)] border border-[var(--groo-seed-stroke-brand-weak)] p-6 rounded-2xl shadow-sm flex items-center justify-between group">
                    <div>
                        <p className="text-[10px] font-black text-[var(--groo-seed-fg-brand-contrast)] dark:text-[var(--groo-seed-fg-brand-contrast)] uppercase tracking-widest mb-1">선택 주차 출석률</p>
                        <h4 className="text-3xl font-black text-[var(--groo-seed-fg-brand-contrast)] dark:text-[var(--groo-seed-fg-brand-contrast)] tracking-tighter">
                            {selectedWeekMetrics?.rate === null || selectedWeekMetrics?.rate === undefined ? '-' : `${selectedWeekMetrics.rate}%`}
                        </h4>
                    </div>
                    <div className="w-12 h-12 rounded-2xl bg-white/70 dark:bg-slate-900/40 flex items-center justify-center text-[var(--groo-seed-fg-brand-contrast)] dark:text-[var(--groo-seed-fg-brand-contrast)]">
                        <TrendingUp className="w-6 h-6" />
                    </div>
                </div>
            </div>
            )}

            <div className="grid grid-cols-1 xl:grid-cols-12 gap-8 mt-4 px-1">
                {/* Main Content Column (Left/Center) */}
                <div className={cn("space-y-8", attendanceView === 'insights' ? "hidden" : "xl:col-span-8")}>
                    {loading ? (
                        <div className="h-64 flex flex-col items-center justify-center bg-white dark:bg-slate-800/40 rounded-2xl border border-slate-100 dark:border-slate-800/50">
                            <Loader2 className="w-8 h-8 text-groo-600 animate-spin" />
                            <p className="text-xs font-bold text-slate-400 mt-4 uppercase tracking-widest">데이터 동기화 중...</p>
                        </div>
                    ) : (
                        <>
                            <div className="bg-white dark:bg-slate-800/40 p-8 rounded-3xl border border-slate-100 dark:border-slate-800/50 shadow-sm space-y-8 relative overflow-hidden">
                                <div className="flex items-center justify-between relative z-10">
                                    <div className="flex items-center gap-2">
                                        <TrendingUp className="w-5 h-5 text-groo-500" />
                                        <h3 className="text-xl font-black text-slate-900 dark:text-white tracking-tight">주차별 출석 변화</h3>
                                    </div>
                                    <div className="flex items-center gap-3">
                                        <div className="flex items-center gap-1 bg-slate-50 dark:bg-slate-900/50 p-1 rounded-xl border border-slate-100 dark:border-slate-800/50">
                                            <button
                                                onClick={prevMonth}
                                                className="p-1 px-2 hover:bg-white dark:hover:bg-slate-800 rounded-lg transition-all text-slate-400 hover:text-groo-600"
                                                title="이전 달"
                                            >
                                                <ChevronLeft className="w-4 h-4" />
                                            </button>
                                            <button
                                                onClick={nextMonth}
                                                disabled={selectedYear === new Date().getFullYear() && selectedMonth === new Date().getMonth() + 1}
                                                className="p-1 px-2 hover:bg-white dark:hover:bg-slate-800 rounded-lg transition-all text-slate-400 hover:text-groo-600 disabled:opacity-20 disabled:hover:text-slate-400"
                                                title="다음 달"
                                            >
                                                <ChevronRight className="w-4 h-4" />
                                            </button>
                                        </div>
                                        <p className="text-[10px] font-bold text-slate-400 uppercase tracking-widest hidden sm:block">Trend</p>
                                    </div>
                                </div>

                                <div className="relative mt-4 flex h-56 items-center justify-center">
                                    {isTrendLoading ? (
                                        <div className="flex flex-col items-center gap-3">
                                            <Loader2 className="w-8 h-8 text-groo-500 animate-spin opacity-50" />
                                            <p className="text-[10px] font-black text-slate-400 animate-pulse uppercase tracking-widest">분석 중...</p>
                                        </div>
                                    ) : weeklyTrendData.length === 0 ? (
                                        <div className="flex flex-col items-center gap-2 opacity-40">
                                            <CalendarDays className="w-10 h-10 text-slate-400" />
                                            <p className="text-sm font-bold text-slate-500">선택한 월의 출석 데이터가 없습니다.</p>
                                        </div>
                                    ) : (
                                        <>
                                            {/* Y-Axis Scale & Grids */}
                                            <div className="absolute inset-x-0 top-0 bottom-8 flex flex-col justify-between pointer-events-none pr-2">
                                                {[100, 75, 50, 25, 0].map((tick) => (
                                                    <div key={tick} className="w-full flex items-center gap-3 group/grid">
                                                        <span className="text-[9px] font-black text-slate-300 dark:text-slate-600 w-6 text-right transition-colors group-hover/grid:text-[var(--groo-seed-fg-positive)]">{tick}%</span>
                                                        <div className="flex-1 h-[1px] bg-slate-100 dark:bg-slate-800/50 relative">
                                                            <div className="absolute inset-0 bg-[var(--groo-seed-bg-positive-weak)] opacity-0 group-hover/grid:opacity-100 transition-opacity" />
                                                        </div>
                                                    </div>
                                                ))}
                                            </div>

                                            <div className="absolute inset-x-0 top-0 bottom-0 flex justify-between gap-4 pl-10 pr-4">
                                                {weeklyTrendData.map((data, idx) => (
                                                    <div
                                                        key={idx}
                                                        className={cn(
                                                            "group grid flex-1 cursor-pointer grid-rows-[1fr_2rem] items-stretch justify-items-center transition-all",
                                                            selectedWeekId === data.id
                                                                ? "scale-[1.03]"
                                                                : "opacity-70 hover:opacity-100 hover:scale-[1.02]"
                                                        )}
                                                        onClick={() => setSelectedWeekId(data.id)}
                                                    >
                                                        <div className="relative row-start-1 h-full w-full">
                                                            {/* Bar BG */}
                                                            <div className={cn(
                                                                "absolute inset-y-0 left-1/2 w-3 -translate-x-1/2 rounded-full transition-colors sm:w-5",
                                                                data.hasError
                                                                    ? "bg-rose-100 ring-2 ring-rose-200/70 dark:bg-rose-900/30 dark:ring-rose-500/25"
                                                                    : selectedWeekId === data.id
                                                                    ? "bg-[var(--groo-seed-bg-positive-weak)] ring-2 ring-[var(--groo-seed-stroke-positive-weak)]"
                                                                    : "bg-slate-100 dark:bg-slate-800/50"
                                                            )} />
                                                            {/* Bar Fill */}
                                                            <div
                                                                className={cn(
                                                                    "absolute bottom-0 left-1/2 z-10 w-3 -translate-x-1/2 rounded-full transition-all duration-1000 ease-out sm:w-5",
                                                                    data.hasError
                                                                        ? "bg-rose-400/60 dark:bg-rose-500/60"
                                                                        : selectedWeekId === data.id
                                                                        ? "bg-[var(--groo-seed-bg-positive-solid)] shadow-[0_0_14px_rgba(22,135,122,0.25)]"
                                                                        : "bg-[var(--groo-seed-bg-positive-solid)]/70 group-hover:bg-[var(--groo-seed-bg-positive-solid-pressed)]"
                                                                )}
                                                                style={{ height: `${(data.present / (data.total || 1)) * 100}%` }}
                                                            >
                                                                <div className="absolute top-1.5 inset-x-0 h-1 bg-white/20 rounded-full mx-1" />
                                                                {/* Number Label */}
                                                                <div className={cn(
                                                                    "absolute left-1/2 -translate-x-1/2 text-[10px] font-black",
                                                                    selectedWeekId === data.id
                                                                        ? "-top-6 text-[var(--groo-seed-fg-positive)]"
                                                                        : "-top-6 text-[var(--groo-seed-fg-positive)]"
                                                                )}>
                                                                    {data.hasError ? '!' : data.present}
                                                                </div>
                                                                {/* Tooltip */}
                                                                <div className="absolute -top-10 left-1/2 -translate-x-1/2 opacity-0 group-hover:opacity-100 transition-all bg-slate-900 dark:bg-slate-700 text-white text-[10px] font-black px-2.5 py-1.5 rounded-xl z-20 whitespace-nowrap shadow-xl pointer-events-none">
                                                                    {data.hasError ? '계산 실패' : `${data.present}명 / ${data.total}명`}
                                                                </div>
                                                            </div>
                                                        </div>
                                                        <span className={cn(
                                                            "relative row-start-2 self-end rounded-full px-2 py-1 text-[10px] font-black transition-colors",
                                                            selectedWeekId === data.id
                                                                ? "bg-[var(--groo-seed-bg-positive-solid)] text-white shadow-sm"
                                                                : "text-slate-400 group-hover:text-[var(--groo-seed-fg-positive)]"
                                                        )}>
                                                            {selectedWeekId === data.id && (
                                                                <span className="absolute -top-1 left-1/2 h-1.5 w-1.5 -translate-x-1/2 rounded-full bg-[var(--groo-seed-bg-positive-solid)] ring-2 ring-white dark:ring-slate-900" />
                                                            )}
                                                            {data.date}
                                                        </span>
                                                    </div>
                                                ))}
                                            </div>
                                        </>
                                    )}
                                </div>
                            </div>

                            {/* Overall Progress - Segmented Bars */}
                            <div className="bg-white dark:bg-slate-800/40 p-8 rounded-3xl border border-slate-100 dark:border-slate-800/50 shadow-sm space-y-8">
                                <div className="flex items-center justify-between gap-3">
                                    <div className="flex items-center gap-2">
                                        <BarChart3 className="w-5 h-5 text-groo-500" />
                                        <h3 className="text-xl font-black text-slate-900 dark:text-white tracking-tight">전체 조별 출석 현황</h3>
                                    </div>
                                    <div className="flex items-center gap-2">
                                        {isDetailExpanded && groupStats.some((group) => group.total === 0) && (
                                            <button
                                                type="button"
                                                onClick={loadMissingGroupRosters}
                                                className="rounded-xl bg-slate-50 px-4 py-2 text-[11px] font-black text-slate-700 transition-all hover:bg-slate-100 dark:bg-slate-800 dark:text-slate-200"
                                            >
                                                미제출 조명단 한 번에 불러오기
                                            </button>
                                        )}
                                        <button
                                            onClick={() => setIsDetailExpanded(!isDetailExpanded)}
                                            className="text-[11px] font-black text-groo-600 dark:text-groo-400 hover:scale-105 transition-all bg-groo-50 dark:bg-groo-500/10 px-4 py-2 rounded-xl"
                                        >
                                            {isDetailExpanded ? '요약 보기' : '상세 명단 보기'}
                                        </button>
                                    </div>
                                </div>

                                <div className="space-y-6">
                                    {groupStats.length === 0 ? (
                                        <div className="flex flex-col items-center justify-center py-12 gap-3 opacity-40">
                                            <AlertCircle className="w-8 h-8 text-slate-400" />
                                            <p className="text-sm font-bold text-slate-500">선택된 주차의 출석 데이터가 없습니다.</p>
                                        </div>
                                    ) : isDetailExpanded ? (
                                        <div className="space-y-10">
                                            {groupStats.map(gs => {
                                                const groupMembers = attendanceData.filter(a => a.group === gs.name);
                                                const unlinkedWarning = unlinkedAttendanceGroups.find((warning) => warning.groupName === gs.name);
                                                const adminMembers = groupMembers.filter((member) => member.included !== false);
                                                const isSubmittedConflictIgnored = ignoredSubmissionConflictKeys.has(getSubmissionConflictKey(gs.name));
                                                const conflictMembers = isSubmittedConflictIgnored
                                                    ? []
                                                    : groupMembers.filter((member) => member.hasSubmissionConflict);
                                                const submittedMembers = groupMembers.filter((member) => (
                                                    member.submittedStatus ||
                                                    member.hasSubmissionConflict
                                                ));
                                                const groupConflictLoading = snapshotEditLoadingId === `group-submission:${gs.name}`;
                                                return (
                                                    <div key={gs.name} className="space-y-4">
                                                        <div className="flex items-center justify-between border-l-4 border-groo-500 pl-4 py-1">
                                                            <div className="flex items-center gap-2">
                                                                <h4 className="font-black text-slate-900 dark:text-white uppercase tracking-tight">{gs.name}</h4>
                                                                {unlinkedWarning && (
                                                                    <span className="rounded-full bg-rose-50 px-2 py-0.5 text-[9px] font-black text-rose-600 ring-1 ring-rose-100 dark:bg-rose-500/10 dark:text-rose-300 dark:ring-rose-500/20">
                                                                        성도 연결 안 된 출석 {unlinkedWarning.count}건
                                                                    </span>
                                                                )}
                                                                {conflictMembers.length > 0 && (
                                                                    <span className="rounded-full bg-amber-50 px-2 py-0.5 text-[9px] font-black text-amber-600 dark:bg-amber-500/10 dark:text-amber-300">
                                                                        조장 제출 확인 필요 {conflictMembers.length}
                                                                    </span>
                                                                )}
                                                                {(gs.outOfPeriodTotal || 0) > 0 && (
                                                                    <span className="rounded-full bg-sky-50 px-2 py-0.5 text-[9px] font-black text-sky-600 ring-1 ring-sky-100 dark:bg-sky-500/10 dark:text-sky-300 dark:ring-sky-500/20">
                                                                        기간 밖 기록 {gs.outOfPeriodPresent || 0}/{gs.outOfPeriodTotal}
                                                                    </span>
                                                                )}
                                                            </div>
                                                            <div className="text-[10px] font-bold text-slate-400">
                                                                출석: <span className="text-groo-600">{gs.present}</span> / 전체: {gs.total}
                                                            </div>
                                                        </div>
                                                        {unlinkedWarning && (
                                                            <div className="rounded-2xl border border-rose-100 bg-rose-50/70 px-4 py-3 text-[11px] font-bold text-rose-700 dark:border-rose-500/20 dark:bg-rose-500/10 dark:text-rose-200">
                                                                이 조에는 과거 출석 기록이 있지만 성도/person과 연결되지 않은 row가 있습니다. 정상 명단으로 자동 복원할 수 없으므로 운영 반영 전 데이터 정리 대상입니다.
                                                            </div>
                                                        )}
                                                        <div className="flex flex-wrap gap-2">
                                                            {adminMembers.map(m => (
                                                                <button
                                                                    type="button"
                                                                    key={m.snapshotMemberId || m.id}
                                                                    onClick={() => toggleSnapshotMemberAttendance(m)}
                                                                    className={cn(
                                                                        "group/member relative px-3 py-1.5 rounded-xl border flex items-center gap-1.5 transition-all text-[11px] font-bold hover:-translate-y-0.5 hover:shadow-sm",
                                                                        m.status === 'present' || m.status === 'late'
                                                                            ? "bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] border-[var(--groo-seed-stroke-positive-weak)] dark:border-[var(--groo-seed-stroke-positive-weak)] text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)]"
                                                                            : "bg-slate-50 dark:bg-slate-800/30 border-slate-100 dark:border-slate-700/50 text-slate-400",
                                                                        m.hasSubmissionConflict && "ring-1 ring-amber-200"
                                                                    )}
                                                                >
                                                                    {m.status === 'present' || m.status === 'late' ? (
                                                                        <CheckCircle2 className="w-3 h-3" />
                                                                    ) : (
                                                                        <XCircle className="w-3 h-3" />
                                                                    )}
                                                                    <span>{m.name}</span>
                                                                    {m.hasSubmissionConflict && (
                                                                        <span className="h-1.5 w-1.5 rounded-full bg-amber-400" title="조장 제출값과 다름" />
                                                                    )}
                                                                    {m.isOutOfPeriodRecord && (
                                                                        <span className="rounded-full bg-sky-100 px-1.5 py-0.5 text-[8px] font-black text-sky-700 dark:bg-sky-500/15 dark:text-sky-200">
                                                                            기간 밖
                                                                        </span>
                                                                    )}
                                                                    {m.snapshotMemberId && m.included !== false && (
                                                                        <span
                                                                            role="button"
                                                                            tabIndex={0}
                                                                            onClick={(event) => {
                                                                                event.stopPropagation();
                                                                                excludeSnapshotMember(m.snapshotMemberId!, m.name);
                                                                            }}
                                                                            onKeyDown={(event) => {
                                                                                if (event.key === 'Enter' || event.key === ' ') {
                                                                                    event.preventDefault();
                                                                                    event.stopPropagation();
                                                                                    excludeSnapshotMember(m.snapshotMemberId!, m.name);
                                                                                }
                                                                            }}
                                                                            className="absolute -right-1.5 -top-1.5 hidden h-4 w-4 items-center justify-center rounded-full bg-rose-500 text-[10px] font-black text-white shadow-sm group-hover/member:flex"
                                                                            title="이 주차 출석 대상에서 제외"
                                                                        >
                                                                            ×
                                                                        </span>
                                                                    )}
                                                                    {(snapshotEditLoadingId === m.snapshotMemberId || snapshotEditLoadingId === `attendance:${m.id}`) && (
                                                                        <span className="absolute inset-0 rounded-xl bg-white/60 dark:bg-slate-900/60" />
                                                                    )}
                                                                </button>
                                                            ))}
                                                            <button
                                                                type="button"
                                                                onClick={() => {
                                                                    const group = attendanceGroups.find((item) => item.name === gs.name);
                                                                    openAddSnapshotMemberModal(group?.id || null);
                                                                }}
                                                                className="px-3 py-1.5 rounded-xl border border-dashed border-groo-200 bg-groo-50/40 text-[11px] font-black text-groo-600 hover:bg-groo-50 dark:border-groo-500/30 dark:bg-groo-500/10 dark:text-groo-300"
                                                            >
                                                                + 성도 추가
                                                            </button>
                                                            {adminMembers.length === 0 && (() => {
                                                                const group = attendanceGroups.find((item) => item.name === gs.name);
                                                                if (!group) return null;
                                                                return (
                                                                    <button
                                                                        type="button"
                                                                        onClick={() => loadGroupRoster(group.id, group.name)}
                                                                        className="px-3 py-1.5 rounded-xl border border-dashed border-slate-200 bg-slate-50 text-[11px] font-black text-slate-600 hover:bg-slate-100 dark:border-slate-700 dark:bg-slate-800/60 dark:text-slate-300"
                                                                    >
                                                                        조명단 불러오기
                                                                    </button>
                                                                );
                                                            })()}
                                                        </div>
                                                        {conflictMembers.length > 0 && (
                                                            <div className="rounded-3xl border border-amber-100 bg-amber-50/60 p-4 shadow-sm dark:border-amber-500/20 dark:bg-amber-500/10">
                                                                <div className="mb-4 flex flex-wrap items-start justify-between gap-3">
                                                                    <div className="space-y-1">
                                                                        <div className="flex flex-wrap items-center gap-2">
                                                                            <p className="text-sm font-black text-slate-900 dark:text-white">
                                                                                조장 제출본과 관리자 화면이 다릅니다
                                                                            </p>
                                                                            <span className="rounded-full bg-white px-2 py-0.5 text-[9px] font-black text-amber-700 shadow-sm ring-1 ring-amber-100 dark:bg-slate-950/60 dark:text-amber-200 dark:ring-amber-500/20">
                                                                                확인 필요 {conflictMembers.length}명
                                                                            </span>
                                                                        </div>
                                                                        <p className="text-[11px] font-bold text-slate-500 dark:text-slate-400">
                                                                            위 명단은 현재 관리자 화면입니다. 아래 조장 제출본을 보고 이 조의 출석부를 어떻게 처리할지 선택하세요.
                                                                        </p>
                                                                    </div>
                                                                    <div className="flex flex-wrap items-center gap-2">
                                                                        <button
                                                                            type="button"
                                                                            onClick={() => applySubmittedStatusesForGroup(gs.name, submittedMembers)}
                                                                            disabled={groupConflictLoading}
                                                                            className="rounded-2xl bg-slate-900 px-4 py-2 text-[11px] font-black text-white shadow-sm transition-all hover:-translate-y-0.5 hover:bg-slate-800 disabled:cursor-wait disabled:opacity-60 dark:bg-white dark:text-slate-950 dark:hover:bg-slate-100"
                                                                        >
                                                                            {groupConflictLoading ? '처리 중...' : '덮어쓰기'}
                                                                        </button>
                                                                        <button
                                                                            type="button"
                                                                            onClick={() => mergeSubmittedStatusesForGroup(gs.name, submittedMembers)}
                                                                            disabled={groupConflictLoading}
                                                                            className="rounded-2xl bg-white px-4 py-2 text-[11px] font-black text-groo-600 shadow-sm ring-1 ring-groo-100 transition-all hover:-translate-y-0.5 hover:bg-groo-50 disabled:cursor-wait disabled:opacity-60 dark:bg-slate-950/70 dark:text-groo-300 dark:ring-groo-500/20"
                                                                        >
                                                                            병합하기
                                                                        </button>
                                                                        <button
                                                                            type="button"
                                                                            onClick={() => keepAdminAttendanceForGroup(gs.name)}
                                                                            className="rounded-2xl bg-white/80 px-4 py-2 text-[11px] font-black text-slate-500 shadow-sm ring-1 ring-slate-100 transition-all hover:-translate-y-0.5 hover:bg-white dark:bg-slate-950/50 dark:text-slate-300 dark:ring-slate-800"
                                                                        >
                                                                            관리자 화면 유지
                                                                        </button>
                                                                    </div>
                                                                </div>

                                                                <div className="rounded-2xl border border-white bg-white/90 p-4 dark:border-slate-800 dark:bg-slate-950/50">
                                                                    <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
                                                                        <div>
                                                                            <p className="text-[11px] font-black text-slate-700 dark:text-slate-200">조장 제출본</p>
                                                                            <p className="mt-0.5 text-[10px] font-bold text-slate-400">
                                                                                앱에서 조장이 제출한 이 조의 출석부 전체입니다.
                                                                            </p>
                                                                        </div>
                                                                        <span className="rounded-full bg-slate-100 px-2.5 py-1 text-[10px] font-black text-slate-500 dark:bg-slate-800 dark:text-slate-300">
                                                                            {submittedMembers.length}명
                                                                        </span>
                                                                    </div>
                                                                    <div className="flex flex-wrap gap-1.5">
                                                                        {submittedMembers.map((member) => {
                                                                            const isSubmittedPresent = member.submittedStatus === 'present' || member.submittedStatus === 'late';
                                                                            return (
                                                                                <span
                                                                                    key={`submitted-${member.snapshotMemberId || member.id}`}
                                                                                    className={cn(
                                                                                        "inline-flex items-center gap-1 rounded-full px-2.5 py-1 text-[10px] font-black",
                                                                                        isSubmittedPresent
                                                                                            ? "bg-[var(--groo-seed-bg-positive-weak)] text-[var(--groo-seed-fg-positive-contrast)] ring-1 ring-[var(--groo-seed-stroke-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] dark:text-[var(--groo-seed-fg-positive)] dark:ring-[var(--groo-seed-stroke-positive-weak)]"
                                                                                            : "bg-slate-100 text-slate-500 ring-1 ring-slate-200 dark:bg-slate-800 dark:text-slate-300 dark:ring-slate-700",
                                                                                        member.included === false && "ring-amber-300 dark:ring-amber-500/40"
                                                                                    )}
                                                                                >
                                                                                    {isSubmittedPresent ? (
                                                                                        <CheckCircle2 className="h-3 w-3" />
                                                                                    ) : (
                                                                                        <XCircle className="h-3 w-3" />
                                                                                    )}
                                                                                    {member.name}
                                                                                    <span className="text-[9px] opacity-60">
                                                                                        {getCompactAttendanceLabel(member.submittedStatus)}
                                                                                    </span>
                                                                                </span>
                                                                            );
                                                                        })}
                                                                    </div>
                                                                </div>

                                                                <div className="mt-3 grid gap-2 text-[10px] font-bold text-slate-500 dark:text-slate-400 md:grid-cols-3">
                                                                    <p><span className="font-black text-slate-700 dark:text-slate-200">덮어쓰기</span> 조장 제출본을 이 조의 관리자 확정값으로 적용</p>
                                                                    <p><span className="font-black text-slate-700 dark:text-slate-200">병합하기</span> 관리자 화면은 유지하고 조장이 제출한 추가 인원만 반영</p>
                                                                    <p><span className="font-black text-slate-700 dark:text-slate-200">관리자 화면 유지</span> 조장 제출본을 리포트에 반영하지 않음</p>
                                                                </div>
                                                            </div>
                                                        )}
                                                    </div>
                                                );
                                            })}
                                        </div>
                                    ) : (
                                        groupStats.map(gs => {
                                            const rate = getGroupAttendanceRate(gs);
                                            return (
                                                <div key={gs.name} className="group/bar relative">
                                                    <div className="flex items-end justify-between mb-3">
                                                        <span className="text-xs font-black text-slate-700 dark:text-slate-300 group-hover/bar:text-groo-500 transition-colors uppercase tracking-widest flex items-center gap-2">
                                                            {gs.name}
                                                            {rate !== null && rate >= 90 && <Trophy className="w-3.5 h-3.5 text-amber-500" />}
                                                            {(gs.outOfPeriodTotal || 0) > 0 && (
                                                                <span className="rounded-full bg-sky-50 px-2 py-0.5 text-[9px] font-black tracking-normal text-sky-600 ring-1 ring-sky-100 dark:bg-sky-500/10 dark:text-sky-300 dark:ring-sky-500/20">
                                                                    기간 밖 {gs.outOfPeriodPresent || 0}/{gs.outOfPeriodTotal}
                                                                </span>
                                                            )}
                                                        </span>
                                                        <span className="text-[10px] font-black text-slate-400 tracking-tight">
                                                            <span className="text-slate-900 dark:text-white text-sm mr-1">{gs.present}</span>/ {gs.total} 명 ({rate === null ? '-' : `${rate}%`})
                                                        </span>
                                                    </div>
                                                    <div className="flex gap-1 h-3">
                                                        {gs.total === 0 ? (
                                                            <div className="h-full flex-1 rounded-sm bg-slate-100 dark:bg-slate-800/50" />
                                                        ) : Array.from({ length: gs.total }).map((_, i) => (
                                                            <div
                                                                key={i}
                                                                className={cn(
                                                                    "flex-1 rounded-sm transition-all duration-500",
                                                                    i < gs.present
                                                                        ? (rate !== null && rate > 80 ? "bg-[var(--groo-seed-bg-positive-solid)] shadow-[0_0_8px_rgba(22,135,122,0.25)]" :
                                                                            rate !== null && rate > 50 ? "bg-[var(--groo-seed-bg-positive-solid)] shadow-[0_0_8px_rgba(22,135,122,0.25)]" :
                                                                                "bg-rose-500 shadow-[0_0_8px_rgba(244,63,94,0.3)]")
                                                                        : "bg-slate-100 dark:bg-slate-800/50"
                                                                )}
                                                            />
                                                        ))}
                                                    </div>
                                                </div>
                                            );
                                        })
                                    )}
                                </div>
                            </div>
                        </>
                    )}
                </div>

	                {attendanceView === 'weekly' && (
	                    <aside className="xl:col-span-4 space-y-4">
	                        <div className="sticky top-40 space-y-4">
	                            <div className="rounded-3xl border border-slate-200 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
	                                <div className="mb-4 flex items-center justify-between">
	                                    <div>
	                                        <p className="text-[10px] font-black uppercase tracking-[0.2em] text-[var(--groo-seed-fg-brand-contrast)]">리포트</p>
                                        <h3 className="mt-1 text-lg font-black text-slate-900 dark:text-white">리포트 추출</h3>
                                    </div>
	                                    <Download className="h-5 w-5 text-[var(--groo-seed-fg-brand-contrast)]" />
                                </div>
                                <p className="mb-4 text-[11px] font-bold leading-5 text-slate-500 dark:text-slate-400">
                                    선택한 기간의 출석 기록을 엑셀로 생성합니다.
                                </p>
	                                <button data-groo-variant="brandSolid"
                                    type="button"
                                    onClick={downloadExcel}
	                                    className="w-full rounded-2xl px-4 py-3 text-xs font-black shadow-sm transition-all"
                                >
	                                    기간 선택 후 다운로드
	                                </button>
	                            </div>

	                            <div className="rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
	                                <div className="mb-4 flex items-center gap-3">
	                                    <div className="flex h-10 w-10 items-center justify-center rounded-2xl bg-groo-50 text-groo-600 dark:bg-groo-500/10 dark:text-groo-300">
	                                        <AlertCircle className="h-5 w-5" />
	                                    </div>
	                                    <div>
	                                        <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">출석 대상 변화</p>
	                                        <h3 className="mt-1 text-lg font-black text-slate-900 dark:text-white">이번 주 출석 대상 안내</h3>
	                                    </div>
	                                </div>

	                                {targetExplanation.length > 0 ? (
	                                    <div className="space-y-2">
	                                        {targetExplanation.map((item) => (
	                                            <div
	                                                key={item}
	                                                className="rounded-2xl bg-groo-50 px-4 py-3 text-[11px] font-black leading-5 text-groo-700 ring-1 ring-groo-100 dark:bg-groo-500/10 dark:text-groo-200 dark:ring-groo-500/20"
	                                            >
	                                                {item}
	                                            </div>
	                                        ))}
	                                    </div>
	                                ) : (
	                                    <div className="rounded-2xl bg-slate-50 px-4 py-4 text-[11px] font-bold leading-5 text-slate-500 dark:bg-slate-950/40 dark:text-slate-400">
	                                        이번 주 출석 대상은 지난 주와 동일합니다.
	                                    </div>
	                                )}
	                            </div>

	                            <div className="rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
	                                <div className="mb-4 flex items-center justify-between">
	                                    <div>
	                                        <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">모임 여부</p>
	                                        <h3 className="mt-1 text-lg font-black text-slate-900 dark:text-white">모임없는 날</h3>
	                                    </div>
	                                    <div className={cn(
	                                        "flex h-10 w-10 items-center justify-center rounded-2xl",
	                                        selectedWeekNoMeetingReason !== null
	                                            ? "bg-slate-100 text-slate-500 dark:bg-slate-800 dark:text-slate-300"
	                                            : !selectedWeekHasSubmittedAttendance
	                                            ? "bg-amber-50 text-amber-600 dark:bg-amber-500/10 dark:text-amber-300"
	                                            : "bg-[var(--groo-seed-bg-positive-weak)] text-[var(--groo-seed-fg-positive)] dark:bg-[var(--groo-seed-bg-positive-weak)] dark:text-[var(--groo-seed-fg-positive)]"
	                                    )}>
	                                        <CalendarDays className="h-5 w-5" />
	                                    </div>
	                                </div>

	                                <div className="rounded-2xl bg-slate-50 p-4 dark:bg-slate-950/40">
	                                    <p className="text-xs font-black text-slate-900 dark:text-white">
	                                        {selectedWeekNoMeetingReason !== null
	                                            ? '모임없는 날로 지정됨'
	                                            : selectedWeekHasSubmittedAttendance
	                                            ? '출석 기록이 있는 주차'
	                                            : '아직 출석 제출 없음'}
	                                    </p>
	                                    <p className="mt-1 text-[11px] font-bold leading-5 text-slate-500 dark:text-slate-400">
	                                        {selectedWeekNoMeetingReason !== null
	                                            ? `사유: ${selectedWeekNoMeetingReason || '모임 없음'}`
	                                            : selectedWeekHasSubmittedAttendance
	                                            ? '이미 출석 기록이 있어 모임없는 날로 바꿀 수 없습니다.'
	                                            : '실제 모임이 없었던 주차만 모임없는 날로 지정하세요.'}
	                                    </p>
	                                </div>

	                                <div className="mt-4">
	                                    {selectedWeekNoMeetingReason !== null ? (
	                                        <button
	                                            type="button"
	                                            onClick={cancelSelectedWeekNoMeetingDay}
	                                            disabled={isNoMeetingMutationLoading}
	                                            className="w-full rounded-2xl bg-white px-4 py-3 text-xs font-black text-slate-700 shadow-sm ring-1 ring-slate-200 transition-all hover:bg-slate-50 disabled:cursor-wait disabled:opacity-60 dark:bg-slate-950/50 dark:text-slate-200 dark:ring-slate-800 dark:hover:bg-slate-900"
	                                        >
	                                            {isNoMeetingMutationLoading ? '처리 중...' : '모임없는 날 지정 취소'}
	                                        </button>
	                                    ) : (
	                                        <button data-groo-variant="brandSolid"
	                                            type="button"
	                                            onClick={markSelectedWeekAsNoMeetingDay}
	                                            disabled={isNoMeetingMutationLoading || selectedWeekHasSubmittedAttendance}
	                                            className="w-full rounded-2xl px-4 py-3 text-xs font-black shadow-sm transition-all disabled:cursor-not-allowed"
	                                        >
	                                            {isNoMeetingMutationLoading
	                                                ? '처리 중...'
	                                                : selectedWeekHasSubmittedAttendance
	                                                ? '출석 기록이 있어 지정 불가'
	                                                : '모임없는 날로 지정'}
	                                        </button>
	                                    )}
	                                </div>
	                            </div>
	                        </div>
	                    </aside>
	                )}

                {/* Sidebar Column (Right) */}
                <div className={cn("space-y-6", attendanceView === 'weekly' ? "hidden" : "xl:col-span-12")}>
                    <div className="relative overflow-hidden rounded-[2rem] border border-slate-100 bg-white p-8 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
                        <div className="absolute top-0 right-0 w-48 h-48 bg-groo-500/5 rounded-full -mr-24 -mt-24 blur-3xl" />

                        <div className="relative mb-8 flex flex-col gap-5 lg:flex-row lg:items-start lg:justify-between">
                            <div>
                                <p className="text-[10px] font-black text-groo-500 uppercase tracking-[0.2em]">Attendance Insights</p>
                                <h3 className="mt-1 text-2xl font-black tracking-tight text-slate-900 dark:text-white">인사이트 리포트</h3>
                                <p className="mt-2 max-w-2xl text-xs font-bold leading-5 text-slate-500 dark:text-slate-400">
                                    선택 기간 중 출석 대상이었던 실제 성도 기준으로 우수 출석, 조별 흐름, 돌봄 필요 대상을 요약합니다.
                                </p>
                                <div className="mt-4 flex flex-wrap items-center gap-2">
                                    <span className="inline-flex items-center gap-1.5 rounded-2xl bg-slate-50 px-3 py-2 text-[11px] font-black text-slate-600 ring-1 ring-slate-100 dark:bg-slate-950/40 dark:text-slate-300 dark:ring-slate-800">
                                        <ChurchIcon className="h-3.5 w-3.5 text-groo-500" />
                                        {selectedChurchName}
                                    </span>
                                    <span className="inline-flex items-center gap-1.5 rounded-2xl bg-slate-50 px-3 py-2 text-[11px] font-black text-slate-600 ring-1 ring-slate-100 dark:bg-slate-950/40 dark:text-slate-300 dark:ring-slate-800">
                                        <Layers className="h-3.5 w-3.5 text-groo-500" />
                                        {selectedDepartmentName}
                                    </span>
                                    <span className="inline-flex items-center gap-1.5 rounded-2xl bg-groo-50 px-3 py-2 text-[11px] font-black text-groo-700 ring-1 ring-groo-100 dark:bg-groo-500/10 dark:text-groo-200 dark:ring-groo-500/20">
                                        <CalendarDays className="h-3.5 w-3.5" />
                                        {insightPeriodLabel}
                                    </span>
                                </div>
                            </div>

                            <div className="flex shrink-0 flex-wrap items-center gap-2 lg:justify-end">
                                <div className="flex items-center gap-1 rounded-2xl border border-slate-200 bg-slate-50 p-1 shadow-sm dark:border-slate-800 dark:bg-slate-900/60">
                                    <button
                                        onClick={() => setStatsPeriod('quarter')}
                                        className={cn(
                                            "rounded-xl px-4 py-2 text-[10px] font-black transition-all",
                                            statsPeriod === 'quarter'
                                                ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] shadow-sm ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                                : "text-slate-500 hover:text-slate-700 dark:hover:text-slate-200"
                                        )}
                                    >
                                        분기
                                    </button>
                                    <button
                                        onClick={() => setStatsPeriod('year')}
                                        className={cn(
                                            "rounded-xl px-4 py-2 text-[10px] font-black transition-all",
                                            statsPeriod === 'year'
                                                ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] shadow-sm ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                                : "text-slate-500 hover:text-slate-700 dark:hover:text-slate-200"
                                        )}
                                    >
                                        년도
                                    </button>
                                </div>

                                <select
                                    value={insightYear}
                                    onChange={(e) => setInsightYear(parseInt(e.target.value))}
                                    className="rounded-2xl border border-slate-100 bg-slate-50 px-4 py-2.5 text-xs font-black text-slate-600 outline-none transition-all focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] dark:border-slate-800 dark:bg-slate-800/50 dark:text-slate-300"
                                >
                                    {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                                </select>

                                {statsPeriod === 'quarter' && (
                                    <select
                                        value={insightQuarter}
                                        onChange={(e) => setInsightQuarter(parseInt(e.target.value))}
                                        className="rounded-2xl border border-slate-100 bg-slate-50 px-4 py-2.5 text-xs font-black text-slate-600 outline-none transition-all focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] dark:border-slate-800 dark:bg-slate-800/50 dark:text-slate-300"
                                    >
                                        {[1, 2, 3, 4].map(q => <option key={q} value={q}>{q}분기</option>)}
                                    </select>
                                )}
                            </div>
                        </div>

                        <div className="relative mb-6 grid grid-cols-1 gap-4 md:grid-cols-2 xl:grid-cols-4">
                            {isInsightsLoading ? (
                                <>
                                    <InsightSummarySkeleton />
                                    <InsightSummarySkeleton />
                                    <InsightSummarySkeleton />
                                    <InsightSummarySkeleton />
                                </>
                            ) : (
                                <>
                            <div className="order-1 rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">출석 우수</p>
                                    <Trophy className="h-4 w-4 text-amber-500" />
                                </div>
                                <p className="mt-3 text-3xl font-black text-slate-900 dark:text-white">{hallOfFame.length}</p>
                                <p className="mt-1 text-[11px] font-bold text-slate-500 dark:text-slate-400">{hallOfFameValue}% 이상 출석한 성도</p>
                            </div>
                            <div className="order-3 rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">상위 조</p>
                                    <BarChart3 className="h-4 w-4 text-groo-500" />
                                </div>
                                <p className="mt-3 truncate text-2xl font-black text-slate-900 dark:text-white">{groupRankings[0]?.name || '-'}</p>
                                <p className="mt-1 text-[11px] font-bold text-slate-500 dark:text-slate-400">
                                    {groupRankings[0] ? `${Math.round(groupRankings[0].rate)}% 평균 출석률` : '집계 데이터 없음'}
                                </p>
                            </div>
                            <div className="order-2 rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">돌봄 필요</p>
                                    <HeartPulse className="h-4 w-4 text-rose-500" />
                                </div>
                                <p className="mt-3 text-3xl font-black text-slate-900 dark:text-white">{careList.length}</p>
                                <p className="mt-1 text-[11px] font-bold text-slate-500 dark:text-slate-400">최근 3회 연속 미출석 성도</p>
                            </div>
                            <div className="order-4 rounded-3xl border border-slate-100 bg-white p-5 shadow-sm dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-400">제출 점검</p>
                                    <AlertCircle className="h-4 w-4 text-orange-500" />
                                </div>
                                <p className="mt-3 text-3xl font-black text-slate-900 dark:text-white">{submissionRiskGroups.length}</p>
                                <p className="mt-1 text-[11px] font-bold text-slate-500 dark:text-slate-400">제출 누락 조</p>
                            </div>
                                </>
                            )}
                        </div>

                        <div className={cn(
                            "relative gap-6",
                            attendanceView === 'insights' ? "grid grid-cols-1 xl:grid-cols-2" : "space-y-8"
                        )}>
                            {isInsightsLoading ? (
                                <>
                                    <InsightPanelSkeleton />
                                    <InsightPanelSkeleton />
                                    <InsightPanelSkeleton />
                                    <InsightPanelSkeleton />
                                </>
                            ) : (
                                <>
                            {/* Hall of Fame - Compact */}
                            <div className="order-1 space-y-5 rounded-[2rem] border border-slate-100 bg-slate-50/60 p-5 dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <div className="flex items-center gap-2">
                                        <div className="w-9 h-9 rounded-2xl bg-amber-500/10 flex items-center justify-center">
                                            <Trophy className="w-3.5 h-3.5 text-amber-500" />
                                        </div>
                                        <div>
                                            <span className="text-sm font-black text-slate-900 dark:text-white">출석 우수자</span>
                                            <p className="text-[10px] font-bold text-slate-400">{hallOfFameValue}% 이상, 총 {hallOfFame.length}명</p>
                                        </div>
                                    </div>
                                    <div className="flex items-center gap-1.5 bg-slate-100 dark:bg-slate-800/50 p-1 rounded-xl">
                                        <button
                                            onClick={() => setHallOfFameValue(v => Math.max(0, v - 5))}
                                            className="w-6 h-6 flex items-center justify-center bg-white dark:bg-slate-700 rounded-lg text-slate-400 hover:text-groo-600 transition-colors shadow-sm"
                                        >
                                            -
                                        </button>
                                        <span className="text-[10px] font-black text-slate-900 dark:text-white min-w-[32px] text-center">
                                            {hallOfFameTarget === 'rate' ? `${hallOfFameValue}%` : `${hallOfFameValue}회`}
                                        </span>
                                        <button
                                            onClick={() => setHallOfFameValue(v => Math.min(100, v + 5))}
                                            className="w-6 h-6 flex items-center justify-center bg-white dark:bg-slate-700 rounded-lg text-slate-400 hover:text-groo-600 transition-colors shadow-sm"
                                        >
                                            +
                                        </button>
                                    </div>
                                </div>
                                <div className="max-h-[460px] space-y-3 overflow-y-auto pr-1">
                                    {hallOfFame.length > 0 ? (
                                        hallOfFame.map((member, idx) => (
                                            <div key={member.id} className="flex items-center justify-between rounded-3xl bg-white p-4 shadow-sm ring-1 ring-slate-100 transition-all hover:-translate-y-0.5 hover:ring-amber-200 dark:bg-slate-900/70 dark:ring-slate-800">
                                                <div className="flex items-center gap-4">
                                                    <div className="w-9 h-9 rounded-2xl bg-amber-500/10 flex items-center justify-center text-xs font-black text-amber-500">
                                                        {idx + 1}
                                                    </div>
                                                    <div>
                                                        <p className="text-xs font-black text-slate-900 dark:text-white">{member.full_name}</p>
                                                        <p className="text-[10px] font-bold text-slate-400">{member.group_name}</p>
                                                    </div>
                                                </div>
                                                <div className="text-right">
                                                    <p className="text-xs font-black text-amber-500">{Math.round(member.rate)}%</p>
                                                    <p className="text-[9px] font-bold text-slate-400">{member.presentCount}/{member.totalWeeks}주 출석</p>
                                                </div>
                                            </div>
                                        ))
                                    ) : (
                                        <div className="py-8 text-center bg-slate-50 dark:bg-slate-800/20 rounded-2xl border border-dashed border-slate-200 dark:border-slate-800">
                                            <p className="text-[10px] font-bold text-slate-400 uppercase tracking-tight">기준({hallOfFameTarget === 'rate' ? hallOfFameValue + '%' : hallOfFameValue + '회'}) 이상인 성도가 없습니다.</p>
                                        </div>
                                    )}
                                </div>
                            </div>

                            <div className={cn("h-px bg-slate-100 dark:bg-slate-800", attendanceView === 'insights' && "hidden")} />

                            {/* Group Rankings - [NEW] */}
                            <div className="order-3 space-y-5 rounded-[2rem] border border-slate-100 bg-slate-50/60 p-5 dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center gap-2">
                                    <div className="w-9 h-9 rounded-2xl bg-groo-500/10 flex items-center justify-center">
                                        <BarChart3 className="w-3.5 h-3.5 text-groo-500" />
                                    </div>
                                    <div>
                                        <span className="text-sm font-black text-slate-900 dark:text-white">조별 출석 순위</span>
                                        <p className="text-[10px] font-bold text-slate-400">선택 기간 평균 출석률 상위 3개 조</p>
                                    </div>
                                </div>
                                <div className="space-y-3">
                                    {groupRankings.length > 0 ? (
                                        groupRankings.slice(0, 3).map((group, idx) => (
                                            <div key={group.name} className="relative overflow-hidden rounded-3xl bg-white p-4 shadow-sm ring-1 ring-slate-100 dark:bg-slate-900/70 dark:ring-slate-800">
                                                <div className="relative z-10 space-y-3">
                                                    <div className="flex items-center gap-4">
                                                        <div className={cn(
                                                            "w-9 h-9 rounded-2xl flex items-center justify-center text-xs font-black shadow-sm",
                                                            idx === 0 ? "bg-amber-400 text-white" :
                                                                idx === 1 ? "bg-slate-300 text-slate-700" :
                                                                    "bg-orange-300 text-orange-800"
                                                        )}>
                                                            {idx + 1}
                                                        </div>
                                                        <div>
                                                            <p className="text-xs font-black text-slate-900 dark:text-white uppercase tracking-tight">{group.name}</p>
                                                            <p className="text-[10px] font-bold text-[var(--groo-seed-fg-positive)]/70">
                                                                평균 {group.averagePresent.toFixed(1)}/{group.averageTarget.toFixed(1)}명 출석
                                                            </p>
                                                        </div>
                                                    </div>
                                                    <div className="flex items-center justify-between text-[9px] font-black text-slate-400">
                                                        <span>
                                                            {group.weekCount}개 활동 주차 기준
                                                            {group.dataWeekCount < group.periodWeekCount ? ` · 선택 기간 ${group.periodWeekCount}주 중` : ''}
                                                        </span>
                                                        <span>기간 누적 {group.presentSum}/{group.totalAttCount}</span>
                                                    </div>
                                                    <div className="h-2 overflow-hidden rounded-full bg-slate-100 dark:bg-slate-800">
                                                        <div
                                                            className="h-full rounded-full bg-[var(--groo-seed-bg-positive-solid)]"
                                                            style={{ width: `${Math.min(100, Math.max(0, group.rate))}%` }}
                                                        />
                                                    </div>
                                                </div>
                                            </div>
                                        ))
                                    ) : (
                                        <div className="py-8 text-center bg-slate-50 dark:bg-slate-800/20 rounded-2xl border border-dashed border-slate-200 dark:border-slate-800">
                                            <p className="text-[10px] font-bold text-slate-400 uppercase tracking-tight">출석 데이터가 없습니다.</p>
                                        </div>
                                    )}
                                </div>
                            </div>

                            <div className={cn("h-px bg-slate-100 dark:bg-slate-800", attendanceView === 'insights' && "hidden")} />

                            {/* Submission Risk Groups */}
                            <div className="order-4 space-y-5 rounded-[2rem] border border-slate-100 bg-slate-50/60 p-5 dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
                                    <div className="flex items-center gap-2">
                                        <div className="w-9 h-9 rounded-2xl bg-[var(--groo-seed-bg-warning-weak)] dark:bg-[var(--groo-seed-bg-warning-weak)] flex items-center justify-center">
                                            <AlertCircle className="w-3.5 h-3.5 text-[var(--groo-seed-fg-warning)] dark:text-[var(--groo-seed-fg-warning)]" />
                                        </div>
                                        <div>
                                            <span className="text-sm font-black text-slate-900 dark:text-white">출석 제출 점검 조</span>
                                            <p className="text-[10px] font-bold text-slate-400">출석 또는 기도제목 제출 확인이 필요한 조</p>
                                        </div>
                                    </div>
                                    <button data-groo-variant="neutralOutline"
                                        type="button"
                                        onClick={() => setIsSubmissionRiskExportModalOpen(true)}
                                        disabled={!selectedChurchId || !selectedDeptId}
                                        className="inline-flex items-center justify-center gap-1.5 rounded-2xl px-3 py-2 text-[10px] font-black shadow-sm transition-all disabled:cursor-not-allowed disabled:opacity-50"
                                    >
                                        <Download className="h-3.5 w-3.5" />
                                        현황 내려받기
                                    </button>
                                </div>
                                <div className="max-h-[460px] space-y-3 overflow-y-auto pr-1">
                                    {submissionRiskGroups.length > 0 ? (
                                        submissionRiskGroups.map((group) => (
                                            <div key={`${group.id}:${group.name}`} className="rounded-3xl bg-white p-4 shadow-sm ring-1 ring-[var(--groo-seed-stroke-warning-weak)] dark:bg-slate-900/70 dark:ring-[var(--groo-seed-stroke-warning-weak)]">
                                                <div className="flex items-start justify-between gap-4">
                                                    <div>
                                                        <p className="text-xs font-black text-slate-900 dark:text-white">{group.name}</p>
                                                        <p className="mt-1 text-[10px] font-bold text-[var(--groo-seed-fg-warning)]/80">
                                                            {group.missedWeeks}/{group.expectedWeeks}주 점검 필요 · 출석 미제출 {group.noAttendanceWeeks}주 · 기도 미제출 {group.noPrayerWeeks}주
                                                        </p>
                                                    </div>
                                                    <span className="rounded-2xl bg-[var(--groo-seed-bg-warning-weak)] px-3 py-1 text-[10px] font-black text-[var(--groo-seed-fg-warning)] ring-1 ring-[var(--groo-seed-stroke-warning-weak)] dark:bg-[var(--groo-seed-bg-warning-weak)] dark:text-[var(--groo-seed-fg-warning)] dark:ring-[var(--groo-seed-stroke-warning-weak)]">
                                                        {Math.round(group.riskRate)}%
                                                    </span>
                                                </div>
                                                <div className="mt-3 flex flex-wrap gap-1.5">
                                                    {group.missedWeekLabels.map((label) => (
                                                        <span
                                                            key={`${group.id}-${group.name}-${label}`}
                                                            className="rounded-xl bg-slate-50 px-2.5 py-1 text-[9px] font-black text-slate-500 ring-1 ring-slate-100 dark:bg-slate-950/40 dark:text-slate-300 dark:ring-slate-800"
                                                        >
                                                            {label}
                                                        </span>
                                                    ))}
                                                </div>
                                                <div className="mt-3 grid gap-2 text-[10px] font-bold text-slate-500 sm:grid-cols-2 dark:text-slate-300">
                                                    <div className="rounded-2xl bg-[var(--groo-seed-bg-warning-weak)] px-3 py-2 ring-1 ring-[var(--groo-seed-stroke-warning-weak)] dark:bg-[var(--groo-seed-bg-warning-weak)] dark:ring-[var(--groo-seed-stroke-warning-weak)]">
                                                        출석 미제출: {group.noAttendanceWeekLabels.length > 0 ? group.noAttendanceWeekLabels.join(', ') : '없음'}
                                                    </div>
                                                    <div className="rounded-2xl bg-rose-50/70 px-3 py-2 ring-1 ring-rose-100 dark:bg-rose-500/10 dark:ring-rose-500/20">
                                                        기도 미제출: {group.noPrayerWeekLabels.length > 0 ? group.noPrayerWeekLabels.join(', ') : '없음'}
                                                    </div>
                                                </div>
                                            </div>
                                        ))
                                    ) : (
                                        <div className="py-8 text-center bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] rounded-2xl border border-dashed border-[var(--groo-seed-stroke-positive-weak)] dark:border-[var(--groo-seed-stroke-positive-weak)]">
                                            <p className="text-[10px] font-bold text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)] uppercase tracking-tight">제출 확인이 필요한 조가 없습니다.</p>
                                        </div>
                                    )}
                                </div>
                            </div>

                            <div className={cn("h-px bg-slate-100 dark:bg-slate-800", attendanceView === 'insights' && "hidden")} />

                            {/* Care List - Compact */}
                            <div className="order-2 space-y-5 rounded-[2rem] border border-slate-100 bg-slate-50/60 p-5 dark:border-slate-800 dark:bg-slate-950/30">
                                <div className="flex items-center justify-between">
                                    <div className="flex items-center gap-2">
                                        <div className="w-9 h-9 rounded-2xl bg-rose-500/10 flex items-center justify-center">
                                            <HeartPulse className="w-3.5 h-3.5 text-rose-500" />
                                        </div>
                                        <div>
                                            <span className="text-sm font-black text-slate-900 dark:text-white">집중 보살핌</span>
                                            <p className="text-[10px] font-bold text-slate-400">최근 3회 연속 미출석, 총 {careList.length}명</p>
                                        </div>
                                    </div>
                                </div>
                                <div className="max-h-[460px] space-y-3 overflow-y-auto pr-1">
                                    {careList.length > 0 ? (
                                        careList.map(member => (
                                            <div
                                                key={member.id}
                                                className={cn(
                                                    "flex items-center justify-between rounded-3xl bg-white p-4 shadow-sm ring-1 ring-rose-100 transition-all group dark:bg-slate-900/70 dark:ring-rose-500/20",
                                                    member.directoryMemberId || member.membershipId
                                                        ? "cursor-pointer hover:-translate-y-0.5 hover:bg-rose-50 dark:hover:bg-rose-500/10"
                                                        : "cursor-default opacity-70"
                                                )}
                                                onClick={() => {
                                                    if (member.directoryMemberId) {
                                                        router.push(`/members/${member.directoryMemberId}`);
                                                    } else if (member.membershipId) {
                                                        router.push(`/members/${member.membershipId}?identity=membership`);
                                                    }
                                                }}
                                            >
                                                <div className="flex items-center gap-4">
                                                    <div className="w-9 h-9 rounded-xl bg-rose-500/10 flex items-center justify-center">
                                                        <AlertCircle className="w-4 h-4 text-rose-500" />
                                                    </div>
                                                    <div>
                                                        <p className="text-xs font-black text-slate-900 dark:text-white group-hover:text-rose-500 transition-colors">{member.full_name}</p>
                                                        <p className="text-[10px] font-bold text-rose-500/60 uppercase tracking-tighter">
                                                            {member.consecutiveAbsences ? '최근 3회 연속 미출석' : `${Math.round(member.rate)}% 출석률`}
                                                        </p>
                                                    </div>
                                                </div>
                                                <ChevronRight className="w-4 h-4 text-slate-300 group-hover:text-rose-500 transition-all" />
                                            </div>
                                        ))
                                    ) : (
                                        <div className="py-8 text-center bg-rose-50/30 dark:bg-rose-900/10 rounded-2xl border border-dashed border-rose-200/50 dark:border-rose-900/30">
                                            <p className="text-[10px] font-bold text-rose-400 uppercase tracking-tight">관리가 필요한 성도가 없습니다.</p>
                                        </div>
                                    )}
                                </div>
                            </div>
                                </>
                            )}
                        </div>
                    </div>
                </div>
            </div>

            <Modal
                isOpen={isAddSnapshotMemberModalOpen}
                onClose={() => setIsAddSnapshotMemberModalOpen(false)}
                title="이 주차 출석 대상 추가"
                maxWidth="md"
            >
                <div className="space-y-5">
                    <div className="space-y-2">
                        <label className="text-xs font-black text-slate-400 uppercase tracking-widest">성도 검색</label>
                        <input
                            value={addSnapshotSearch}
                            onChange={(event) => setAddSnapshotSearch(event.target.value)}
                            placeholder="이름으로 검색"
                            className="w-full rounded-2xl bg-slate-100 px-4 py-3 text-sm font-bold outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] dark:bg-slate-800"
                        />
                    </div>
                    <div className="max-h-80 space-y-2 overflow-y-auto pr-1">
                        {addSnapshotCandidates
                            .filter((candidate) => candidate.name.toLowerCase().includes(addSnapshotSearch.toLowerCase()))
                            .slice(0, 30)
                            .map((candidate) => (
                                <button
                                    key={candidate.personId}
                                    type="button"
                                    onClick={() => addPersonToCurrentSnapshot(candidate)}
                                    className="flex w-full items-center justify-between rounded-2xl border border-slate-100 bg-white px-4 py-3 text-left hover:border-groo-200 hover:bg-groo-50/50 dark:border-slate-800 dark:bg-slate-900 dark:hover:border-groo-500/30 dark:hover:bg-groo-500/10"
                                >
                                    <span className="flex flex-col gap-1">
                                        <span className="text-sm font-black text-slate-900 dark:text-white">{candidate.name}</span>
                                        <span className="text-[10px] font-bold text-slate-400">{candidate.scopeLabel}</span>
                                    </span>
                                    <span className="text-[11px] font-bold text-slate-400">{candidate.groupName || '미편성'}</span>
                                </button>
                            ))}
                        {addSnapshotCandidates.length === 0 && (
                            <p className="rounded-2xl border border-dashed border-slate-200 py-8 text-center text-xs font-bold text-slate-400 dark:border-slate-800">
                                추가할 수 있는 성도를 찾지 못했습니다.
                            </p>
                        )}
                    </div>
                </div>
            </Modal>

            <Modal
                isOpen={isSubmissionRiskExportModalOpen}
                onClose={() => setIsSubmissionRiskExportModalOpen(false)}
                title="출석 제출 점검 현황 내려받기"
                maxWidth="md"
            >
                <div className="space-y-8">
                    <div className="rounded-3xl border border-[var(--groo-seed-stroke-warning-weak)] bg-[var(--groo-seed-bg-warning-weak)] p-5 dark:border-[var(--groo-seed-stroke-warning-weak)] dark:bg-[var(--groo-seed-bg-warning-weak)]">
                        <p className="text-sm font-black text-slate-900 dark:text-white">{selectedDepartmentName}</p>
                        <p className="mt-1 text-xs font-bold text-slate-500 dark:text-slate-400">
                            선택한 기간 안에서 출석 또는 기도제목 제출 확인이 필요한 조를 엑셀로 정리합니다.
                        </p>
                    </div>

                    <div className="space-y-3">
                        <label className="text-xs font-black text-slate-400 uppercase tracking-widest pl-1">시작 기간</label>
                        <div className="flex gap-2">
                            <select
                                value={submissionRiskStartYear}
                                onChange={(e) => setSubmissionRiskStartYear(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                            </select>
                            <select
                                value={submissionRiskStartMonth}
                                onChange={(e) => setSubmissionRiskStartMonth(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {Array.from({ length: 12 }, (_, i) => i + 1).map(m => <option key={m} value={m}>{m}월</option>)}
                            </select>
                        </div>
                    </div>

                    <div className="space-y-3">
                        <label className="text-xs font-black text-slate-400 uppercase tracking-widest pl-1">종료 기간</label>
                        <div className="flex gap-2">
                            <select
                                value={submissionRiskEndYear}
                                onChange={(e) => setSubmissionRiskEndYear(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-orange-500/20"
                            >
                                {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                            </select>
                            <select
                                value={submissionRiskEndMonth}
                                onChange={(e) => setSubmissionRiskEndMonth(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-orange-500/20"
                            >
                                {Array.from({ length: 12 }, (_, i) => i + 1).map(m => <option key={m} value={m}>{m}월</option>)}
                            </select>
                        </div>
                    </div>

                    <div className="pt-4">
	                        <button data-groo-variant="brandSolid"
	                            onClick={downloadSubmissionRiskReport}
	                            disabled={isSubmissionRiskExportLoading}
	                            className="w-full py-5 rounded-3xl font-black transition-all active:scale-[0.96] flex items-center justify-center gap-3 shadow-sm disabled:opacity-50 disabled:scale-100"
                        >
                            {isSubmissionRiskExportLoading ? <Loader2 className="w-6 h-6 animate-spin" /> : <Download className="w-6 h-6" />}
                            점검 현황 생성 및 다운로드
                        </button>
                        <p className="text-[10px] text-center text-slate-400 font-bold mt-4 tracking-tight">
                            모임없는 날은 점검 대상에서 제외됩니다.
                        </p>
                    </div>
                </div>
            </Modal>

            {/* Modal - Responsive */}
            <Modal
                isOpen={isExportModalOpen}
                onClose={() => setIsExportModalOpen(false)}
                title="통합 출석부 추출"
                maxWidth="md"
            >
                <div className="space-y-8">
                    {/* Start Range */}
                    <div className="space-y-3">
                        <label className="text-xs font-black text-slate-400 uppercase tracking-widest pl-1">시작 기간</label>
                        <div className="flex gap-2">
                            <select
                                value={startYear}
                                onChange={(e) => setStartYear(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                            </select>
                            <select
                                value={startMonth}
                                onChange={(e) => setStartMonth(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {Array.from({ length: 12 }, (_, i) => i + 1).map(m => <option key={m} value={m}>{m}월</option>)}
                            </select>
                        </div>
                    </div>

                    {/* End Range */}
                    <div className="space-y-3">
                        <label className="text-xs font-black text-slate-400 uppercase tracking-widest pl-1">종료 기간</label>
                        <div className="flex gap-2">
                            <select
                                value={endYear}
                                onChange={(e) => setEndYear(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {[2024, 2025, 2026].map(y => <option key={y} value={y}>{y}년</option>)}
                            </select>
                            <select
                                value={endMonth}
                                onChange={(e) => setEndMonth(parseInt(e.target.value))}
                                className="flex-1 p-4 bg-slate-100 dark:bg-slate-800 rounded-2xl font-bold border-none outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                            >
                                {Array.from({ length: 12 }, (_, i) => i + 1).map(m => <option key={m} value={m}>{m}월</option>)}
                            </select>
                        </div>
                    </div>

                    <div className="pt-4">
	                        <button data-groo-variant="brandSolid"
	                            onClick={downloadRangeExcel}
	                            disabled={isExportLoading}
	                            className="w-full py-5 rounded-3xl font-black transition-all active:scale-[0.96] flex items-center justify-center gap-3 shadow-sm disabled:opacity-50 disabled:scale-100"
                        >
                            {isExportLoading ? <Loader2 className="w-6 h-6 animate-spin" /> : <Download className="w-6 h-6" />}
                            출석부 데이터 생성 및 다운로드
                        </button>
                        <p className="text-[10px] text-center text-slate-400 font-bold mt-4 tracking-tight">
                            선택한 기간 내의 모든 주차 데이터가 하나의 시트로 통합됩니다.
                        </p>
                    </div>
                </div>
            </Modal>
        </div>
    );
}
