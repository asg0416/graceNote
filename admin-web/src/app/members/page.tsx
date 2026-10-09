'use client';

import { displayBrandColor } from '@/lib/brandColors';
import { updateGroupDetails } from '@/lib/groupWrite';
import { useEffect, useState, useMemo, useRef, Fragment, Suspense } from 'react';
import { createPortal } from 'react-dom';
import { useRouter, useSearchParams, usePathname } from 'next/navigation';
import Link from 'next/link';
import { supabase } from '@/lib/supabase';
import {
    Users,
    Search,
    Loader2,
    ShieldCheck,
    CheckCircle2,
    X,
    UserPlus,
    Church,
    ChevronDown,
    ChevronRight,
    Layers,
    Image as ImageIcon,
    Plus,
    Filter,
    Check,
    Layout,
    LayoutGrid,
    UserCog,
    Trash2 as TrashIcon,
    Edit3,
    ArrowUpDown,
    CheckSquare,
    Square,
    Tags,
    Sparkles
} from 'lucide-react';
import { cn } from '@/lib/utils';
import { Modal } from '@/components/Modal';
import { dialog } from '@/components/DialogProvider';
import { SeasonBadge } from '@/components/SeasonBadge';
import SmartBatchModal from '@/components/SmartBatchModal';
import RichTextEditor from '@/components/RichTextEditor';
import { MemberModal, MemberProfile } from '@/components/MemberModal';
import { Tooltip } from '@/components/Tooltip';
import { assertMemberWritePersisted } from '@/lib/memberWriteVerification';
import { buildCurrentSeasonPhase2ListCheck } from '@/lib/phase2ListDiagnostics';
import {
    getCanonicalMemberDetailHref,
    mapCanonicalDirectoryRow,
    PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT,
    routeIdentityForCanonicalRow,
    selectCanonicalRosterRows,
    type CanonicalDirectoryRow,
} from '@/lib/personDepartmentDirectoryDetail';
import {
    movePersonMembershipToGroup,
    setPersonDepartmentActiveStatus,
} from '@/lib/memberWriteRpc';
import {
    filterManagedDepartments,
    isCurrentAdminScope,
    type AdminScopeRow,
} from '@/lib/adminScopes';

interface Church {
    id: string;
    name: string;
}

interface Department {
    id: string;
    church_id: string;
    name: string;
    color_hex: string;
    profile_mode?: 'individual' | 'couple';
}

interface Group {
    id: string;
    name: string;
    department_id: string;
    color_hex?: string;
}

type RosterMember = MemberProfile & {
    phase2_person_id?: string | null;
    phase2_affiliations?: RosterAffiliation[];
};

type MoveUndoItem = {
    original: MemberProfile;
    movedMembershipId: string;
    movedDepartmentId: string | null;
};

type LastAction =
    | { type: 'move'; data: MoveUndoItem[] }
    | { type: 'archive'; data: MemberProfile[] };

interface RosterAffiliation {
    id: string;
    departmentName: string | null;
    departmentColor: string | null;
    groupName: string | null;
    groupColor: string | null;
    role: string | null;
    source: 'group_member' | 'directory_only';
}

interface RawMembershipAffiliation {
    id: string;
    person_id: string;
    role: string | null;
    departments: { name: string | null; color_hex: string | null } | null;
    groups: { id: string | null; name: string | null; color_hex: string | null } | null;
}

interface Phase2ListCheck {
    status: 'idle' | 'ok' | 'warning' | 'unavailable';
    legacyActiveCount: number;
    phase2ActiveCount: number;
    legacyActivePersonCount: number;
    phase2ActivePersonCount: number;
    issueCount: number;
    message: string;
}

const getRosterPersonKey = (member: RosterMember) => member.phase2_person_id || member.person_id || member.id;

const isNonEmptyString = (value: string | null | undefined): value is string => Boolean(value);

const getKoreaDateText = () => {
    const formatter = new Intl.DateTimeFormat('en-CA', {
        timeZone: 'Asia/Seoul',
        year: 'numeric',
        month: '2-digit',
        day: '2-digit',
    });
    return formatter.format(new Date());
};

const UNASSIGNED_MOVE_TARGET = '__unassigned__';

type CurrentSeasonPlanAssignmentRow = {
    id: string;
    person_id: string | null;
};

type CurrentSeasonRow = {
    id: string;
    title: string | null;
    effective_week_date: string | null;
    end_week_date: string | null;
};

const isSeasonCoveringDate = (season: CurrentSeasonRow, dateText: string) => (
    Boolean(season.effective_week_date) &&
    String(season.effective_week_date) <= dateText &&
    (!season.end_week_date || dateText <= String(season.end_week_date))
);

const selectRelevantSeason = (seasons: CurrentSeasonRow[], dateText: string) => {
    const sortedSeasons = [...seasons].sort((left, right) =>
        String(right.effective_week_date || '').localeCompare(String(left.effective_week_date || ''))
    );
    return sortedSeasons.find(season => isSeasonCoveringDate(season, dateText))
        || sortedSeasons.find(season => String(season.effective_week_date || '') <= dateText)
        || sortedSeasons[0]
        || null;
};

const formatSeasonShortDate = (value?: string | null) => {
    if (!value) return '';
    const [year, month, day] = value.slice(0, 10).split('-');
    if (!year || !month || !day) return '';
    return `${Number(month)}/${Number(day)}`;
};

const formatSeasonPeriodLabel = (season?: CurrentSeasonRow | null) => {
    if (!season?.effective_week_date) return null;
    const start = formatSeasonShortDate(season.effective_week_date);
    const end = season.end_week_date ? formatSeasonShortDate(season.end_week_date) : '진행 중';
    return `${start}~${end}`;
};

const selectPreferredInactiveRosterRow = (rows: RosterMember[]) => (
    rows.find(row => row.is_active !== false) ||
    rows.find(row => Boolean(row.group_name) && row.group_name !== '미정') ||
    rows[0]
);

const applyCanonicalFamilyInfo = (sourceMembers: RosterMember[]) => {
    const rowsByPerson = new Map<string, RosterMember[]>();
    sourceMembers.forEach((member) => {
        const key = getRosterPersonKey(member);
        const rows = rowsByPerson.get(key) || [];
        rows.push(member);
        rowsByPerson.set(key, rows);
    });

    return sourceMembers.map((member) => {
        const rows = rowsByPerson.get(getRosterPersonKey(member)) || [member];
        const spouseName = rows.find(row => row.spouse_name)?.spouse_name || member.spouse_name;
        const childrenInfo = rows.find(row => row.children_info)?.children_info || member.children_info;
        const weddingAnniversary = rows.find(row => row.wedding_anniversary)?.wedding_anniversary || member.wedding_anniversary;

        return {
            ...member,
            spouse_name: member.spouse_name || spouseName || null,
            children_info: member.children_info || childrenInfo || null,
            wedding_anniversary: member.wedding_anniversary || weddingAnniversary || null
        };
    });
};

export default function MembersPage() {
    return (
        <Suspense fallback={
            <div className="p-32 flex flex-col items-center justify-center gap-6 text-center">
                <Loader2 className="w-12 h-12 text-groo-600 dark:text-groo-500 animate-spin" />
                <p className="text-slate-400 dark:text-slate-500 font-black uppercase tracking-[0.2em] text-xs">페이지 로딩 중...</p>
            </div>
        }>
            <MembersPageInner />
        </Suspense>
    );
}

function MembersPageInner() {
    const [loading, setLoading] = useState(true);
    const [members, setMembers] = useState<RosterMember[]>([]);
    const [churches, setChurches] = useState<Church[]>([]);
    const [departments, setDepartments] = useState<Department[]>([]);
    const [adminScopes, setAdminScopes] = useState<AdminScopeRow[]>([]);
    const [permissionMessage, setPermissionMessage] = useState<string | null>(null);
    const [isMaster, setIsMaster] = useState(false);

    const [currentChurchId, setCurrentChurchId] = useState<string | null>(null);
    const [currentChurchName, setCurrentChurchName] = useState('');
    const [selectedDeptId, setSelectedDeptId] = useState<string>('all');
    const [deptProfileMode, setDeptProfileMode] = useState<'individual' | 'couple'>('individual');
    const [selectedGroupId, setSelectedGroupId] = useState<string>('all');
    const [groups, setGroups] = useState<Group[]>([]);

    const [isChurchSelectOpen, setIsChurchSelectOpen] = useState(false);
    const [isDeptSelectOpen, setIsDeptSelectOpen] = useState(false);
    const [searchTerm, setSearchTerm] = useState('');
    const [isBatchModalOpen, setIsBatchModalOpen] = useState(false);
    const [isEditModalOpen, setIsEditModalOpen] = useState(false);
    const [editingMember, setEditingMember] = useState<MemberProfile | null>(null);
    const [isMoveModalOpen, setIsMoveModalOpen] = useState(false);
    const [targetDeptIdForMove, setTargetDeptIdForMove] = useState<string>('');
    const [targetGroupIdForMove, setTargetGroupIdForMove] = useState<string>('');
    const [moveTargetGroups, setMoveTargetGroups] = useState<Group[]>([]);
    const [isAddModalOpen, setIsAddModalOpen] = useState(false);

    const [isGroupedView, setIsGroupedView] = useState(false);

    const [selectedMemberIds, setSelectedMemberIds] = useState<string[]>([]);
    const [lastAction, setLastAction] = useState<LastAction | null>(null);
    const [showUndo, setShowUndo] = useState(false);
    const [sortBy, setSortBy] = useState<'name' | 'group' | 'role' | 'family'>('name');
    const [filterStatus, setFilterStatus] = useState<'all' | 'linked' | 'not_linked'>('all');
    const [filterRole, setFilterRole] = useState<'all' | 'leader' | 'member'>('all');
    const [filterActive, setFilterActive] = useState<'all' | 'active' | 'inactive'>('all');
    const [isSortOpen, setIsSortOpen] = useState(false);
    const [isFilterOpen, setIsFilterOpen] = useState(false);
    const [collapsedGroups, setCollapsedGroups] = useState<string[]>([]);
    const [collapsedDepts, setCollapsedDepts] = useState<string[]>([]);
    const [nameSuggestions, setNameSuggestions] = useState<MemberProfile[]>([]);
    const [currentListSeason, setCurrentListSeason] = useState<CurrentSeasonRow | null>(null);
    const [phase2ListCheck, setPhase2ListCheck] = useState<Phase2ListCheck>({
        status: 'idle',
        legacyActiveCount: 0,
        phase2ActiveCount: 0,
        legacyActivePersonCount: 0,
        phase2ActivePersonCount: 0,
        issueCount: 0,
        message: 'Phase 2 진단 대기 중'
    });

    const router = useRouter();
    const searchParams = useSearchParams();
    const pathname = usePathname();
    const canViewAllDepartments = isMaster || adminScopes.some(scope => (
        scope.scope_role === 'church_admin'
        && scope.department_id === null
        && isCurrentAdminScope(scope)
    ));
    const hasDepartmentScope = canViewAllDepartments || departments.length > 0;

    // URL 파라미터 업데이트 헬퍼
    const updateQueryParams = (params: Record<string, string | null>) => {
        const newSearchParams = new URLSearchParams(searchParams.toString());
        Object.entries(params).forEach(([key, value]) => {
            if (value === null || value === 'all' || value === '') {
                newSearchParams.delete(key);
            } else {
                newSearchParams.set(key, value);
            }
        });
        const query = newSearchParams.toString();
        router.replace(`${pathname}${query ? `?${query}` : ''}`, { scroll: false });
    };

    useEffect(() => {
        const init = async () => {
            const { data: { session } } = await supabase.auth.getSession();
            if (!session) {
                router.push('/login');
                return;
            }

            const { data: profile } = await supabase
                .from('profiles')
                .select('church_id, is_master, role, admin_status')
                .eq('id', session.user.id)
                .single();

            const isAuthorized = profile && (profile.is_master || (profile.role === 'admin' && profile.admin_status === 'approved'));

            if (!isAuthorized) {
                await supabase.auth.signOut();
                router.push('/login?error=unauthorized');
                return;
            }

            if (profile) {
                setIsMaster(Boolean(profile.is_master));

                const urlDeptId = searchParams.get('deptId') || 'all';
                const urlGroupId = searchParams.get('groupId') || 'all';
                const urlSort = (searchParams.get('sort') as 'name' | 'group' | 'role' | 'family') || 'name';
                const urlSearch = searchParams.get('q') || '';

                setSortBy(urlSort);
                setSearchTerm(urlSearch);

                if (profile.is_master) {
                    setAdminScopes([]);
                    await fetchChurches();
                } else if (profile.church_id) {
                    const cId = profile.church_id;
                    setIsMaster(false);
                    setCurrentChurchId(cId);
                    const { data: scopeRows, error: scopeError } = await supabase
                        .from('account_admin_scopes')
                        .select('id, account_id, church_id, department_id, scope_role, status, starts_at, ends_at, granted_at, revoked_at')
                        .eq('account_id', session.user.id)
                        .eq('church_id', cId)
                        .eq('status', 'active');
                    if (scopeError) {
                        setPermissionMessage('관리자 담당 범위를 확인하지 못했습니다. 새로고침 후 다시 시도해 주세요.');
                        setLoading(false);
                        return;
                    }

                    const activeScopes = ((scopeRows || []) as AdminScopeRow[]).filter(scope => isCurrentAdminScope(scope));
                    setAdminScopes(activeScopes);
                    const availableDepartments = await fetchDepartments(cId, activeScopes);
                    const hasChurchScope = activeScopes.some(scope => (
                        scope.scope_role === 'church_admin'
                        && scope.department_id === null
                        && scope.church_id === cId
                    ));
                    const canViewAll = hasChurchScope;
                    const dId = canViewAll
                        ? (urlDeptId === 'all' || availableDepartments.some(department => department.id === urlDeptId) ? urlDeptId : 'all')
                        : (availableDepartments.some(department => department.id === urlDeptId) ? urlDeptId : availableDepartments[0]?.id || '');

                    setSelectedDeptId(dId);
                    setSelectedGroupId(dId ? urlGroupId : 'all');
                    setPermissionMessage(!canViewAll && availableDepartments.length === 0
                        ? '활성화된 담당 부서 권한이 없습니다. 교회 전체 관리자에게 업무 범위 지정을 요청해 주세요.'
                        : null);

                    await fetchChurchInfo(cId);
                    if (dId && dId !== 'all') await fetchGroups(dId);
                    await fetchMembers(cId, dId);
                } else {
                    setPermissionMessage('승인된 관리자 계정에 교회 정보가 없습니다. 교회 전체 관리자에게 확인해 주세요.');
                    setLoading(false);
                }
            } else {
                setLoading(false);
            }
        };

        init();
    }, [router]); // searchParams 의존성은 뺌 (무한 루프 방지용, 초기 로드만 수행)

    // Background scroll lock when modals are open
    useEffect(() => {
        const isAnyModalOpen = isAddModalOpen || isEditModalOpen || isMoveModalOpen || isBatchModalOpen;
        if (isAnyModalOpen) {
            document.body.style.overflow = 'hidden';
        } else {
            document.body.style.overflow = 'unset';
        }
        return () => {
            document.body.style.overflow = 'unset';
        };
    }, [isAddModalOpen, isEditModalOpen, isMoveModalOpen, isBatchModalOpen]);

    useEffect(() => {
        if (!isAddModalOpen) {
            setNameSuggestions([]);
        }
    }, [isAddModalOpen]);

    useEffect(() => {
        const fetchCurrentListSeason = async () => {
            if (!currentChurchId || selectedDeptId === 'all') {
                setCurrentListSeason(null);
                return;
            }

            const todayText = getKoreaDateText();
            const { data, error } = await supabase
                .from('regrouping_seasons')
                .select('id, title, effective_week_date, end_week_date')
                .eq('church_id', currentChurchId)
                .eq('department_id', selectedDeptId)
                .eq('status', 'applied')
                .order('effective_week_date', { ascending: false })
                .limit(20);

            if (error) {
                console.error('Fetch current member list season error:', error);
                setCurrentListSeason(null);
                return;
            }

            setCurrentListSeason(selectRelevantSeason((data || []) as CurrentSeasonRow[], todayText));
        };

        fetchCurrentListSeason();
    }, [currentChurchId, selectedDeptId]);

    useEffect(() => {
        let cancelled = false;

        const fetchMoveGroups = async () => {
            if (!isMoveModalOpen || !currentChurchId || !targetDeptIdForMove) {
                setMoveTargetGroups([]);
                return;
            }

            const { data, error } = await supabase
                .from('groups')
                .select('id, name, department_id, color_hex')
                .eq('church_id', currentChurchId)
                .eq('department_id', targetDeptIdForMove)
                .eq('is_active', true)
                .order('name');

            if (cancelled) return;
            if (error) {
                console.error('Fetch move target groups error:', error);
                setMoveTargetGroups([]);
                return;
            }
            setMoveTargetGroups((data as Group[]) || []);
        };

        fetchMoveGroups();
        return () => {
            cancelled = true;
        };
    }, [currentChurchId, isMoveModalOpen, targetDeptIdForMove]);

    const fetchChurches = async () => {
        try {
            const { data, error } = await supabase
                .from('churches')
                .select('id, name')
                .order('name');
            if (error) throw error;
            setChurches(data || []);

            if (data?.length > 0) {
                const urlChurchId = searchParams.get('churchId');
                const initialChurch = data.find(c => c.id === urlChurchId) || data[0];

                const urlDeptId = searchParams.get('deptId') || 'all';
                const urlGroupId = searchParams.get('groupId') || 'all';

                setCurrentChurchId(initialChurch.id);
                setCurrentChurchName(initialChurch.name);
                setSelectedDeptId(urlDeptId);
                setSelectedGroupId(urlGroupId);

                await fetchChurchInfo(initialChurch.id);
                await fetchDepartments(initialChurch.id);
                if (urlDeptId !== 'all') await fetchGroups(urlDeptId);
                await fetchMembers(initialChurch.id, urlDeptId);
            } else {
                setLoading(false);
            }
        } catch (err) {
            console.error(err);
            setLoading(false);
        }
    };

    const fetchChurchInfo = async (churchId: string) => {
        try {
            const { data } = await supabase.from('churches').select('name').eq('id', churchId).single();
            if (data) setCurrentChurchName(data.name);
        } catch (err) {
            console.error(err);
        }
    };

    const fetchDepartments = async (churchId: string, scopes?: AdminScopeRow[] | null): Promise<Department[]> => {
        try {
            const { data, error } = await supabase
                .from('departments')
                .select('id, church_id, name, color_hex, profile_mode')
                .eq('church_id', churchId)
                .eq('is_active', true)
                .order('name');
            if (error) throw error;
            const rows = (data || []) as Department[];
            const availableDepartments = scopes === undefined || scopes === null
                ? rows
                : filterManagedDepartments(rows, scopes);
            setDepartments(availableDepartments);
            return availableDepartments;
        } catch (err) {
            console.error(err);
            setDepartments([]);
            return [];
        }
    };

    const fetchGroups = async (deptId: string) => {
        if (deptId === 'all') {
            setGroups([]);
            return;
        }
        try {
            const { data } = await supabase
                .from('groups')
                .select('id, name, color_hex')
                .eq('department_id', deptId)
                .eq('is_active', true)
                .order('name');
            setGroups((data as Group[]) || []);
        } catch (err) {
            console.error(err);
        }
    };

    const fetchPhase2AffiliationsMap = async (churchId: string, personIds: string[], deptId: string = 'all') => {
        const uniquePersonIds = Array.from(new Set(personIds.filter(Boolean)));
        if (uniquePersonIds.length === 0) return new Map<string, RosterAffiliation[]>();

        let query = supabase
            .from('memberships')
            .select(`
                id,
                person_id,
                role,
                departments!memberships_department_id_fkey (name, color_hex),
                groups!memberships_group_id_fkey (id, name, color_hex)
            `)
            .eq('church_id', churchId)
            .eq('status', 'active')
            .in('person_id', uniquePersonIds);

        if (deptId !== 'all') {
            query = query.eq('department_id', deptId);
        }

        const { data, error } = await query.order('created_at', { ascending: true });
        if (error) throw error;

        const affiliationsByPerson = new Map<string, RosterAffiliation[]>();
        ((data || []) as unknown as RawMembershipAffiliation[]).forEach((membership) => {
            const affiliations = affiliationsByPerson.get(membership.person_id) || [];
            affiliations.push({
                id: membership.id,
                departmentName: membership.departments?.name || null,
                departmentColor: membership.departments?.color_hex || null,
                groupName: membership.groups?.name || null,
                groupColor: membership.groups?.color_hex || null,
                role: membership.role,
                source: membership.groups?.id ? 'group_member' : 'directory_only'
            });
            affiliationsByPerson.set(membership.person_id, affiliations);
        });

        return affiliationsByPerson;
    };

    const fetchMembers = async (churchId: string, deptId: string = 'all') => {
        setLoading(true);
        // Reset collapse states on refresh or filter change if needed, 
        // but often better to keep them unless the data truly changes.
        // For now, keep them.
        try {
            // The view exposes canonical person, membership, and department
            // fields while retaining the historical route id as an alias.
            let query = supabase
                .from('person_department_directory_read')
                .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
                .eq('church_id', churchId);

            if (deptId !== 'all') {
                query = query.eq('department_id', deptId);

                // 부서의 프로필 모드 가져오기
                const { data: deptData } = await supabase
                    .from('departments')
                    .select('profile_mode')
                    .eq('id', deptId)
                    .single();
                if (deptData) setDeptProfileMode(deptData.profile_mode || 'individual');
            } else {
                setDeptProfileMode('individual');
            }

            // DB 레벨에서는 이름순으로 가져오고, 클라이언트 측 정렬(`filteredMembers`)에서 가족 단위 정렬 수행
            const { data, error } = await query.order('full_name');

            if (error) throw error;
            const canonicalRows = selectCanonicalRosterRows((data || []) as CanonicalDirectoryRow[]);
            const fetchedMembers = canonicalRows
                .map(row => mapCanonicalDirectoryRow(row, {
                    routeIdentity: routeIdentityForCanonicalRow(row),
                }) as MemberProfile)
                .filter(member => Boolean(member.id));
            const phase2AffiliationsMap = await fetchPhase2AffiliationsMap(
                churchId,
                Array.from(new Set(fetchedMembers.map(member => member.person_id).filter(isNonEmptyString))),
                deptId
            );
            const enrichedMembers: RosterMember[] = applyCanonicalFamilyInfo(fetchedMembers.map(member => ({
                ...member,
                phase2_person_id: member.person_id || null,
                phase2_affiliations: member.person_id
                    ? phase2AffiliationsMap.get(member.person_id) || []
                    : []
            })));

            await refreshPhase2ListCheck(enrichedMembers, churchId, deptId);

            setMembers(enrichedMembers);
        } catch (err) {
            console.error(err);
            setPhase2ListCheck({
                status: 'unavailable',
                legacyActiveCount: 0,
                phase2ActiveCount: 0,
                legacyActivePersonCount: 0,
                phase2ActivePersonCount: 0,
                issueCount: 0,
                message: 'Phase 2 목록 진단을 실행하지 못했습니다.'
            });
        } finally {
            setLoading(false);
        }
    };

    const refreshPhase2ListCheck = async (fetchedMembers: RosterMember[], churchId: string, deptId: string = 'all') => {
        const activeLegacyMembers = fetchedMembers.filter(member =>
            member.is_active !== false
        );
        const activeLegacyPersonIds = new Set(activeLegacyMembers.map(getRosterPersonKey));
        const activeLegacyPhase2PersonIds = new Set(
            activeLegacyMembers
                .map(member => member.phase2_person_id)
                .filter(isNonEmptyString)
        );
        const personIds = Array.from(new Set(fetchedMembers.map(member => member.phase2_person_id).filter(isNonEmptyString)));
        const activeLegacyPhase2Rows = activeLegacyMembers.filter(member => Boolean(member.phase2_person_id));

        if (fetchedMembers.length === 0) {
            setPhase2ListCheck({
                status: 'ok',
                legacyActiveCount: 0,
                phase2ActiveCount: 0,
                legacyActivePersonCount: 0,
                phase2ActivePersonCount: 0,
                issueCount: 0,
                message: '확인할 명부 row가 없습니다.'
            });
            return;
        }

        try {
            if (personIds.length === 0) {
                setPhase2ListCheck({
                    status: activeLegacyMembers.length === 0 ? 'ok' : 'warning',
                    legacyActiveCount: activeLegacyMembers.length,
                    phase2ActiveCount: 0,
                    legacyActivePersonCount: activeLegacyPersonIds.size,
                    phase2ActivePersonCount: 0,
                    issueCount: activeLegacyMembers.length,
                    message: activeLegacyMembers.length === 0
                        ? 'Phase 2 비교 대상이 없습니다.'
                        : '사람 연결이 없는 활성 명부가 있습니다.'
                });
                return;
            }

            if (deptId !== 'all') {
                const todayText = getKoreaDateText();
                const { data: seasons, error: seasonsError } = await supabase
                    .from('regrouping_seasons')
                    .select('id, title, effective_week_date, end_week_date')
                    .eq('church_id', churchId)
                    .eq('department_id', deptId)
                    .eq('status', 'applied')
                    .order('effective_week_date', { ascending: false })
                    .limit(20);

                if (seasonsError) throw seasonsError;

                const currentSeason = selectRelevantSeason((seasons || []) as CurrentSeasonRow[], todayText);
                const currentSeasonId = currentSeason?.id;

                if (currentSeasonId) {
                    const { data: planAssignments, error: planAssignmentsError } = await supabase
                        .from('regrouping_plan_assignments')
                        .select('id, person_id')
                        .eq('season_id', currentSeasonId)
                        .or('change_type.is.null,change_type.neq.removed');

                    if (planAssignmentsError) throw planAssignmentsError;

                    const planRows = (planAssignments || []) as CurrentSeasonPlanAssignmentRow[];
                    const check = buildCurrentSeasonPhase2ListCheck({
                        activeLegacyMembers: activeLegacyMembers.map(member => ({
                            id: member.id,
                            phase2PersonId: member.phase2_person_id,
                            personKey: getRosterPersonKey(member),
                        })),
                        planAssignments: planRows.map(row => ({
                            personId: row.person_id,
                        })),
                    });

                    setPhase2ListCheck({
                        status: check.issueCount === 0 ? 'ok' : 'warning',
                        legacyActiveCount: check.legacyActiveCount,
                        phase2ActiveCount: check.phase2ActiveCount,
                        legacyActivePersonCount: check.legacyActivePersonCount,
                        phase2ActivePersonCount: check.phase2ActivePersonCount,
                        issueCount: check.issueCount,
                        message: check.issueCount === 0
                            ? '조편성 시즌 기준의 사람 목록이 성도명부와 일치합니다.'
                            : `시즌 기준 누락 ${check.missingCount}명 / 추가 확인 ${check.extraCount}명`
                    });
                    return;
                }
            }

            const { data: memberships, error: membershipsError } = await supabase
                .from('memberships')
                .select('id, person_id, status, department_id, legacy_member_directory_id')
                .in('person_id', personIds)
                .eq('church_id', churchId)
                .eq('status', 'active');

            if (membershipsError) throw membershipsError;

            const relevantActiveMemberships = (memberships || []).filter(membership => {
                if (deptId !== 'all' && membership.department_id !== deptId) return false;
                return true;
            });
            const phase2ActivePersonIds = new Set(relevantActiveMemberships.map(membership => membership.person_id).filter(Boolean));

            const missingPhase2Count = activeLegacyPhase2Rows.filter(member => (
                member.phase2_person_id && !phase2ActivePersonIds.has(member.phase2_person_id)
            )).length + activeLegacyMembers.filter(member => !member.phase2_person_id).length;
            const extraPhase2Count = Array.from(phase2ActivePersonIds).filter(personId => (
                !activeLegacyPhase2PersonIds.has(personId)
            )).length;
            const issueCount = missingPhase2Count + extraPhase2Count;

            setPhase2ListCheck({
                status: issueCount === 0 ? 'ok' : 'warning',
                legacyActiveCount: activeLegacyMembers.length,
                phase2ActiveCount: relevantActiveMemberships.length,
                legacyActivePersonCount: activeLegacyPersonIds.size,
                phase2ActivePersonCount: phase2ActivePersonIds.size,
                issueCount,
                message: issueCount === 0
                    ? '현재 목록 범위의 실제 사람과 active 소속이 Phase 2와 일치합니다.'
                    : `누락 ${missingPhase2Count}건 / 추가 확인 ${extraPhase2Count}건`
            });
        } catch (error) {
            console.warn('Phase 2 list diagnostic unavailable:', error);
            setPhase2ListCheck({
                status: 'unavailable',
                legacyActiveCount: activeLegacyMembers.length,
                phase2ActiveCount: 0,
                legacyActivePersonCount: activeLegacyPersonIds.size,
                phase2ActivePersonCount: 0,
                issueCount: 0,
                message: 'Phase 2 목록 진단을 불러오지 못했습니다.'
            });
        }
    };



    const toggleGroupCollapse = (groupName: string) => {
        setCollapsedGroups(prev =>
            prev.includes(groupName)
                ? prev.filter(g => g !== groupName)
                : [...prev, groupName]
        );
    };

    const toggleDeptCollapse = (deptName: string) => {
        setCollapsedDepts(prev =>
            prev.includes(deptName)
                ? prev.filter(d => d !== deptName)
                : [...prev, deptName]
        );
    };

    const handleChurchChange = async (id: string, name: string) => {
        setCollapsedGroups([]);
        setCollapsedDepts([]);
        setCurrentChurchId(id);
        setCurrentChurchName(name);
        setIsChurchSelectOpen(false);
        setSelectedDeptId('all');
        setSelectedGroupId('all');

        updateQueryParams({ churchId: id, deptId: 'all', groupId: 'all' });

        await fetchDepartments(id);
        await fetchMembers(id, 'all');
    };

    const handleDeptChange = async (deptId: string) => {
        if (deptId === 'all' && !canViewAllDepartments) return;
        if (deptId !== 'all' && !departments.some(department => department.id === deptId)) return;
        setCollapsedGroups([]);
        setSelectedDeptId(deptId);
        setSelectedGroupId('all');
        setIsDeptSelectOpen(false);

        updateQueryParams({ deptId });

        if (currentChurchId) {
            await fetchGroups(deptId);
            await fetchMembers(currentChurchId, deptId);
        }
    };

    const handleGroupChange = (groupId: string) => {
        setSelectedGroupId(groupId);
        updateQueryParams({ groupId });
    };

    const handleBulkMove = async () => {
        const targetGroupId = targetGroupIdForMove === UNASSIGNED_MOVE_TARGET
            ? null
            : targetGroupIdForMove;
        if (!targetGroupIdForMove) {
            await dialog.alert('이동할 조 또는 미편성을 선택해 주세요.');
            return;
        }

        const selectedGroup = targetGroupId
            ? moveTargetGroups.find(g => g.id === targetGroupId)
            : null;
        if (targetGroupId && !selectedGroup) return;

        // Keep the canonical source snapshot for undo. The move RPC returns a
        // new membership id; the historical source row is never written again.
        const previousStates = members
            .filter(m => selectedMemberIds.includes(m.id))
            .map(m => ({ ...m }));

        setLoading(true);
        try {
            const effectiveWeekDate = currentListSeason?.effective_week_date || getKoreaDateText();
            const movedItems: MoveUndoItem[] = [];
            const failures: Array<{ member: MemberProfile; message: string }> = [];
            for (const member of previousStates) {
                try {
                    const membershipId = member.membership_id?.trim();
                    if (!membershipId) {
                        throw new Error('canonical membership_id가 없습니다. 목록을 새로고침해 주세요.');
                    }
                    const moved = await movePersonMembershipToGroup(supabase, {
                        membershipId,
                        targetGroupId,
                        targetDepartmentId: selectedGroup?.department_id,
                        effectiveWeekDate,
                    });
                    movedItems.push({
                        original: member,
                        movedMembershipId: moved.membership_id,
                        movedDepartmentId: moved.department_id,
                    });
                } catch (error) {
                    failures.push({
                        member,
                        message: error instanceof Error ? error.message : '알 수 없는 오류',
                    });
                }
            }

            if (movedItems.length > 0) {
                setIsMoveModalOpen(false);
                setLastAction({ type: 'move', data: movedItems });
                setShowUndo(true);
                setSelectedMemberIds([]);
                if (currentChurchId) await fetchMembers(currentChurchId, selectedDeptId);

                // Auto hide undo after 10s
                setTimeout(() => setShowUndo(false), 10000);
            }

            if (failures.length > 0) {
                const failureSummary = failures
                    .map(({ member, message }) => `${member.full_name}: ${message}`)
                    .join('\n');
                await dialog.alert(`성도 이동 결과: ${movedItems.length}명 성공, ${failures.length}명 실패\n${failureSummary}`);
            } else if (movedItems.length === 0) {
                await dialog.alert('이동할 성도의 canonical 소속 정보를 확인할 수 없습니다.');
            }
        } finally {
            setLoading(false);
        }
    };

    const handleUndo = async () => {
        if (!lastAction) return;
        setLoading(true);
        try {
            if (lastAction.type === 'move') {
                const effectiveWeekDate = currentListSeason?.effective_week_date || getKoreaDateText();
                const remaining: MoveUndoItem[] = [];
                const failures: Array<{ item: MoveUndoItem; message: string }> = [];
                for (const item of lastAction.data) {
                    try {
                        await movePersonMembershipToGroup(supabase, {
                            membershipId: item.movedMembershipId,
                            targetGroupId: item.original.group_id ?? null,
                            targetDepartmentId: item.original.department_id,
                            effectiveWeekDate,
                        });
                    } catch (error) {
                        remaining.push(item);
                        failures.push({
                            item,
                            message: error instanceof Error ? error.message : '알 수 없는 오류',
                        });
                    }
                }

                if (remaining.length > 0) {
                    setLastAction({ type: 'move', data: remaining });
                } else {
                    setLastAction(null);
                    setShowUndo(false);
                }
                if (currentChurchId) await fetchMembers(currentChurchId, selectedDeptId);

                if (failures.length > 0) {
                    const failureSummary = failures
                        .map(({ item, message }) => `${item.original.full_name}: ${message}`)
                        .join('\n');
                    await dialog.alert(`성도 이동 되돌리기 결과: ${lastAction.data.length - failures.length}명 성공, ${failures.length}명 실패\n${failureSummary}`);
                    return;
                }
                await dialog.alert('작업이 취소되었습니다.');
            } else if (lastAction.type === 'archive') {
                // Restore archived members.
                const restoredIds = [];
                const restoredKeys = new Set<string>();
                for (const item of lastAction.data) {
                    const key = `${getRosterPersonKey(item)}:${item.church_id}:${item.department_id}`;
                    if (restoredKeys.has(key)) continue;
                    restoredKeys.add(key);
                    const affectedIds = await setMemberDepartmentActive(item, true);
                    restoredIds.push(...affectedIds);
                }
                await assertMemberWritePersisted(
                    supabase,
                    restoredIds,
                    '성도 부서 소속 비활성화 되돌리기'
                );

                setLastAction(null);
                setShowUndo(false);
                if (currentChurchId) await fetchMembers(currentChurchId, selectedDeptId);
                await dialog.alert('작업이 취소되었습니다.');
            }
        } catch (err) {
            console.error(err);
            await dialog.alert('되돌리기 중 오류가 발생했습니다.');
        } finally {
            setLoading(false);
        }
    };

    const rosterDisplayMembers = useMemo(() => {
        if (filterActive !== 'all') return members;

        const rowsByPerson = new Map<string, RosterMember[]>();
        members.forEach((member) => {
            const key = getRosterPersonKey(member);
            const rows = rowsByPerson.get(key) || [];
            rows.push(member);
            rowsByPerson.set(key, rows);
        });

        const visibleRows: RosterMember[] = [];
        rowsByPerson.forEach((rows) => {
            const hasActiveMembership = rows.some(row => (row.phase2_affiliations || []).length > 0);
            if (hasActiveMembership) {
                const assignedActiveRows = rows.filter(row =>
                    row.is_active !== false &&
                    Boolean(row.group_name) &&
                    row.group_name !== '미정'
                );
                visibleRows.push(...(assignedActiveRows.length > 0 ? assignedActiveRows : [selectPreferredInactiveRosterRow(rows)]));
                return;
            }

            const fallbackRow = selectPreferredInactiveRosterRow(rows);
            if (fallbackRow) visibleRows.push(fallbackRow);
        });

        return visibleRows;
    }, [filterActive, members]);

    const filteredMembers = rosterDisplayMembers.filter(m => {
        const matchesSearch = m.full_name?.toLowerCase().includes(searchTerm.toLowerCase());
        const matchesGroup = selectedGroupId === 'all' || m.group_name === groups.find(g => g.id === selectedGroupId)?.name;
        const matchesStatus = filterStatus === 'all'
            ? true
            : filterStatus === 'linked' ? m.is_linked : !m.is_linked;

        const matchesRole = filterRole === 'all'
            ? true
            : m.role_in_group === filterRole;

        const matchesActive = filterActive === 'all'
            ? true
            : filterActive === 'active' ? m.is_active !== false : m.is_active === false;

        return matchesSearch && matchesGroup && matchesStatus && matchesRole && matchesActive;
    }).sort((a, b) => {
        // Priority 1: If sorted by family OR in couple mode, use family grouping
        if (sortBy === 'family' || (sortBy === 'name' && deptProfileMode === 'couple')) {
            const getFamilyKey = (m: RosterMember) => {
                if (m.family_id) return m.family_id;
                if (m.spouse_name) {
                    // Create a stable key from both names so husband/wife get same key
                    return [m.full_name, m.spouse_name].sort().join('_');
                }
                return `single_${m.id}`;
            };
            const keyA = getFamilyKey(a);
            const keyB = getFamilyKey(b);
            const familyDiff = keyA.localeCompare(keyB);
            if (familyDiff !== 0) return familyDiff;
        }

        if (sortBy === 'name' || sortBy === 'family') {
            return a.full_name.localeCompare(b.full_name);
        }
        if (sortBy === 'group') return (a.group_name || '').localeCompare(b.group_name || '');
        if (sortBy === 'role') return (a.role_in_group || '').localeCompare(b.role_in_group || '');
        return 0;
    });

    // 3. Deduplicate by person_id to create 'Master List'
    const masterMembers = useMemo(() => {
        const map = new Map<string, RosterMember>();
        filteredMembers.forEach((m: RosterMember) => {
            const key = getRosterPersonKey(m);
            // If already exists, keep the one with group info or preferred metadata
            if (!map.has(key)) {
                map.set(key, m);
            } else if (!map.get(key)?.group_name && m.group_name) {
                map.set(key, m);
            }
        });
        return Array.from(map.values());
    }, [filteredMembers]);

    useEffect(() => {
        setIsGroupedView(selectedDeptId !== 'all');
    }, [selectedDeptId]);

    const groupedData = useMemo(() => {
        if (!isGroupedView) return null;

        const groups: Record<string, RosterMember[]> = {};
        const sourceMembers = selectedDeptId === 'all' ? masterMembers : filteredMembers;

        sourceMembers.forEach((m: RosterMember) => {
            const groupName = selectedDeptId === 'all'
                ? m.departments?.name || '부서 미정'
                : m.group_name || '미배정';
            if (!groups[groupName]) groups[groupName] = [];
            groups[groupName].push(m);
        });
        return groups;
    }, [filteredMembers, masterMembers, isGroupedView, selectedDeptId]);

    const visibleMembers = isGroupedView && selectedDeptId !== 'all' ? filteredMembers : masterMembers;
    const groupedCountUnit = selectedDeptId === 'all' ? '명' : '개 소속';
    const groupedModeLabel = selectedDeptId === 'all' ? '부서별 모드' : '조별 모드';

    const toggleMemberSelection = (id: string) => {
        setSelectedMemberIds(prev =>
            prev.includes(id) ? prev.filter(mid => mid !== id) : [...prev, id]
        );
    };

    const toggleAllMembers = () => {
        if (selectedMemberIds.length === visibleMembers.length) {
            setSelectedMemberIds([]);
        } else {
            setSelectedMemberIds(visibleMembers.map((m: RosterMember) => m.id));
        }
    };

    const setMemberDepartmentActive = async (member: RosterMember, isActive: boolean) => {
        const personId = member.person_id || member.phase2_person_id;
        if (!personId || !member.church_id || !member.department_id) {
            throw new Error('성도의 소속 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
        }
        return setPersonDepartmentActiveStatus(supabase, {
            personId,
            churchId: member.church_id,
            departmentId: member.department_id,
            isActive,
        });
    };

    const handleDeleteMember = async (id: string) => {
        const targetMember = members.find(member => member.id === id);
        if (!targetMember) return;
        if (!(await dialog.confirm('이 사람의 현재 부서 소속 전체를 비활성화하시겠습니까? 여러 조 소속이 있으면 함께 비활성화되고, 출석/기도 기록은 보존됩니다.', { destructive: true }))) return;
        try {
            const affectedIds = await setMemberDepartmentActive(targetMember, false);
            await assertMemberWritePersisted(
                supabase,
                affectedIds,
                '성도 부서 소속 비활성화'
            );
            if (currentChurchId) fetchMembers(currentChurchId, selectedDeptId);
        } catch (err) {
            await dialog.alert('비활성화 중 오류가 발생했습니다.');
        }
    };

    const handleRenameGroup = async (groupId: string, currentName: string) => {
        const newName = await dialog.prompt('변경할 조 이름을 입력하세요.', {
            defaultValue: currentName,
            title: '조 이름 변경',
            inputLabel: '조 이름',
            required: true,
        });
        if (!newName || newName === currentName) return;

        try {
            await updateGroupDetails(supabase, groupId, { name: newName });
            if (currentChurchId) {
                await fetchGroups(selectedDeptId);
                await fetchMembers(currentChurchId, selectedDeptId);
            }
        } catch (err) {
            console.error(err);
            await dialog.alert('이름 변경 중 오류가 발생했습니다.');
        }
    };


    if (loading) {
        return (
            <div className="p-32 flex flex-col items-center justify-center gap-6 text-center">
                <Loader2 className="w-12 h-12 text-groo-600 dark:text-groo-500 animate-spin" />
                <p className="text-slate-400 dark:text-slate-500 font-black uppercase tracking-[0.2em] text-xs">페이지 로딩 중...</p>
            </div>
        );
    }

    const selectedDepartmentName = departments.find(d => d.id === selectedDeptId)?.name || (selectedDeptId === 'all' ? '교회 전체' : '부서');
    const memberListSeasonPeriodLabel = formatSeasonPeriodLabel(currentListSeason);
    const openMemberListSeason = () => {
        if (!currentListSeason?.id || !currentChurchId || selectedDeptId === 'all') return;
        const params = new URLSearchParams({
            seasonId: currentListSeason.id,
            churchId: currentChurchId,
            deptId: selectedDeptId,
        });
        router.push(`/regrouping?${params.toString()}`);
    };

    return (
        <div className="space-y-8 sm:space-y-10 max-w-7xl mx-auto">
            {permissionMessage && <div role="status" className="flex items-start gap-3 rounded-2xl border border-slate-200 bg-slate-50 px-4 py-3 text-sm font-semibold leading-6 text-slate-600"><ShieldCheck className="mt-0.5 h-4 w-4 shrink-0" />{permissionMessage}</div>}
            <header className="space-y-8">
                <div className="flex flex-col md:flex-row md:items-end justify-between gap-6">
                    <div className="space-y-2.5">
                        <h1 className="text-3xl sm:text-4xl font-black text-slate-900 dark:text-white tracking-tighter">성도 명부</h1>
                        <div className="flex flex-wrap items-center gap-2">
                            <span className="text-xs sm:text-sm font-extrabold tracking-tight text-slate-500 dark:text-slate-400">
                                <span className="text-slate-900 dark:text-white">{currentChurchName || '교회 선택 필요'}</span>
                                <span className="mx-1.5 text-slate-300">·</span>
                                <span className="text-slate-900 dark:text-white">{selectedDepartmentName}</span>
                                <span className="ml-1.5 text-slate-400">성도 명부</span>
                            </span>
                            {selectedDeptId !== 'all' && currentListSeason && (
                                <SeasonBadge
                                    title={currentListSeason.title || '현재 시즌'}
                                    periodLabel={memberListSeasonPeriodLabel}
                                    onClick={openMemberListSeason}
                                />
                            )}
                        </div>
                    </div>
                    <div className="flex items-center gap-2 sm:gap-3">
                        <Tooltip content="이미지나 CSV 파일을 분석하여 여러 성도를 한 번에 등록합니다.">
                            <button
                                onClick={() => setIsBatchModalOpen(true)}
                                disabled={!currentChurchId || !hasDepartmentScope}
                                className="flex items-center gap-2 px-4 h-[44px] bg-white dark:bg-slate-900 text-groo-600 dark:text-white border border-groo-100 dark:border-slate-800 rounded-xl font-bold text-[11px] sm:text-xs hover:bg-slate-50 dark:hover:bg-slate-800 transition-all shadow-sm active:scale-95 disabled:opacity-50 whitespace-nowrap"
                            >
                                <Sparkles className="w-4 h-4 text-groo-500" />
                                <span className="hidden xs:inline">스마트 등록 (AI)</span>
                                <span className="xs:hidden">AI 등록</span>
                            </button>
                        </Tooltip>
                        <Tooltip content="새로운 성도 정보를 한 명씩 직접 입력하여 등록합니다.">
                            <button data-groo-variant="brandSolid"
                                onClick={() => setIsAddModalOpen(true)}
                                disabled={!currentChurchId || !hasDepartmentScope}
                                className="flex items-center gap-2 px-4 h-[44px] text-white rounded-xl font-bold text-[11px] sm:text-xs transition-all shadow-md shadow-orange-900/10 active:scale-95 disabled:opacity-50 whitespace-nowrap"
                            >
                                <UserPlus className="w-4 h-4" />
                                <span>개별 성도 추가</span>
                            </button>
                        </Tooltip>
                    </div>
                </div>

                {isMaster && (
                    <div className="flex flex-col xl:flex-row gap-6 items-stretch">
                        {/* Selection Group - Left side (Red box in Photo 2) - Visible only to Master */}
                        <div className="flex-1 bg-white dark:bg-[#111827]/40 p-5 sm:p-6 rounded-2xl border border-slate-200 dark:border-slate-800 shadow-sm">
                            <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                                {/* Church Selection */}
                                <div className="relative group/select">
                                    <div className="absolute left-4 top-1/2 -translate-y-1/2 w-8 h-8 bg-groo-50 dark:bg-groo-500/10 rounded-lg flex items-center justify-center">
                                        <Church className="w-4 h-4 text-groo-600 dark:text-groo-400" />
                                    </div>
                                    <button
                                        onClick={() => setIsChurchSelectOpen(!isChurchSelectOpen)}
                                        className="w-full h-[56px] pl-14 pr-10 bg-slate-50/50 dark:bg-slate-900/40 border border-slate-200 dark:border-slate-800 rounded-2xl font-black text-xs text-slate-900 dark:text-white text-left transition-all hover:border-groo-500/30 shadow-none flex items-center"
                                    >
                                        {currentChurchName}
                                    </button>
                                    <div className="absolute right-4 top-1/2 -translate-y-1/2 pointer-events-none">
                                        <ChevronDown className={cn("w-4 h-4 text-slate-400 transition-transform duration-300", isChurchSelectOpen && "rotate-180")} />
                                    </div>
                                    {isChurchSelectOpen && (
                                        <div className="absolute top-full left-0 right-0 mt-2 bg-white dark:bg-slate-950 border border-slate-200 dark:border-slate-800 rounded-2xl shadow-2xl z-[80] overflow-hidden animate-in fade-in slide-in-from-top-2">
                                            <div className="max-h-64 overflow-y-auto p-1.5">
                                                {churches.map(c => (
                                                    <button
                                                        key={c.id}
                                                        onClick={() => { handleChurchChange(c.id, c.name); setIsChurchSelectOpen(false); }}
                                                        className={cn(
                                                            "w-full flex items-center gap-3 px-4 py-3 rounded-xl text-left font-bold text-xs transition-colors",
                                                            currentChurchId === c.id ? "bg-groo-50 dark:bg-groo-500/10 text-groo-600" : "hover:bg-slate-50 dark:hover:bg-slate-800 text-slate-600 dark:text-slate-400"
                                                        )}
                                                    >
                                                        {c.name}
                                                    </button>
                                                ))}
                                            </div>
                                        </div>
                                    )}
                                    <div className="absolute -top-2 left-4 px-1.5 bg-white dark:bg-[#111827] text-[8px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest">Church</div>
                                </div>

                                {/* Department Selection */}
                                <div className="relative group/select">
                                    <div className="absolute left-4 top-1/2 -translate-y-1/2 w-8 h-8 bg-groo-50 dark:bg-groo-500/10 rounded-lg flex items-center justify-center">
                                        <Layers className="w-4 h-4 text-groo-600 dark:text-groo-400" />
                                    </div>
                                    <select
                                        className="w-full h-[56px] pl-14 pr-10 bg-slate-50/50 dark:bg-slate-900/40 border border-slate-200 dark:border-slate-800 rounded-2xl font-black text-xs text-slate-900 dark:text-white appearance-none transition-all focus:ring-2 focus:ring-teal-500/20 outline-none hover:border-groo-500/30 shadow-none"
                                        value={selectedDeptId}
                                        onChange={(e) => handleDeptChange(e.target.value)}
                                    >
                                        {canViewAllDepartments && <option value="all">전체 부서 보기</option>}
                                        {departments.map(d => <option key={d.id} value={d.id}>{d.name}</option>)}
                                    </select>
                                    <div className="absolute right-4 top-1/2 -translate-y-1/2 pointer-events-none">
                                        <ChevronDown className="w-4 h-4 text-slate-400 group-hover/select:text-groo-500 transition-colors" />
                                    </div>
                                    <div className="absolute -top-2 left-4 px-1.5 bg-white dark:bg-[#111827] text-[8px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest">Department</div>
                                </div>
                            </div>
                        </div>
                    </div>
                )}
            </header>

            {/* Filters and Search Toolbar */}
            <div className="flex flex-col gap-4 sm:gap-6 px-1">
                <div className="flex flex-col lg:flex-row gap-3 items-stretch lg:items-center bg-white dark:bg-[#111827]/60 p-3 sm:p-5 rounded-[24px] sm:rounded-3xl border border-slate-200 dark:border-slate-800/80 shadow-sm">
                    {/* Search Field */}
                    <div className="flex-1 relative group">
                        <div className="absolute left-5 top-1/2 -translate-y-1/2">
                            <Search className="w-4 h-4 text-slate-400 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                        </div>
                        <input
                            type="text"
                            placeholder="이름으로 성도 검색..."
                            value={searchTerm}
                            onChange={(e) => {
                                setSearchTerm(e.target.value);
                                updateQueryParams({ q: e.target.value });
                            }}
                            className="w-full pl-12 pr-12 py-3 sm:py-3.5 bg-slate-50/50 dark:bg-slate-900/40 border border-slate-100 dark:border-slate-800 rounded-[18px] sm:rounded-[24px] text-slate-900 dark:text-white font-bold placeholder:text-slate-400 focus:outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)] transition-all text-sm"
                        />
                        {searchTerm && (
                            <button
                                onClick={() => {
                                    setSearchTerm('');
                                    updateQueryParams({ q: '' });
                                }}
                                className="absolute right-4 top-1/2 -translate-y-1/2 p-1.5 bg-slate-200/50 dark:bg-slate-700/50 hover:bg-slate-300 dark:hover:bg-slate-600 rounded-lg text-slate-500 transition-all"
                            >
                                <X className="w-3.5 h-3.5" />
                            </button>
                        )}
                    </div>

                    <Tooltip content={isGroupedView ? "모든 성도를 한 번에 나열하여 확인합니다." : selectedDeptId === 'all' ? "성도를 부서별로 묶어서 확인합니다." : "성도를 조별 소속 기준으로 묶어서 확인합니다."}>
                        <button
                            onClick={() => setIsGroupedView(!isGroupedView)}
                            className={cn(
                                "flex items-center gap-2 h-[48px] px-5 rounded-[18px] sm:rounded-[24px] font-black text-xs transition-all border shrink-0",
                                isGroupedView
                                    ? "bg-[var(--groo-seed-bg-brand-weak)] dark:bg-[var(--groo-seed-bg-brand-weak)] border-[var(--groo-seed-stroke-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] shadow-sm"
                                    : "bg-slate-50/50 dark:bg-slate-900/40 border-slate-100 dark:border-slate-800 text-slate-600 dark:text-slate-400 hover:bg-white dark:hover:bg-slate-800"
                            )}
                            title={""}
                        >
                            {isGroupedView ? <LayoutGrid className="w-4 h-4 text-[var(--groo-seed-fg-brand-contrast)]" /> : <Layout className="w-4 h-4" />}
                            <span>{isGroupedView ? groupedModeLabel : '목록 모드'}</span>
                        </button>
                    </Tooltip>

                    {/* Sorting Dropdown */}
                    <div className="flex-1 sm:flex-none relative min-w-[120px]">
                        <button
                            onClick={() => setIsSortOpen(!isSortOpen)}
                            className="w-full flex items-center justify-between px-4 py-3 sm:py-3.5 bg-slate-50/50 dark:bg-slate-900/40 border border-slate-100 dark:border-slate-800 rounded-[18px] sm:rounded-[24px] text-slate-900 dark:text-white font-black text-[10px] sm:text-xs transition-all hover:bg-white dark:hover:bg-slate-800 cursor-pointer"
                        >
                            <div className="flex items-center gap-2">
                                <ArrowUpDown className="w-3.5 h-3.5 text-groo-500" />
                                <span>{sortBy === 'name' ? '이름순' : sortBy === 'group' ? '조별순' : sortBy === 'role' ? '역할순' : '부부/가족순'}</span>
                            </div>
                            <ChevronDown className={cn("w-3.5 h-3.5 text-slate-400 transition-transform", isSortOpen && "rotate-180")} />
                        </button>

                        {isSortOpen && (
                            <div className="absolute top-full mt-2 right-0 left-0 sm:left-auto sm:w-48 z-[60] bg-white dark:bg-slate-950 border border-slate-200 dark:border-slate-800 rounded-2xl shadow-2xl overflow-hidden animate-in fade-in slide-in-from-top-2">
                                <div className="p-1.5">
                                    {[
                                        { id: 'name', label: '이름순' },
                                        { id: 'family', label: '부부/가족순' },
                                        { id: 'group', label: '조별순' },
                                        { id: 'role', label: '역할순' }
                                    ].map(item => (
                                        <button
                                            key={item.id}
                                            onClick={() => {
                                                setSortBy(item.id as 'name' | 'group' | 'role' | 'family');
                                                setIsSortOpen(false);
                                                updateQueryParams({ sort: item.id });
                                            }}
                                            className={cn(
                                                "w-full px-4 py-2.5 rounded-xl text-left font-bold text-xs transition-colors",
                                                sortBy === item.id ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)]" : "hover:bg-slate-50 dark:hover:bg-slate-800 text-slate-600 dark:text-slate-400"
                                            )}
                                        >
                                            {item.label}
                                        </button>
                                    ))}
                                </div>
                            </div>
                        )}
                    </div>

                    {/* Filter Dropdown */}
                    <div className="flex-1 sm:flex-none relative min-w-[120px]">
                        <button
                            onClick={() => setIsFilterOpen(!isFilterOpen)}
                            className="w-full flex items-center justify-between px-4 py-3 sm:py-3.5 bg-slate-50/50 dark:bg-slate-900/40 border border-slate-100 dark:border-slate-800 rounded-[18px] sm:rounded-[24px] text-slate-900 dark:text-white font-black text-[10px] sm:text-xs transition-all hover:bg-white dark:hover:bg-slate-800 cursor-pointer"
                        >
                            <div className="flex items-center gap-2">
                                <Filter className="w-3.5 h-3.5 text-groo-500" />
                                <span>{filterStatus === 'all' ? '전체 상태' : filterStatus === 'linked' ? '앱 연동됨' : '미가입'}</span>
                            </div>
                            <ChevronDown className={cn("w-3.5 h-3.5 text-slate-400 transition-transform", isFilterOpen && "rotate-180")} />
                        </button>

                        {isFilterOpen && (
                            <div className="absolute top-full mt-2 right-0 sm:w-[320px] z-[60] bg-white dark:bg-slate-950 border border-slate-200 dark:border-slate-800 rounded-2xl shadow-2xl overflow-hidden animate-in fade-in slide-in-from-top-2">
                                <div className="p-4 space-y-4">
                                    <div className="space-y-2">
                                        <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">앱 가입 상태</p>
                                        <div className="flex flex-wrap gap-1.5">
                                            {[
                                                { id: 'all', label: '전체' },
                                                { id: 'linked', label: '앱 연동' },
                                                { id: 'not_linked', label: '미가입' }
                                            ].map((item: { id: string; label: string }) => (
                                                <button
                                                    key={item.id}
                                                    onClick={() => setFilterStatus(item.id as 'all' | 'linked' | 'not_linked')}
                                                    className={cn(
                                                        "px-3 py-1.5 rounded-lg text-[10px] font-bold transition-colors",
                                                        filterStatus === item.id ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]" : "bg-slate-50 dark:bg-slate-900 text-slate-500 hover:bg-slate-100"
                                                    )}
                                                >
                                                    {item.label}
                                                </button>
                                            ))}
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">조직 역할</p>
                                        <div className="flex flex-wrap gap-1.5">
                                            {[
                                                { id: 'all', label: '전체' },
                                                { id: 'leader', label: '조장' },
                                                { id: 'member', label: '조원' }
                                            ].map((item: { id: string; label: string }) => (
                                                <button
                                                    key={item.id}
                                                    onClick={() => setFilterRole(item.id as 'all' | 'leader' | 'member')}
                                                    className={cn(
                                                        "px-3 py-1.5 rounded-lg text-[10px] font-bold transition-colors",
                                                        filterRole === item.id ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]" : "bg-slate-50 dark:bg-slate-900 text-slate-500 hover:bg-slate-100"
                                                    )}
                                                >
                                                    {item.label}
                                                </button>
                                            ))}
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">활성 상태</p>
                                        <div className="flex flex-wrap gap-1.5">
                                            {[
                                                { id: 'all', label: '전체' },
                                                { id: 'active', label: '활성 성도' },
                                                { id: 'inactive', label: '비활성 성도' }
                                            ].map((item: { id: string; label: string }) => (
                                                <button
                                                    key={item.id}
                                                    onClick={() => setFilterActive(item.id as 'all' | 'active' | 'inactive')}
                                                    className={cn(
                                                        "px-3 py-1.5 rounded-lg text-[10px] font-bold transition-colors",
                                                        filterActive === item.id ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]" : "bg-slate-50 dark:bg-slate-900 text-slate-500 hover:bg-slate-100"
                                                    )}
                                                >
                                                    {item.label}
                                                </button>
                                            ))}
                                        </div>
                                    </div>

                                    <div className="pt-2 border-t border-slate-100 dark:border-slate-800">
                                        <button
                                            onClick={() => setIsFilterOpen(false)}
                                            className="w-full py-2 bg-slate-900 dark:bg-white text-white dark:text-slate-900 rounded-xl text-[10px] font-black uppercase tracking-widest"
                                        >
                                            필터 적용
                                        </button>
                                    </div>
                                </div>
                            </div>
                        )}
                    </div>
                </div>

                <div className="grid grid-cols-1 sm:grid-cols-3 gap-3">
                    <div className="p-4 rounded-[22px] bg-white dark:bg-[#111827]/60 border border-slate-200 dark:border-slate-800 shadow-sm">
                        <p className="text-[9px] font-black text-slate-400 uppercase tracking-[0.2em]">성도 수</p>
                        <p className="mt-1 text-2xl font-black text-slate-900 dark:text-white">{masterMembers.length}명</p>
                        <p className="mt-1 text-[10px] font-bold text-slate-500 dark:text-slate-400">현재 필터에서 중복 소속을 합친 사람 수</p>
                    </div>
                    <div className="p-4 rounded-[22px] bg-white dark:bg-[#111827]/60 border border-slate-200 dark:border-slate-800 shadow-sm">
                        <p className="text-[9px] font-black text-slate-400 uppercase tracking-[0.2em]">소속 항목</p>
                        <p className="mt-1 text-2xl font-black text-slate-900 dark:text-white">{filteredMembers.length}개</p>
                        <p className="mt-1 text-[10px] font-bold text-slate-500 dark:text-slate-400">부서·조 소속을 기준으로 본 항목 수</p>
                    </div>
                    <div className="p-4 rounded-[22px] bg-white dark:bg-[#111827]/60 border border-slate-200 dark:border-slate-800 shadow-sm">
                        <p className="text-[9px] font-black text-slate-400 uppercase tracking-[0.2em]">현재 활동</p>
                        <p className="mt-1 text-2xl font-black text-slate-900 dark:text-white">{phase2ListCheck.phase2ActivePersonCount}명</p>
                        <p className="mt-1 text-[10px] font-bold text-slate-500 dark:text-slate-400">활성 소속이 있는 사람 수</p>
                    </div>
                </div>

                {phase2ListCheck.status !== 'ok' && (
                <div className={cn(
                    "rounded-[24px] border p-4 sm:p-5 flex flex-col sm:flex-row sm:items-center justify-between gap-4 shadow-sm",
                    phase2ListCheck.status === 'warning'
                        ? "bg-rose-50/80 dark:bg-rose-500/10 border-rose-100 dark:border-rose-500/20"
                        : phase2ListCheck.status === 'unavailable'
                            ? "bg-amber-50/80 dark:bg-amber-500/10 border-amber-100 dark:border-amber-500/20"
                            : "bg-emerald-50/80 dark:bg-emerald-500/10 border-emerald-100 dark:border-emerald-500/20"
                )}>
                    <div className="flex items-start gap-3">
                        <div className={cn(
                            "w-10 h-10 rounded-2xl flex items-center justify-center shrink-0",
                            phase2ListCheck.status === 'warning'
                                ? "bg-rose-100 text-rose-600 dark:bg-rose-500/20 dark:text-rose-300"
                                : phase2ListCheck.status === 'unavailable'
                                    ? "bg-amber-100 text-amber-600 dark:bg-amber-500/20 dark:text-amber-300"
                                    : "bg-emerald-100 text-emerald-600 dark:bg-emerald-500/20 dark:text-emerald-300"
                        )}>
                            {phase2ListCheck.status === 'warning' ? <ShieldCheck className="w-5 h-5" /> : <CheckCircle2 className="w-5 h-5" />}
                        </div>
                        <div className="space-y-1">
                            <div className="flex items-center gap-2">
                                <p className="text-[10px] font-black uppercase tracking-[0.2em] text-slate-500 dark:text-slate-300">
                                    Phase 2 목록 진단
                                </p>
                                <span className="px-2 py-0.5 rounded-lg bg-white/70 dark:bg-slate-900/50 text-[8px] font-black text-slate-400 uppercase tracking-widest">
                                    Read Only
                                </span>
                            </div>
                            <p className={cn(
                                "text-xs sm:text-sm font-black",
                                phase2ListCheck.status === 'warning'
                                    ? "text-rose-700 dark:text-rose-300"
                                    : phase2ListCheck.status === 'unavailable'
                                        ? "text-amber-700 dark:text-amber-300"
                                        : "text-emerald-700 dark:text-emerald-300"
                            )}>
                                {phase2ListCheck.message}
                            </p>
                            <p className="text-[10px] font-bold text-slate-500 dark:text-slate-400">
                                현재 교회/부서 로드 범위에서 성도명부와 현재 시즌 조편성 기준을 함께 비교합니다. 기존 명부 기능에는 영향을 주지 않습니다.
                            </p>
                        </div>
                    </div>
                    <div className="grid grid-cols-3 gap-2 sm:min-w-[280px]">
                        <div className="p-3 rounded-2xl bg-white/70 dark:bg-slate-900/40 border border-white/80 dark:border-slate-800">
                            <p className="text-[8px] font-black text-slate-400 uppercase tracking-widest">legacy people</p>
                            <p className="text-lg font-black text-slate-900 dark:text-white">{phase2ListCheck.legacyActivePersonCount}</p>
                            <p className="text-[8px] font-bold text-slate-400">{phase2ListCheck.legacyActiveCount} rows</p>
                        </div>
                        <div className="p-3 rounded-2xl bg-white/70 dark:bg-slate-900/40 border border-white/80 dark:border-slate-800">
                            <p className="text-[8px] font-black text-slate-400 uppercase tracking-widest">phase2 people</p>
                            <p className="text-lg font-black text-slate-900 dark:text-white">{phase2ListCheck.phase2ActivePersonCount}</p>
                            <p className="text-[8px] font-bold text-slate-400">{phase2ListCheck.phase2ActiveCount} rows</p>
                        </div>
                        <div className="p-3 rounded-2xl bg-white/70 dark:bg-slate-900/40 border border-white/80 dark:border-slate-800">
                            <p className="text-[8px] font-black text-slate-400 uppercase tracking-widest">issues</p>
                            <p className={cn(
                                "text-lg font-black",
                                phase2ListCheck.issueCount > 0 ? "text-rose-600 dark:text-rose-300" : "text-slate-900 dark:text-white"
                            )}>
                                {phase2ListCheck.issueCount}
                            </p>
                        </div>
                    </div>
                </div>
                )}
            </div>

            {/* Group Tabs (Only visible when a department is selected) */}
            {
                selectedDeptId !== 'all' && departments.length > 0 && (
                    <div className="relative group/tabs w-full max-w-full overflow-hidden min-w-0">
                        <div className="bg-white dark:bg-[#111827]/40 p-1.5 sm:p-2 rounded-[20px] sm:rounded-2xl border border-slate-200 dark:border-slate-800 shadow-sm relative min-w-0 overflow-hidden">
                            <div className="flex items-center gap-1 overflow-x-auto px-2 relative z-10 scroll-smooth min-w-0
                                [&::-webkit-scrollbar]:h-1.5
                                [&::-webkit-scrollbar-track]:bg-slate-50/50
                                [&::-webkit-scrollbar-track]:dark:bg-slate-900/20
                                [&::-webkit-scrollbar-track]:rounded-full
                                [&::-webkit-scrollbar-thumb]:bg-slate-200
                                [&::-webkit-scrollbar-thumb]:dark:bg-slate-800/80
                                [&::-webkit-scrollbar-thumb]:rounded-full
                                hover:[&::-webkit-scrollbar-thumb]:bg-groo-500/40
                                transition-all"
                            >
                                <button
                                    onClick={() => handleGroupChange('all')}
                                    className={cn("px-5 py-2 sm:py-2.5 rounded-[15px] sm:rounded-[24px] text-[10px] sm:text-[11px] font-black uppercase tracking-widest transition-all whitespace-nowrap flex-shrink-0 cursor-pointer",
                                        selectedGroupId === 'all'
                                            ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                            : "text-slate-500 hover:bg-slate-100 dark:text-slate-400 dark:hover:bg-slate-800"
                                    )}
                                >
                                    전체 조 보기
                                </button>
                                <div className="w-px h-4 bg-slate-200 dark:bg-slate-800 mx-1 flex-shrink-0" />
                                {groups.map(group => (
                                    <div key={group.id} className="group relative flex-shrink-0">
                                        <button
                                            onClick={() => handleGroupChange(group.id)}
                                            className={cn("px-5 py-2 sm:py-2.5 rounded-[15px] sm:rounded-[24px] text-[10px] sm:text-[11px] font-black uppercase tracking-widest transition-all whitespace-nowrap border border-transparent flex-shrink-0 cursor-pointer",
                                                selectedGroupId === group.id
                                                    ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] border-[var(--groo-seed-stroke-brand-weak)] shadow-sm"
                                                    : "text-slate-500 hover:text-slate-700 dark:text-slate-400 dark:hover:text-slate-200 hover:bg-slate-50 dark:hover:bg-slate-800/50"
                                            )}
                                        >
                                            {group.name}
                                        </button>
                                        <button
                                            onClick={(e) => { e.stopPropagation(); handleRenameGroup(group.id, group.name); }}
                                            className="absolute -top-1 -right-1 w-5 h-5 bg-white dark:bg-slate-700 border border-slate-200 dark:border-slate-600 rounded-full flex items-center justify-center opacity-0 group-hover:opacity-100 transition-all hover:text-groo-600 shadow-lg"
                                        >
                                            <Edit3 className="w-2.5 h-2.5" />
                                        </button>
                                    </div>
                                ))}
                            </div>
                            {/* Right Fade Gradient - Fixed to match rounded corners */}
                            <div className="absolute right-0 top-0 bottom-0 w-16 bg-gradient-to-l from-white dark:from-[#131b2e] to-transparent z-20 pointer-events-none opacity-0 group-hover/tabs:opacity-100 transition-opacity rounded-r-[20px] sm:rounded-r-[32px]" />
                        </div>
                    </div>
                )
            }
            {/* Members List Table */}
            <div className="relative z-0 bg-white dark:bg-[#111827]/60 backdrop-blur-xl rounded-2xl sm:rounded-3xl border border-slate-200 dark:border-slate-800/80 shadow-xl">
                <div className="max-w-full overflow-x-auto overscroll-x-contain">
                    <table className="w-full text-left border-collapse">
                        <thead>
                            <tr className="bg-slate-50 dark:bg-slate-900/40 border-b border-slate-200 dark:border-slate-800/60">
                                <th className="pl-6 sm:pl-8 py-4 w-10">
                                    <button onClick={toggleAllMembers} className="text-slate-400 hover:text-groo-600 transition-colors">
                                        {selectedMemberIds.length === visibleMembers.length ? <CheckSquare className="w-5 h-5 text-groo-600" /> : <Square className="w-5 h-5" />}
                                    </button>
                                </th>
                                <th className="px-4 sm:px-6 py-4 text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em]">성도 이름</th>
                                <th className="px-4 sm:px-6 py-4 text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] hidden md:table-cell">가족 정보</th>
                                <th className="px-4 sm:px-6 py-4 text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] hidden sm:table-cell">소속 정보</th>
                                <th className="px-4 sm:px-6 py-4 text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] hidden lg:table-cell">앱 가입 상태</th>
                                <th className="px-6 sm:px-8 py-4 text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] text-right">관리</th>
                            </tr>
                        </thead>
                        <tbody className="divide-y divide-slate-100 dark:divide-slate-800/40">
                            {isGroupedView && groupedData ? (
                                Object.entries(groupedData).map(([groupName, groupMembers]) => (
                                    <Fragment key={groupName}>
                                        <tr className="bg-slate-50/80 dark:bg-slate-900/40 border-y border-slate-200/50 dark:border-slate-800/50">
                                            <td colSpan={6} className="px-6 py-4">
                                                <button
                                                    type="button"
                                                    onClick={() => toggleGroupCollapse(groupName)}
                                                    className="flex items-center gap-3 text-[11px] font-black text-slate-600 dark:text-slate-300 uppercase tracking-widest hover:text-groo-600 transition-all group/gh cursor-pointer"
                                                >
                                                    <div className="w-6 h-6 rounded-lg bg-white dark:bg-slate-800 border border-slate-200 dark:border-slate-700 flex items-center justify-center shadow-sm group-hover/gh:scale-110 transition-transform">
                                                        <ChevronDown className={cn("w-3.5 h-3.5 transition-transform duration-300", collapsedGroups.includes(groupName) && "-rotate-90")} />
                                                    </div>
                                                    <span className="flex items-center gap-2">
                                                        {groupName}
                                                        <span className="text-slate-400 dark:text-slate-500 font-bold ml-1">({groupMembers.length}{groupedCountUnit})</span>
                                                    </span>
                                                </button>
                                            </td>
                                        </tr>
                                        {!collapsedGroups.includes(groupName) && groupMembers.map((m: RosterMember) => (
                                            <MemberRow
                                                key={m.id}
                                                member={m}
                                                groupedGroups={groups}
                                                isSelected={selectedMemberIds.includes(m.id)}
                                                onToggle={() => toggleMemberSelection(m.id)}
                                                onEdit={() => { setEditingMember(m); setIsEditModalOpen(true); }}
                                                onDelete={() => handleDeleteMember(m.id)}
                                            />
                                        ))}
                                    </Fragment>
                                ))
                            ) : (
                                masterMembers.map((m: RosterMember) => (
                                    <MemberRow
                                        key={m.id}
                                        member={m}
                                        groupedGroups={groups}
                                        isSelected={selectedMemberIds.includes(m.id)}
                                        onToggle={() => toggleMemberSelection(m.id)}
                                        onEdit={() => { setEditingMember(m); setIsEditModalOpen(true); }}
                                        onDelete={() => handleDeleteMember(m.id)}
                                    />
                                ))
                            )}
                            {visibleMembers.length === 0 && (
                                <tr>
                                    <td colSpan={6} className="px-8 py-32 text-center">
                                        <div className="flex flex-col items-center gap-4">
                                            <div className="w-16 h-16 bg-slate-50 dark:bg-slate-900 rounded-3xl flex items-center justify-center text-slate-300">
                                                <Users className="w-8 h-8" />
                                            </div>
                                            <p className="text-slate-400 font-bold text-sm">해당하는 성도가 없습니다.</p>
                                        </div>
                                    </td>
                                </tr>
                            )}
                        </tbody>
                    </table>
                </div>
            </div>

            {/* Bulk Action Bar */}
            {
                selectedMemberIds.length > 0 && (
                    <div className="fixed bottom-10 left-1/2 -translate-x-1/2 z-[100] animate-in slide-in-from-bottom-10 duration-500">
                        <div className="bg-slate-900 dark:bg-white text-white dark:text-slate-900 px-8 py-5 rounded-2xl shadow-2xl flex items-center gap-8 backdrop-blur-xl bg-opacity-95 dark:bg-opacity-95 border border-white/10 dark:border-slate-200">
                            <div className="flex items-center gap-3 pr-8 border-r border-white/10 dark:border-slate-200">
                                <div className="w-8 h-8 rounded-full bg-groo-600 flex items-center justify-center font-black text-sm text-white">
                                    {selectedMemberIds.length}
                                </div>
                                <p className="font-black text-sm tracking-tight">명 선택됨</p>
                            </div>
                            <div className="flex items-center gap-4">
                                <button
                                    onClick={() => {
                                        setTargetDeptIdForMove(
                                            selectedDeptId !== 'all'
                                                ? selectedDeptId
                                                : (departments[0]?.id || '')
                                        );
                                        setTargetGroupIdForMove('');
                                        setIsMoveModalOpen(true);
                                    }}
                                    className="flex items-center gap-2 px-5 py-2.5 bg-white/10 dark:bg-slate-100 hover:bg-white/20 dark:hover:bg-slate-200 rounded-2xl font-black text-xs transition-all active:scale-95 group"
                                >
                                    <UserCog className="w-4 h-4 text-groo-400 dark:text-groo-600 group-hover:scale-110 transition-transform" />
                                    조 변경
                                </button>
                                <button
                                    onClick={async () => {
                                        if (!(await dialog.confirm('선택한 성도의 현재 부서 소속을 일괄 비활성화하시겠습니까? 같은 사람이 여러 조에 있으면 해당 부서 소속 전체가 함께 비활성화됩니다.', { destructive: true }))) return;
                                        const archivedMembers = members.filter(m => selectedMemberIds.includes(m.id));
                                        try {
                                            const archivedIds = [];
                                            const archivedKeys = new Set<string>();
                                            for (const member of archivedMembers) {
                                                const key = `${getRosterPersonKey(member)}:${member.church_id}:${member.department_id}`;
                                                if (archivedKeys.has(key)) continue;
                                                archivedKeys.add(key);
                                                const affectedIds = await setMemberDepartmentActive(member, false);
                                                archivedIds.push(...affectedIds);
                                            }
                                            await assertMemberWritePersisted(
                                                supabase,
                                                archivedIds,
                                                '성도 부서 소속 일괄 비활성화'
                                            );
                                            setLastAction({ type: 'archive', data: archivedMembers });
                                            setShowUndo(true);
                                            setSelectedMemberIds([]);
                                            if (currentChurchId) fetchMembers(currentChurchId, selectedDeptId);
                                            setTimeout(() => setShowUndo(false), 10000);
                                        } catch (err) {
                                            await dialog.alert('비활성화 오류');
                                        }
                                    }}
                                    className="flex items-center gap-2 px-5 py-2.5 bg-rose-500/20 dark:bg-rose-50 hover:bg-rose-500/30 dark:hover:bg-rose-100 text-rose-500 rounded-2xl font-black text-xs transition-all active:scale-95 group"
                                >
                                    <TrashIcon className="w-4 h-4 group-hover:shake transition-transform" />
                                    일괄 비활성화
                                </button>
                                <button
                                    onClick={() => setSelectedMemberIds([])}
                                    className="w-10 h-10 flex items-center justify-center bg-white/5 dark:bg-slate-100 rounded-full hover:bg-white/10 dark:hover:bg-slate-200 transition-all"
                                >
                                    <X className="w-4 h-4" />
                                </button>
                            </div>
                        </div>
                    </div>
                )
            }

            {/* Undo Notification */}
            {
                showUndo && lastAction && (
                    <div className="fixed bottom-32 left-1/2 -translate-x-1/2 z-[100] animate-in slide-in-from-bottom-5 duration-500">
                        <div className="bg-groo-600 text-white px-6 py-4 rounded-[24px] shadow-2xl flex items-center gap-4">
                            <p className="text-sm font-bold">
                                {lastAction.type === 'move' ? '이동되었습니다.' : '비활성화되었습니다.'}
                            </p>
                            <button
                                onClick={handleUndo}
                                className="bg-white text-groo-600 px-4 py-1.5 rounded-xl text-xs font-black uppercase tracking-widest hover:bg-groo-50 transition-all active:scale-95"
                            >
                                실행 취소
                            </button>
                            <button onClick={() => setShowUndo(false)} className="opacity-60 hover:opacity-100 transition-opacity">
                                <X className="w-4 h-4" />
                            </button>
                        </div>
                    </div>
                )
            }
            {/* Member Add/Edit Modal */}
            {
                (isAddModalOpen || isEditModalOpen) && currentChurchId && (
                    <MemberModal
                        isOpen={isAddModalOpen || isEditModalOpen}
                        onClose={() => {
                            setIsAddModalOpen(false);
                            setIsEditModalOpen(false);
                            setEditingMember(null);
                        }}
                        onSuccess={() => {
                            if (currentChurchId) fetchMembers(currentChurchId, selectedDeptId);
                        }}
                        member={isEditModalOpen && editingMember ? editingMember : undefined}
                        churchId={currentChurchId!}
                        departmentId={selectedDeptId && selectedDeptId !== 'all' ? selectedDeptId : undefined}
                        departments={departments}
                        effectiveWeekDate={currentListSeason?.effective_week_date || getKoreaDateText()}
                    />
                )
            }

            {/* Bulk Move Modal */}
            {
                isMoveModalOpen && (
                    <Modal
                        isOpen={isMoveModalOpen}
                        onClose={() => setIsMoveModalOpen(false)}
                        title="일괄 조 변경"
                        subtitle={`선택된 ${selectedMemberIds.length}명 이동`}
                        maxWidth="md"
                    >
                        <div className="space-y-6">
                            {isMaster && departments.length > 1 && (
                                <div className="space-y-2">
                                    <label className="text-[11px] font-black text-slate-400 uppercase tracking-widest">이동할 부서</label>
                                    <select
                                        value={targetDeptIdForMove}
                                        onChange={event => {
                                            setTargetDeptIdForMove(event.target.value);
                                            setTargetGroupIdForMove('');
                                        }}
                                        className="w-full px-4 py-3 bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl font-bold"
                                    >
                                        <option value="">부서 선택</option>
                                        {departments.map(department => (
                                            <option key={department.id} value={department.id}>{department.name}</option>
                                        ))}
                                    </select>
                                </div>
                            )}
                            <div className="space-y-2 text-center py-4 bg-groo-50/50 dark:bg-groo-500/5 rounded-3xl border border-groo-100/50 dark:border-groo-500/10">
                                <p className="text-[11px] font-black text-groo-600 dark:text-groo-400 uppercase tracking-widest mb-1">이동할 조 선택</p>
                                <div className="flex flex-wrap justify-center gap-2 px-4">
                                    <button
                                        onClick={() => setTargetGroupIdForMove(UNASSIGNED_MOVE_TARGET)}
                                        className={cn(
                                            "px-4 py-2 rounded-xl text-[10px] font-black transition-all",
                                            targetGroupIdForMove === UNASSIGNED_MOVE_TARGET
                                                ? "bg-groo-600 text-white shadow-lg shadow-groo-600/20"
                                                : "bg-white dark:bg-slate-800 text-slate-400 hover:text-slate-600"
                                        )}
                                    >
                                        미편성
                                    </button>
                                    {moveTargetGroups.map(g => (
                                        <button
                                            key={g.id}
                                            onClick={() => setTargetGroupIdForMove(g.id)}
                                            className={cn(
                                                "px-4 py-2 rounded-xl text-[10px] font-black transition-all",
                                                targetGroupIdForMove === g.id
                                                    ? "bg-groo-600 text-white shadow-lg shadow-groo-600/20"
                                                    : "bg-white dark:bg-slate-800 text-slate-400 hover:text-slate-600"
                                            )}
                                        >
                                            {g.name}
                                        </button>
                                    ))}
                                    {targetDeptIdForMove && moveTargetGroups.length === 0 && targetGroupIdForMove !== UNASSIGNED_MOVE_TARGET && (
                                        <p className="text-xs font-bold text-slate-400 py-2">이동할 수 있는 조가 없습니다.</p>
                                    )}
                                </div>
                            </div>

                            <button data-groo-variant="brandSolid"
                                onClick={handleBulkMove}
                                className="w-full py-4 font-black rounded-3xl transition-all shadow-sm active:scale-[0.96]"
                            >
                                {selectedMemberIds.length}명 이동 완료
                            </button>
                        </div>
                    </Modal>
                )
            }

            {/* Member Add Modal is now handled by the shared MemberModal above */}

            {/* Smart Batch Modal */}
            {
                isBatchModalOpen && (
                    <SmartBatchModal
                        churchId={currentChurchId!}
                        departments={departments}
                        initialDeptId={selectedDeptId}
                        onClose={() => setIsBatchModalOpen(false)}
                        onSuccess={() => {
                            setIsBatchModalOpen(false);
                            if (currentChurchId) fetchMembers(currentChurchId, selectedDeptId);
                        }}
                    />
                )
            }
        </div >
    );
}

const getGroupColor = (groupName: string, customHex?: string) => {
    if (customHex) {
        return {
            style: {
                backgroundColor: displayBrandColor(`${customHex}15`),
                color: displayBrandColor(customHex),
                borderColor: displayBrandColor(`${customHex}30`)
            }
        };
    }

    if (!groupName || groupName === '미정' || groupName === 'No Group') {
        return { className: 'bg-slate-100 text-slate-500 border-slate-200 dark:bg-slate-800 dark:text-slate-400 dark:border-slate-700' };
    }

    const colors = [
        'bg-teal-50 text-teal-600 border-teal-100 dark:bg-teal-500/10 dark:text-teal-400 dark:border-teal-500/20',
        'bg-emerald-50 text-emerald-600 border-emerald-100 dark:bg-emerald-500/10 dark:text-emerald-400 dark:border-emerald-500/20',
        'bg-amber-50 text-amber-600 border-amber-100 dark:bg-amber-500/10 dark:text-amber-400 dark:border-amber-500/20',
        'bg-rose-50 text-rose-600 border-rose-100 dark:bg-rose-500/10 dark:text-rose-400 dark:border-rose-500/20',
        'bg-sky-50 text-sky-600 border-sky-100 dark:bg-sky-500/10 dark:text-sky-400 dark:border-sky-500/20',
        'bg-sky-50 text-sky-600 border-sky-100 dark:bg-sky-500/10 dark:text-sky-400 dark:border-sky-500/20',
        'bg-teal-50 text-teal-600 border-teal-100 dark:bg-teal-500/10 dark:text-teal-400 dark:border-teal-500/20',
        'bg-stone-50 text-stone-600 border-stone-100 dark:bg-stone-500/10 dark:text-stone-400 dark:border-stone-500/20',
    ];

    let hash = 0;
    for (let i = 0; i < groupName.length; i++) {
        hash = groupName.charCodeAt(i) + ((hash << 5) - hash);
    }
    return { className: colors[Math.abs(hash) % colors.length] };
};

// Helper component for each row
interface MemberRowProps {
    member: RosterMember;
    groupedGroups: Group[];
    isSelected: boolean;
    onToggle: () => void;
    onEdit: () => void;
    onDelete: () => void;
}

const MemberRow = ({ member: m, groupedGroups, isSelected, onToggle, onEdit, onDelete }: MemberRowProps) => {
    const groupInfo = groupedGroups.find((g) => g.name === m.group_name);
    const groupColor = getGroupColor(m.group_name || '', groupInfo?.color_hex);
    const detailHref = getCanonicalMemberDetailHref(m);
    const phase2Affiliations = m.phase2_affiliations || [];
    const [hoverCard, setHoverCard] = useState<{
        placement: 'top' | 'bottom';
        left: number;
        top: number;
        items: RosterAffiliation[];
    } | null>(null);
    const hoverCloseTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
    const primaryAffiliation = phase2Affiliations.find((affiliation) => affiliation.groupName === m.group_name)
        || phase2Affiliations[0]
        || null;
    const extraAffiliations = primaryAffiliation
        ? phase2Affiliations.filter((affiliation) => affiliation.id !== primaryAffiliation.id)
        : [];
    const isLeader = m.role_in_group === 'leader' || phase2Affiliations.some((affiliation) => affiliation.role === 'leader');
    const clearHoverCloseTimer = () => {
        if (hoverCloseTimerRef.current) {
            clearTimeout(hoverCloseTimerRef.current);
            hoverCloseTimerRef.current = null;
        }
    };

    const handleMoreAffiliationLeave = () => {
        clearHoverCloseTimer();
        hoverCloseTimerRef.current = setTimeout(() => {
            setHoverCard(null);
        }, 120);
    };

    const handleMoreAffiliationEnter = (event: React.MouseEvent<HTMLElement>) => {
        clearHoverCloseTimer();
        const rect = event.currentTarget.getBoundingClientRect();
        const placement = rect.top < window.innerHeight / 2 ? 'bottom' : 'top';
        const cardWidth = 288;
        const left = Math.min(Math.max(rect.left + rect.width / 2, cardWidth / 2 + 12), window.innerWidth - cardWidth / 2 - 12);

        setHoverCard({
            placement,
            left,
            top: placement === 'bottom' ? rect.bottom + 8 : rect.top - 8,
            items: extraAffiliations,
        });
    };

    useEffect(() => {
        if (!hoverCard) {
            return;
        }

        const closeHoverCard = () => {
            clearHoverCloseTimer();
            setHoverCard(null);
        };

        window.addEventListener('scroll', closeHoverCard, true);
        window.addEventListener('wheel', closeHoverCard, { passive: true });
        window.addEventListener('touchmove', closeHoverCard, { passive: true });
        window.addEventListener('resize', closeHoverCard);

        return () => {
            window.removeEventListener('scroll', closeHoverCard, true);
            window.removeEventListener('wheel', closeHoverCard);
            window.removeEventListener('touchmove', closeHoverCard);
            window.removeEventListener('resize', closeHoverCard);
        };
    }, [hoverCard]);

    useEffect(() => {
        return () => {
            if (hoverCloseTimerRef.current) {
                clearTimeout(hoverCloseTimerRef.current);
            }
        };
    }, []);

    return (
        <tr className={cn("hover:bg-slate-50/80 dark:hover:bg-groo-500/[0.02] transition-colors group", isSelected && "bg-groo-50/50 dark:bg-groo-500/[0.05]")}>
            <td className="pl-6 sm:pl-8 py-4 sm:py-5 border-l-[4px] border-l-transparent dark:border-l-slate-800" style={{ borderLeftColor: displayBrandColor(groupInfo?.color_hex) }}>
                <button type="button" onClick={onToggle} className="text-slate-400 hover:text-groo-600 transition-colors">
                    {isSelected ? <CheckSquare className="w-5 h-5 text-groo-600" /> : <Square className="w-5 h-5" />}
                </button>
            </td>
            <td className="px-4 sm:px-6 py-4 sm:py-5">
                <div className="flex items-center gap-3 sm:gap-4">
                    <div className="w-10 h-10 sm:w-11 sm:h-11 rounded-xl sm:rounded-2xl bg-slate-100 dark:bg-slate-800/40 flex items-center justify-center text-slate-400 font-black group-hover:scale-105 group-hover:bg-groo-600 group-hover:text-white transition-all duration-300 text-sm sm:text-base">
                        {m.full_name?.[0]}
                    </div>
                    <div>
                        <div className="flex items-center gap-2">
                            {detailHref ? (
                                <Link
                                    href={detailHref}
                                    className="font-black text-slate-900 dark:text-white text-base sm:text-lg tracking-tight leading-none hover:text-groo-600 dark:hover:text-groo-400 transition-colors"
                                >
                                    {m.full_name}
                                </Link>
                            ) : (
                                <span className="font-black text-slate-900 dark:text-white text-base sm:text-lg tracking-tight leading-none">
                                    {m.full_name}
                                </span>
                            )}
                            {isLeader && (
                                <span className="px-2 py-0.5 rounded-lg bg-amber-50 text-amber-600 dark:bg-amber-500/10 dark:text-amber-300 text-[9px] font-black border border-amber-100 dark:border-amber-500/20">
                                    조장
                                </span>
                            )}
                            {m.is_active === false && (
                                <span className="px-1.5 py-0.5 bg-slate-200 text-slate-500 text-[8px] sm:text-[9px] font-black rounded-md uppercase tracking-widest border border-slate-300">
                                    비활성
                                </span>
                            )}
                        </div>
                        <p className="text-[9px] sm:text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest mt-1 leading-none">{m.phone || 'No Contact'}</p>
                    </div>
                </div>
            </td>
            <td className="px-4 sm:px-6 py-4 sm:py-5 hidden md:table-cell">
                <div className="space-y-1">
                    {m.spouse_name && (
                        <p className="flex items-center gap-2 text-xs sm:text-sm text-slate-600 dark:text-slate-300 font-bold leading-tight">
                            <span className="text-[8px] sm:text-[9px] font-black text-groo-500 uppercase tracking-widest bg-groo-50 dark:bg-groo-500/10 px-1.5 py-0.5 rounded">배우자</span>
                            {m.spouse_name}
                        </p>
                    )}
                    {m.children_info && (
                        <p className="flex items-center gap-2 text-[10px] sm:text-[11px] text-slate-500 font-medium leading-tight">
                            <span className="text-[8px] sm:text-[9px] font-black text-slate-400 uppercase tracking-widest border border-slate-200 dark:border-slate-800 px-1.5 py-0.5 rounded">자녀</span>
                            {m.children_info}
                        </p>
                    )}
                    {!m.spouse_name && !m.children_info && <p className="text-[10px] sm:text-xs text-slate-400 italic">가족 정보 없음</p>}
                </div>
            </td>
            <td className="px-4 sm:px-6 py-4 sm:py-5 hidden sm:table-cell">
                <div className="space-y-2">
                    {primaryAffiliation ? (
                        <div className="max-w-[260px]">
                            <div className="flex items-center gap-1.5 min-w-0">
                                <span className="w-1.5 h-1.5 rounded-full shrink-0" style={{ backgroundColor: displayBrandColor(primaryAffiliation.departmentColor || '#e2e8f0') }} />
                                <span className="text-[11px] sm:text-xs font-black text-slate-700 dark:text-slate-200 truncate">
                                    {primaryAffiliation.departmentName || '부서 미정'}
                                </span>
                            </div>
                            <div className="mt-1.5 flex items-center gap-1.5">
                                <span
                                    className={cn(
                                        "inline-flex max-w-[160px] px-2.5 py-1 border rounded-lg text-[9px] sm:text-[10px] font-black uppercase tracking-widest truncate",
                                        getGroupColor(primaryAffiliation.groupName || '', primaryAffiliation.groupColor || undefined).className
                                    )}
                                    style={getGroupColor(primaryAffiliation.groupName || '', primaryAffiliation.groupColor || undefined).style}
                                >
                                    {primaryAffiliation.groupName || '미정'}
                                </span>
                                        {extraAffiliations.length > 0 && (
                                            <span
                                                onMouseEnter={handleMoreAffiliationEnter}
                                                onMouseLeave={handleMoreAffiliationLeave}
                                                className="px-2 py-1 rounded-lg bg-slate-100 dark:bg-slate-800 text-[9px] sm:text-[10px] font-black text-slate-500 dark:text-slate-300 cursor-default"
                                            >
                                                외 {extraAffiliations.length}
                                            </span>
                                        )}
                                    </div>
                            {hoverCard && typeof document !== 'undefined' && createPortal(
                                <div
                                    onMouseEnter={clearHoverCloseTimer}
                                    onMouseLeave={handleMoreAffiliationLeave}
                                    className="fixed z-[99999] w-72 max-h-[min(320px,calc(100vh-24px))] overflow-hidden rounded-2xl border border-slate-200 bg-white text-left shadow-2xl shadow-slate-900/20 dark:border-slate-700 dark:bg-slate-900"
                                    style={{
                                        left: hoverCard.left,
                                        top: hoverCard.top,
                                        transform: hoverCard.placement === 'top' ? 'translate(-50%, -100%)' : 'translate(-50%, 0)',
                                    }}
                                >
                                    <div className="border-b border-slate-100 bg-slate-50 px-4 py-3 text-[9px] font-black uppercase tracking-[0.18em] text-slate-400 dark:border-slate-800 dark:bg-slate-950/60">
                                        추가 소속 {hoverCard.items.length}개
                                    </div>
                                    <div className="space-y-2 p-3">
                                        {hoverCard.items.map((affiliation) => (
                                            <div
                                                key={affiliation.id}
                                                className="flex items-start gap-2 rounded-xl bg-white px-3 py-2.5 text-[10px] font-black text-slate-700 ring-1 ring-slate-100 dark:bg-slate-800 dark:text-slate-200 dark:ring-slate-700"
                                            >
                                                <span
                                                    className="mt-1 h-2 w-2 shrink-0 rounded-full"
                                                    style={{ backgroundColor: displayBrandColor(affiliation.groupColor || affiliation.departmentColor || '#94a3b8') }}
                                                />
                                                <span className="min-w-0">
                                                    <span className="block truncate text-slate-900 dark:text-white">{affiliation.departmentName || '부서 미정'}</span>
                                                    <span className="mt-0.5 block truncate text-[9px] font-bold text-slate-500 dark:text-slate-400">
                                                        {affiliation.groupName || '미정'}{affiliation.role === 'leader' ? ' · 조장' : ''}
                                                    </span>
                                                </span>
                                            </div>
                                        ))}
                                    </div>
                                </div>,
                                document.body
                            )}
                        </div>
                    ) : (
                        <>
                            <div className="flex items-center gap-1.5">
                                <div className="w-1.5 h-1.5 rounded-full" style={{ backgroundColor: displayBrandColor(m.departments?.color_hex || '#e2e8f0') }} />
                                <span className="text-[11px] sm:text-xs font-black text-slate-700 dark:text-slate-200 uppercase tracking-tight">{m.departments?.name}</span>
                            </div>
                            <div
                                className={cn(
                                    "inline-flex px-2.5 py-1 border rounded-lg text-[9px] sm:text-[10px] font-black uppercase tracking-widest transition-colors",
                                    groupColor.className
                                )}
                                style={groupColor.style}
                            >
                                {m.group_name || '미정'}
                            </div>
                        </>
                    )}
                </div>
            </td>
            <td className="px-4 sm:px-6 py-4 sm:py-5 hidden lg:table-cell">
                {m.is_linked ? (
                    <div className="flex items-center gap-1.5 font-black text-[8px] sm:text-[10px] uppercase tracking-widest px-2.5 py-1.5 rounded-xl w-fit border text-emerald-600 dark:text-emerald-500 bg-emerald-50 dark:bg-emerald-500/10 border-emerald-100 dark:border-emerald-500/20">
                        <CheckCircle2 className="w-3.5 h-3.5" />
                        연동 완료
                    </div>
                ) : (
                    <div className="flex items-center gap-1.5 text-slate-400 dark:text-slate-500 font-black text-[8px] sm:text-[10px] uppercase tracking-widest bg-slate-50 dark:bg-slate-800/40 px-2.5 py-1.5 rounded-xl w-fit">
                        <div className="w-1.5 h-1.5 rounded-full bg-slate-200 dark:bg-slate-600" />
                        미가입
                    </div>
                )}
            </td>
            <td className="px-6 sm:px-8 py-4 sm:py-5 text-right">
                <div className="flex items-center justify-end gap-1 sm:gap-2">
                    <button
                        type="button"
                        onClick={onEdit}
                        className="p-2 sm:p-2.5 bg-slate-50 dark:bg-slate-800/40 text-slate-400 hover:text-groo-600 dark:hover:text-white hover:bg-white dark:hover:bg-slate-700 rounded-xl transition-all active:scale-95"
                    >
                        <Edit3 className="w-4 h-4" />
                    </button>
                    <button
                        type="button"
                        onClick={onDelete}
                        className="p-2 sm:p-2.5 bg-slate-50 dark:bg-slate-800/40 text-slate-400 hover:text-rose-500 hover:bg-rose-50 dark:hover:bg-rose-500/10 rounded-xl transition-all active:scale-95"
                    >
                        <TrashIcon className="w-4 h-4" />
                    </button>
                </div>
            </td>
        </tr>
    );
};
