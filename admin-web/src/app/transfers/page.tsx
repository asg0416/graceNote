'use client';

import { useCallback, useEffect, useMemo, useState } from 'react';
import { useRouter } from 'next/navigation';
import {
    ArrowRight,
    Check,
    CheckCircle2,
    Church,
    Clock3,
    GraduationCap,
    Loader2,
    RefreshCw,
    Search,
    ShieldCheck,
    UserRound,
    Users,
} from 'lucide-react';
import { supabase } from '@/lib/supabase';
import {
    acceptDepartmentTransferMembers,
    graduateDepartmentMembers,
} from '@/lib/departmentTransfers';
import {
    canManageDepartment,
    filterManagedDepartments,
    isCurrentAdminScope,
    type AdminScopeRow,
} from '@/lib/adminScopes';
import { cn } from '@/lib/utils';

type AdminProfile = {
    id: string;
    church_id: string | null;
    role: string | null;
    admin_status: string | null;
    is_master: boolean | null;
};

type ChurchOption = { id: string; name: string };
type DepartmentOption = { id: string; church_id: string; name: string; color_hex?: string | null };
type GroupOption = { id: string; department_id: string; name: string; color_hex?: string | null };

type ActiveMember = {
    personId: string;
    membershipId: string;
    name: string;
    phone: string | null;
    groupName: string | null;
    role: string | null;
    startsAt: string;
};

type TransferSummary = {
    id: string;
    church_id: string;
    source_department_id: string;
    graduation_year: number;
    status: 'pending' | 'partial' | 'completed';
    handoff_at: string;
    updated_at: string;
    completed_at: string | null;
    memberCount: number;
};

type TransferMemberView = {
    id: string;
    person_id: string;
    status: 'pending' | 'accepted';
    destination_department_id: string | null;
    destination_group_id: string | null;
    accepted_at: string | null;
    personName: string;
    phone: string | null;
    destinationDepartmentName: string | null;
    destinationGroupName: string | null;
};

const currentKoreaDate = () => new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Seoul',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
}).format(new Date());

const toKoreaStartIso = (value: string) => `${value}T00:00:00+09:00`;

const dateLabel = (value?: string | null) => {
    if (!value) return '날짜 미정';
    const parsed = new Date(value);
    if (Number.isNaN(parsed.getTime())) return '날짜 미정';
    return parsed.toLocaleDateString('ko-KR');
};

const statusMeta: Record<TransferSummary['status'], { label: string; className: string; icon: typeof Clock3 }> = {
    pending: { label: '인수 대기', className: 'bg-amber-50 text-amber-700 border-amber-200', icon: Clock3 },
    partial: { label: '일부 인수', className: 'bg-sky-50 text-sky-700 border-sky-200', icon: ArrowRight },
    completed: { label: '인수 완료', className: 'bg-[var(--groo-seed-bg-positive-weak)] text-[var(--groo-seed-fg-positive)] border-[var(--groo-seed-stroke-positive-weak)]', icon: CheckCircle2 },
};

const readError = (error: unknown) => error instanceof Error ? error.message : '목록을 확인하지 못했습니다.';

export default function TransfersPage() {
    const router = useRouter();
    const today = useMemo(currentKoreaDate, []);
    const [profile, setProfile] = useState<AdminProfile | null>(null);
    const [adminScopes, setAdminScopes] = useState<AdminScopeRow[]>([]);
    const [churches, setChurches] = useState<ChurchOption[]>([]);
    const [departments, setDepartments] = useState<DepartmentOption[]>([]);
    const [groups, setGroups] = useState<GroupOption[]>([]);
    const [currentChurchId, setCurrentChurchId] = useState('');
    const [sourceDepartmentId, setSourceDepartmentId] = useState('');
    const [graduationYear, setGraduationYear] = useState(String(Number(today.slice(0, 4))));
    const [members, setMembers] = useState<ActiveMember[]>([]);
    const [selectedPersonIds, setSelectedPersonIds] = useState<string[]>([]);
    const [transfers, setTransfers] = useState<TransferSummary[]>([]);
    const [selectedTransferId, setSelectedTransferId] = useState<string | null>(null);
    const [transferMembers, setTransferMembers] = useState<TransferMemberView[]>([]);
    const [selectedTransferMemberIds, setSelectedTransferMemberIds] = useState<string[]>([]);
    const [destinationDepartmentId, setDestinationDepartmentId] = useState('');
    const [destinationGroupId, setDestinationGroupId] = useState('');
    const [handoffDate, setHandoffDate] = useState(today);
    const [loading, setLoading] = useState(true);
    const [detailLoading, setDetailLoading] = useState(false);
    const [busy, setBusy] = useState<'graduating' | 'accepting' | null>(null);
    const [message, setMessage] = useState('');
    const [error, setError] = useState('');
    const [searchTerm, setSearchTerm] = useState('');

    const currentChurchName = churches.find(church => church.id === currentChurchId)?.name || '선택한 교회';
    const sourceDepartmentName = departments.find(department => department.id === sourceDepartmentId)?.name || '출발 부서';
    const selectedTransfer = transfers.find(transfer => transfer.id === selectedTransferId) || null;
    const sourceDepartments = useMemo(
        () => filterManagedDepartments(departments, adminScopes, Boolean(profile?.is_master)),
        [adminScopes, departments, profile?.is_master]
    );
    const destinationDepartments = useMemo(
        () => sourceDepartments.filter(department => department.id !== selectedTransfer?.source_department_id),
        [selectedTransfer?.source_department_id, sourceDepartments]
    );
    const pendingTransferMembers = transferMembers.filter(member => member.status === 'pending');
    const filteredMembers = members.filter(member => {
        const query = searchTerm.trim().toLowerCase();
        return !query || member.name.toLowerCase().includes(query) || (member.phone || '').includes(query) || (member.groupName || '').toLowerCase().includes(query);
    });

    const fetchDepartments = useCallback(async (churchId: string) => {
        const { data, error: queryError } = await supabase
            .from('departments')
            .select('id, church_id, name, color_hex')
            .eq('church_id', churchId)
            .eq('is_active', true)
            .order('name');
        if (queryError) throw queryError;
        return (data || []) as DepartmentOption[];
    }, []);

    const fetchGroups = useCallback(async (churchId: string, departmentId: string) => {
        if (!departmentId) return [] as GroupOption[];
        const { data, error: queryError } = await supabase
            .from('groups')
            .select('id, department_id, name, color_hex')
            .eq('church_id', churchId)
            .eq('department_id', departmentId)
            .eq('is_active', true)
            .order('name');
        if (queryError) throw queryError;
        return (data || []) as GroupOption[];
    }, []);

    const fetchTransfers = useCallback(async (churchId: string) => {
        const [{ data: transferRows, error: transferError }, { data: memberRows, error: memberError }] = await Promise.all([
            supabase
                .from('department_transfers')
                .select('id, church_id, source_department_id, graduation_year, status, handoff_at, updated_at, completed_at')
                .eq('church_id', churchId)
                .order('graduation_year', { ascending: false })
                .order('handoff_at', { ascending: false }),
            supabase
                .from('department_transfer_members')
                .select('transfer_id')
                .eq('status', 'pending'),
        ]);
        if (transferError) throw transferError;
        if (memberError) throw memberError;
        const pendingCounts = new Map<string, number>();
        (memberRows || []).forEach((row: { transfer_id: string }) => pendingCounts.set(row.transfer_id, (pendingCounts.get(row.transfer_id) || 0) + 1));
        return ((transferRows || []) as TransferSummary[]).map(transfer => ({
            ...transfer,
            memberCount: pendingCounts.get(transfer.id) || 0,
        }));
    }, []);

    const fetchActiveMembers = useCallback(async (churchId: string, departmentId: string) => {
        if (!departmentId) {
            setMembers([]);
            return;
        }
        const { data: membershipRows, error: membershipError } = await supabase
            .from('memberships')
            .select('id, person_id, group_id, role, starts_at, ends_at')
            .eq('church_id', churchId)
            .eq('department_id', departmentId)
            .eq('status', 'active')
            .order('starts_at', { ascending: true });
        if (membershipError) throw membershipError;
        const rows = (membershipRows || []) as Array<{ id: string; person_id: string; group_id: string | null; role: string | null; starts_at: string; ends_at: string | null }>;
        const currentRows = rows.filter(row => new Date(row.starts_at).getTime() <= Date.now() && (!row.ends_at || new Date(row.ends_at).getTime() > Date.now()));
        const personIds = Array.from(new Set(currentRows.map(row => row.person_id).filter(Boolean)));
        const groupIds = Array.from(new Set(currentRows.map(row => row.group_id).filter(Boolean))) as string[];
        const [{ data: peopleRows, error: peopleError }, { data: groupRows, error: groupError }] = await Promise.all([
            personIds.length > 0 ? supabase.from('people').select('id, display_name, normalized_phone').in('id', personIds) : Promise.resolve({ data: [], error: null }),
            groupIds.length > 0 ? supabase.from('groups').select('id, name').in('id', groupIds) : Promise.resolve({ data: [], error: null }),
        ]);
        if (peopleError) throw peopleError;
        if (groupError) throw groupError;
        const peopleById = new Map((peopleRows || []).map((person: { id: string; display_name: string; normalized_phone: string | null }) => [person.id, person]));
        const groupsById = new Map((groupRows || []).map((group: { id: string; name: string }) => [group.id, group]));
        setMembers(currentRows.map(row => ({
            personId: row.person_id,
            membershipId: row.id,
            name: peopleById.get(row.person_id)?.display_name || '이름 미확인',
            phone: peopleById.get(row.person_id)?.normalized_phone || null,
            groupName: row.group_id ? groupsById.get(row.group_id)?.name || null : null,
            role: row.role,
            startsAt: row.starts_at,
        })));
    }, []);

    const fetchTransferMembers = useCallback(async (transferId: string) => {
        setDetailLoading(true);
        try {
            const { data, error: queryError } = await supabase
                .from('department_transfer_members')
                .select('id, person_id, status, destination_department_id, destination_group_id, accepted_at')
                .eq('transfer_id', transferId)
                .order('status', { ascending: true })
                .order('created_at', { ascending: true });
            if (queryError) throw queryError;
            const rows = (data || []) as Array<{
                id: string;
                person_id: string;
                status: 'pending' | 'accepted';
                destination_department_id: string | null;
                destination_group_id: string | null;
                accepted_at: string | null;
            }>;
            const personIds = Array.from(new Set(rows.map(row => row.person_id)));
            const departmentIds = Array.from(new Set(rows.map(row => row.destination_department_id).filter(Boolean))) as string[];
            const groupIds = Array.from(new Set(rows.map(row => row.destination_group_id).filter(Boolean))) as string[];
            const [{ data: peopleRows, error: peopleError }, { data: departmentRows, error: departmentError }, { data: groupRows, error: groupError }] = await Promise.all([
                personIds.length > 0 ? supabase.from('people').select('id, display_name, normalized_phone').in('id', personIds) : Promise.resolve({ data: [], error: null }),
                departmentIds.length > 0 ? supabase.from('departments').select('id, name').in('id', departmentIds) : Promise.resolve({ data: [], error: null }),
                groupIds.length > 0 ? supabase.from('groups').select('id, name').in('id', groupIds) : Promise.resolve({ data: [], error: null }),
            ]);
            if (peopleError) throw peopleError;
            if (departmentError) throw departmentError;
            if (groupError) throw groupError;
            const peopleById = new Map((peopleRows || []).map((person: { id: string; display_name: string; normalized_phone: string | null }) => [person.id, person]));
            const departmentsById = new Map((departmentRows || []).map((department: { id: string; name: string }) => [department.id, department]));
            const groupsById = new Map((groupRows || []).map((group: { id: string; name: string }) => [group.id, group]));
            setTransferMembers(rows.map(row => ({
                ...row,
                personName: peopleById.get(row.person_id)?.display_name || '이름 미확인',
                phone: peopleById.get(row.person_id)?.normalized_phone || null,
                destinationDepartmentName: row.destination_department_id ? departmentsById.get(row.destination_department_id)?.name || null : null,
                destinationGroupName: row.destination_group_id ? groupsById.get(row.destination_group_id)?.name || null : null,
            })));
            setSelectedTransferMemberIds([]);
        } catch (loadError) {
            setError(readError(loadError));
            setTransferMembers([]);
        } finally {
            setDetailLoading(false);
        }
    }, []);

    const loadChurchData = useCallback(async (churchId: string) => {
        setLoading(true);
        setError('');
        try {
            const [nextDepartments, nextTransfers] = await Promise.all([
                fetchDepartments(churchId),
                fetchTransfers(churchId),
            ]);
            const manageableDepartments = filterManagedDepartments(nextDepartments, adminScopes, Boolean(profile?.is_master));
            setDepartments(nextDepartments);
            setTransfers(nextTransfers);
            setSourceDepartmentId((current) => manageableDepartments.some(department => department.id === current)
                ? current
                : manageableDepartments[0]?.id || '');
            setSelectedTransferId((current) => nextTransfers.some(transfer => transfer.id === current) ? current : null);
        } catch (loadError) {
            setError(readError(loadError));
            setDepartments([]);
            setTransfers([]);
        } finally {
            setLoading(false);
        }
    }, [adminScopes, fetchDepartments, fetchTransfers, profile?.is_master]);

    const initialize = useCallback(async () => {
        try {
            const { data: { session } } = await supabase.auth.getSession();
            if (!session) {
                router.push('/login');
                return;
            }
            const { data: currentProfile, error: profileError } = await supabase
                .from('profiles')
                .select('id, church_id, role, admin_status, is_master')
                .eq('id', session.user.id)
                .single();
            if (profileError) throw profileError;
            const nextProfile = currentProfile as AdminProfile;
            if (!nextProfile.is_master && !(nextProfile.role === 'admin' && nextProfile.admin_status === 'approved')) {
                router.push('/login?error=unauthorized');
                return;
            }
            if (!nextProfile.is_master && nextProfile.church_id) {
                const { data: scopeRows, error: scopeError } = await supabase
                    .from('account_admin_scopes')
                    .select('id, account_id, church_id, department_id, scope_role, status, starts_at, ends_at, granted_at, revoked_at')
                    .eq('account_id', nextProfile.id)
                    .eq('church_id', nextProfile.church_id)
                    .eq('status', 'active');
                if (scopeError) throw scopeError;
                setAdminScopes(((scopeRows || []) as AdminScopeRow[]).filter(scope => isCurrentAdminScope(scope)));
            }
            setProfile(nextProfile);
            if (nextProfile.is_master) {
                const { data, error: churchError } = await supabase.from('churches').select('id, name').order('name');
                if (churchError) throw churchError;
                const nextChurches = (data || []) as ChurchOption[];
                setChurches(nextChurches);
                setCurrentChurchId(nextChurches[0]?.id || '');
                if (nextChurches.length === 0) setLoading(false);
            } else {
                if (nextProfile.church_id) {
                    const { data: church, error: churchError } = await supabase
                        .from('churches')
                        .select('id, name')
                        .eq('id', nextProfile.church_id)
                        .single();
                    if (churchError) throw churchError;
                    setChurches(church ? [church as ChurchOption] : []);
                }
                setCurrentChurchId(nextProfile.church_id || '');
                if (!nextProfile.church_id) {
                    setError('승인된 관리자 계정에 교회 정보가 없습니다. 교회 전체 관리자에게 확인해 주세요.');
                    setLoading(false);
                }
            }
        } catch (loadError) {
            setError(readError(loadError));
            setLoading(false);
        }
    }, [router]);

    useEffect(() => { void initialize(); }, [initialize]);

    useEffect(() => {
        if (currentChurchId) void loadChurchData(currentChurchId);
    }, [currentChurchId, loadChurchData]);

    useEffect(() => {
        if (currentChurchId && sourceDepartmentId) {
            setSelectedPersonIds([]);
            void fetchActiveMembers(currentChurchId, sourceDepartmentId).catch(loadError => setError(readError(loadError)));
        } else {
            setMembers([]);
        }
    }, [currentChurchId, sourceDepartmentId, fetchActiveMembers]);

    useEffect(() => {
        if (selectedTransferId) void fetchTransferMembers(selectedTransferId);
        else setTransferMembers([]);
    }, [selectedTransferId, fetchTransferMembers]);

    useEffect(() => {
        const sourceId = selectedTransfer?.source_department_id || '';
        const firstDestination = destinationDepartments[0]?.id || '';
        setDestinationDepartmentId(current => current && current !== sourceId && destinationDepartments.some(department => department.id === current) ? current : firstDestination);
    }, [selectedTransferId, selectedTransfer?.source_department_id, destinationDepartments]);

    useEffect(() => {
        if (!currentChurchId || !destinationDepartmentId) {
            setGroups([]);
            setDestinationGroupId('');
            return;
        }
        void fetchGroups(currentChurchId, destinationDepartmentId)
            .then(nextGroups => {
                setGroups(nextGroups);
                setDestinationGroupId(current => nextGroups.some(group => group.id === current) ? current : '');
            })
            .catch(loadError => setError(readError(loadError)));
    }, [currentChurchId, destinationDepartmentId, fetchGroups]);

    const refresh = async () => {
        if (!currentChurchId) return;
        if (profile && !profile.is_master) {
            const { data: scopeRows, error: scopeError } = await supabase
                .from('account_admin_scopes')
                .select('id, account_id, church_id, department_id, scope_role, status, starts_at, ends_at, granted_at, revoked_at')
                .eq('account_id', profile.id)
                .eq('church_id', currentChurchId)
                .eq('status', 'active');
            if (scopeError) {
                setError(readError(scopeError));
                return;
            }
            setAdminScopes(((scopeRows || []) as AdminScopeRow[]).filter(scope => isCurrentAdminScope(scope)));
        }
        await loadChurchData(currentChurchId);
        if (sourceDepartmentId) await fetchActiveMembers(currentChurchId, sourceDepartmentId);
        if (selectedTransferId) await fetchTransferMembers(selectedTransferId);
        setMessage('최신 상태를 확인했습니다.');
    };

    const togglePerson = (personId: string) => {
        setSelectedPersonIds(current => current.includes(personId) ? current.filter(id => id !== personId) : [...current, personId]);
    };

    const toggleTransferMember = (memberId: string) => {
        setSelectedTransferMemberIds(current => current.includes(memberId) ? current.filter(id => id !== memberId) : [...current, memberId]);
    };

    const graduate = async () => {
        if (!currentChurchId || !sourceDepartmentId || selectedPersonIds.length === 0 || busy) return;
        if (!profile?.is_master && !canManageDepartment(adminScopes, sourceDepartmentId, currentChurchId)) {
            setError('출발 부서 졸업 권한이 없습니다. 담당 범위를 새로고침한 뒤 확인해 주세요.');
            return;
        }
        setBusy('graduating');
        setMessage('');
        setError('');
        try {
            const result = await graduateDepartmentMembers(supabase, {
                churchId: currentChurchId,
                sourceDepartmentId,
                graduationYear: Number(graduationYear),
                personIds: selectedPersonIds,
            });
            setMessage(`${sourceDepartmentName} ${graduationYear}년 졸업 묶음에 ${result.memberCount}명이 기록되었습니다. 현재 소속만 종료하고 사람·기도 이력은 유지했습니다.`);
            setSelectedPersonIds([]);
            await loadChurchData(currentChurchId);
            await fetchActiveMembers(currentChurchId, sourceDepartmentId);
        } catch (graduateError) {
            setError(readError(graduateError));
        } finally {
            setBusy(null);
        }
    };

    const accept = async () => {
        if (!selectedTransfer || !destinationDepartmentId || selectedTransferMemberIds.length === 0 || busy) return;
        if (!profile?.is_master && !canManageDepartment(adminScopes, destinationDepartmentId, currentChurchId)) {
            setError('선택한 목적 부서 인수 권한이 없습니다. 담당 범위를 새로고침한 뒤 확인해 주세요.');
            return;
        }
        setBusy('accepting');
        setMessage('');
        setError('');
        try {
            const result = await acceptDepartmentTransferMembers(supabase, {
                transferId: selectedTransfer.id,
                assignments: selectedTransferMemberIds.map(memberId => ({
                    personId: transferMembers.find(member => member.id === memberId)?.person_id || '',
                    destinationDepartmentId,
                    destinationGroupId: destinationGroupId || null,
                })),
                startedAt: toKoreaStartIso(handoffDate),
            });
            setMessage(`${result.accepted.length}명을 ${departments.find(department => department.id === destinationDepartmentId)?.name || '목적 부서'}로 인수했습니다. 기존 부서의 기도 원문 권한은 함께 이동하지 않습니다.`);
            await loadChurchData(currentChurchId);
            await fetchTransferMembers(selectedTransfer.id);
        } catch (acceptError) {
            setError(readError(acceptError));
        } finally {
            setBusy(null);
        }
    };

    if (!profile && loading && !error) {
        return <div className="flex min-h-[60vh] items-center justify-center text-slate-500"><Loader2 className="mr-3 h-5 w-5 animate-spin" />졸업·인수 화면을 준비하는 중…</div>;
    }

    return (
        <main className="mx-auto max-w-7xl space-y-8 px-4 py-8 sm:px-6 lg:px-8">
            <header className="relative overflow-hidden rounded-[2rem] border border-slate-200 bg-white px-6 py-8 text-slate-900 shadow-[0_16px_40px_rgba(15,23,42,0.06)] sm:px-10 sm:py-10">
                <div className="absolute -right-16 -top-20 h-64 w-64 rounded-full bg-[var(--groo-seed-bg-brand-weak)] blur-3xl" />
                <div className="relative flex flex-col justify-between gap-8 lg:flex-row lg:items-end">
                    <div className="max-w-2xl space-y-4">
                        <div className="inline-flex items-center gap-2 rounded-full border border-[var(--groo-seed-stroke-brand-weak)] bg-[var(--groo-seed-bg-brand-weak)] px-3 py-1.5 text-[10px] font-black uppercase tracking-[0.18em] text-[var(--groo-seed-fg-brand-contrast)]">
                            <GraduationCap className="h-3.5 w-3.5" />
                            Graduation &amp; Handoff
                        </div>
                        <h1 className="text-3xl font-black tracking-tight text-wrap-balance sm:text-4xl">졸업자와 부서 인수</h1>
                        <p className="max-w-xl text-sm leading-7 text-slate-600 [text-wrap:pretty] sm:text-base">
                            같은 교회의 졸업자를 연도와 출발 부서별로 보관하고, 목적 부서가 필요한 사람만 인수합니다. 졸업은 현재 부서 소속만 끝내며 사람과 본인의 기도 이력은 이어집니다.
                        </p>
                    </div>
                    <button onClick={() => void refresh()} disabled={loading || !!busy} className="inline-flex min-h-11 items-center justify-center gap-2 self-start rounded-xl border border-slate-200 bg-white px-4 text-sm font-bold text-slate-700 transition-colors hover:bg-slate-50 active:scale-[0.96] disabled:cursor-not-allowed disabled:opacity-50 lg:self-end">
                        <RefreshCw className={cn('h-4 w-4', loading && 'animate-spin')} />
                        새로고침
                    </button>
                </div>
            </header>

            {error && <div role="alert" className="flex items-start gap-3 rounded-2xl border border-red-200 bg-red-50 px-4 py-3 text-sm font-semibold leading-6 text-red-700"><ShieldCheck className="mt-0.5 h-4 w-4 shrink-0" />{error}</div>}
            {message && <div role="status" className="flex items-start gap-3 rounded-2xl border border-[var(--groo-seed-stroke-positive-weak)] bg-[var(--groo-seed-bg-positive-weak)] px-4 py-3 text-sm font-semibold leading-6 text-[var(--groo-seed-fg-positive)]"><CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" />{message}</div>}
            {profile && !profile.is_master && sourceDepartments.length === 0 && <div role="status" className="flex items-start gap-3 rounded-2xl border border-slate-200 bg-slate-50 px-4 py-3 text-sm font-semibold leading-6 text-slate-600"><ShieldCheck className="mt-0.5 h-4 w-4 shrink-0" />현재 담당 중인 활성 부서가 없습니다. 교회 전체 관리자에게 업무 범위 지정을 요청해 주세요.</div>}

            <section className="grid gap-6 lg:grid-cols-[minmax(0,1.05fr)_minmax(0,0.95fr)]">
                <div className="rounded-[1.75rem] border border-slate-200 bg-white p-5 shadow-[0_16px_40px_rgba(15,23,42,0.06)] sm:p-7">
                    <div className="flex flex-col gap-5 border-b border-slate-100 pb-6 sm:flex-row sm:items-start sm:justify-between">
                        <div>
                            <div className="mb-2 flex items-center gap-2 text-xs font-black uppercase tracking-[0.15em] text-[var(--groo-seed-fg-brand-contrast)]"><Users className="h-4 w-4" />졸업 묶음 만들기</div>
                            <h2 className="text-2xl font-black tracking-tight text-slate-900">현재 부서에서 졸업 처리</h2>
                            <p className="mt-2 text-sm leading-6 text-slate-500">졸업할 사람을 선택하면 실행한 시각에 현재 부서 소속을 종료합니다. 부서 전체를 졸업시키려면 전체 선택을 누르세요.</p>
                        </div>
                        <div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)]"><GraduationCap className="h-6 w-6" /></div>
                    </div>

                    <div className="mt-6 grid gap-4 sm:grid-cols-2">
                        {profile?.is_master && <label className="space-y-2 text-xs font-bold text-slate-500 sm:col-span-2"><span className="flex items-center gap-2"><Church className="h-4 w-4" />교회</span><select value={currentChurchId} onChange={event => { setCurrentChurchId(event.target.value); setSelectedTransferId(null); }} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none transition-colors focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]"><option value="">교회를 선택하세요</option>{churches.map(church => <option key={church.id} value={church.id}>{church.name}</option>)}</select></label>}
                        <label className="space-y-2 text-xs font-bold text-slate-500"><span>출발 부서</span><select value={sourceDepartmentId} onChange={event => setSourceDepartmentId(event.target.value)} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none transition-colors focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]"><option value="">부서를 선택하세요</option>{sourceDepartments.map(department => <option key={department.id} value={department.id}>{department.name}</option>)}</select></label>
                        <label className="space-y-2 text-xs font-bold text-slate-500"><span>졸업 연도</span><input type="number" min="1900" max="2200" value={graduationYear} onChange={event => setGraduationYear(event.target.value)} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none transition-colors focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]" /></label>
                    </div>

                    <div className="mt-7 overflow-hidden rounded-2xl border border-slate-200">
                        <div className="flex flex-col gap-3 bg-slate-50 px-4 py-3 sm:flex-row sm:items-center sm:justify-between"><div className="text-sm font-black text-slate-800">{sourceDepartmentName} <span className="ml-1 font-medium text-slate-400 tabular-nums">{members.length}명</span></div><div className="flex items-center gap-2"><div className="relative"><Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-slate-400" /><input value={searchTerm} onChange={event => setSearchTerm(event.target.value)} placeholder="이름 검색" className="h-9 w-full rounded-lg border border-slate-200 bg-white pl-9 pr-3 text-xs font-semibold outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] sm:w-40" /></div><button onClick={() => setSelectedPersonIds(selectedPersonIds.length === filteredMembers.length ? [] : filteredMembers.map(member => member.personId))} className="min-h-9 rounded-lg px-2 text-xs font-bold text-slate-600 transition-colors hover:bg-slate-100">{selectedPersonIds.length === filteredMembers.length && filteredMembers.length > 0 ? '선택 해제' : '전체 선택'}</button></div></div>
                        <div className="max-h-72 divide-y divide-slate-100 overflow-y-auto">
                            {loading ? <div className="flex items-center justify-center gap-2 px-4 py-12 text-sm text-slate-400"><Loader2 className="h-4 w-4 animate-spin" />명단을 불러오는 중…</div> : filteredMembers.length === 0 ? <div className="px-4 py-12 text-center text-sm text-slate-400">현재 부서에 활성 소속이 없습니다.</div> : filteredMembers.map(member => { const isSelected = selectedPersonIds.includes(member.personId); return <label key={member.membershipId} className={cn('flex cursor-pointer items-center gap-3 px-4 py-3 transition-colors', isSelected ? 'bg-[var(--groo-seed-bg-brand-weak)]' : 'hover:bg-slate-50')}><input type="checkbox" checked={isSelected} onChange={() => togglePerson(member.personId)} className="h-5 w-5 rounded border-slate-300 accent-[var(--groo-seed-fg-brand-contrast)]" /><span className="flex min-w-0 flex-1 items-center gap-3"><span className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-slate-100 text-slate-500"><UserRound className="h-4 w-4" /></span><span className="min-w-0"><span className="block truncate text-sm font-bold text-slate-800">{member.name}</span><span className="mt-0.5 block truncate text-xs text-slate-400">{member.groupName || '조 미지정'} · {member.phone || '연락처 없음'}</span></span></span></label>; })}
                        </div>
                    </div>

                    <div className="mt-5 flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between"><p className="text-xs leading-5 text-slate-500">선택: <span className="font-black text-slate-800 tabular-nums">{selectedPersonIds.length}명</span> · 묶음 기준: <span className="font-bold">{currentChurchName} / {sourceDepartmentName} / {graduationYear}년</span></p><button data-groo-variant="brandSolid" data-groo-loading={busy === 'graduating' ? 'true' : undefined} onClick={() => void graduate()} disabled={!currentChurchId || !sourceDepartmentId || selectedPersonIds.length === 0 || !!busy} className="inline-flex min-h-11 items-center justify-center gap-2 rounded-xl px-5 text-sm font-black text-white shadow-lg shadow-orange-900/10 transition-[transform,background-color,box-shadow] active:scale-[0.96] disabled:cursor-not-allowed disabled:shadow-none">{busy === 'graduating' ? <Loader2 className="h-4 w-4 animate-spin" /> : <GraduationCap className="h-4 w-4" />}{busy === 'graduating' ? '졸업 처리 중…' : selectedPersonIds.length > 0 ? `${selectedPersonIds.length}명 졸업 처리` : '졸업할 사람을 선택하세요'}</button></div>
                </div>

                <div className="rounded-[1.75rem] border border-slate-200 bg-white p-5 shadow-[0_16px_40px_rgba(15,23,42,0.06)] sm:p-7">
                    <div className="flex items-start justify-between gap-4 border-b border-slate-100 pb-6"><div><div className="mb-2 flex items-center gap-2 text-xs font-black uppercase tracking-[0.15em] text-sky-600"><ArrowRight className="h-4 w-4" />인수 대기 묶음</div><h2 className="text-2xl font-black tracking-tight text-slate-900">졸업 묶음 목록</h2><p className="mt-2 text-sm leading-6 text-slate-500">같은 교회·출발 부서·연도 단위로 인수 상태를 관리합니다.</p></div><div className="flex h-12 w-12 shrink-0 items-center justify-center rounded-2xl bg-sky-50 text-sky-600"><Clock3 className="h-6 w-6" /></div></div>
                    <div className="mt-6 space-y-3">
                        {loading && transfers.length === 0 ? <div className="flex items-center justify-center gap-2 py-16 text-sm text-slate-400"><Loader2 className="h-4 w-4 animate-spin" />묶음을 불러오는 중…</div> : transfers.length === 0 ? <div className="rounded-2xl bg-slate-50 px-5 py-12 text-center text-sm leading-6 text-slate-400">아직 졸업 묶음이 없습니다.<br />왼쪽에서 첫 묶음을 만들어 보세요.</div> : transfers.map(transfer => { const meta = statusMeta[transfer.status]; const Icon = meta.icon; const source = departments.find(department => department.id === transfer.source_department_id); return <button key={transfer.id} onClick={() => setSelectedTransferId(transfer.id)} className={cn('w-full rounded-2xl border p-4 text-left transition-[transform,box-shadow,border-color,background-color] hover:-translate-y-0.5 hover:shadow-md active:scale-[0.99]', selectedTransferId === transfer.id ? 'border-[var(--groo-seed-stroke-brand-weak)] bg-[var(--groo-seed-bg-brand-weak)] shadow-md shadow-orange-900/5' : 'border-slate-200 bg-white')}><div className="flex items-start justify-between gap-3"><div><p className="text-base font-black text-slate-900">{transfer.graduation_year}년 · {source?.name || '출발 부서'}</p><p className="mt-1 text-xs text-slate-400">인계 {dateLabel(transfer.handoff_at)} · 대기 <span className="font-black tabular-nums">{transfer.memberCount}명</span></p></div><span className={cn('inline-flex shrink-0 items-center gap-1 rounded-full border px-2.5 py-1 text-[11px] font-black', meta.className)}><Icon className="h-3.5 w-3.5" />{meta.label}</span></div></button>; })}
                    </div>
                </div>
            </section>

            {selectedTransfer && <section className="rounded-[1.75rem] border border-slate-200 bg-white p-5 shadow-[0_16px_40px_rgba(15,23,42,0.06)] sm:p-7">
                <div className="flex flex-col gap-5 border-b border-slate-100 pb-6 lg:flex-row lg:items-end lg:justify-between"><div><div className="mb-2 flex items-center gap-2 text-xs font-black uppercase tracking-[0.15em] text-[var(--groo-seed-fg-brand-contrast)]"><ArrowRight className="h-4 w-4" />선택한 묶음 인수</div><h2 className="text-2xl font-black tracking-tight text-slate-900">{selectedTransfer.graduation_year}년 {departments.find(department => department.id === selectedTransfer.source_department_id)?.name || '출발 부서'} 졸업자</h2><p className="mt-2 text-sm leading-6 text-slate-500">인수할 사람만 선택하고 목적 부서와 조를 지정하세요. 새 소속 시작일은 아래 선택한 날짜로 이력에 기록되며, 이전 부서의 기도 원문 권한은 자동으로 이동하지 않습니다.</p></div><div className="rounded-2xl bg-slate-50 px-4 py-3 text-sm font-bold text-slate-600"><span className="font-black text-slate-900 tabular-nums">{pendingTransferMembers.length}</span>명 인수 대기 · <span className="font-black text-[var(--groo-seed-fg-positive)] tabular-nums">{transferMembers.length - pendingTransferMembers.length}</span>명 완료</div></div>
                <div className="mt-6 grid gap-4 lg:grid-cols-[1fr_1fr_1fr_auto]">
                    <label className="space-y-2 text-xs font-bold text-slate-500"><span>인수 부서</span><select value={destinationDepartmentId} onChange={event => setDestinationDepartmentId(event.target.value)} disabled={pendingTransferMembers.length === 0} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]"><option value="">목적 부서를 선택하세요</option>{destinationDepartments.map(department => <option key={department.id} value={department.id}>{department.name}</option>)}</select></label>
                    <label className="space-y-2 text-xs font-bold text-slate-500"><span>인수 조</span><select value={destinationGroupId} onChange={event => setDestinationGroupId(event.target.value)} disabled={!destinationDepartmentId || pendingTransferMembers.length === 0} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]"><option value="">조 미지정</option>{groups.map(group => <option key={group.id} value={group.id}>{group.name}</option>)}</select></label>
                    <label className="space-y-2 text-xs font-bold text-slate-500"><span>새 소속 시작일(이력 기준)</span><input type="date" value={handoffDate} onChange={event => setHandoffDate(event.target.value)} disabled={pendingTransferMembers.length === 0} className="h-12 w-full rounded-xl border border-slate-200 bg-slate-50 px-3 text-sm font-bold text-slate-800 outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-4 focus:ring-[var(--groo-seed-bg-brand-weak)]" /></label>
                    <button data-groo-variant="brandSolid" data-groo-loading={busy === 'accepting' ? 'true' : undefined} onClick={() => void accept()} disabled={!destinationDepartmentId || selectedTransferMemberIds.length === 0 || !!busy} className="inline-flex min-h-12 items-center justify-center gap-2 self-end rounded-xl px-5 text-sm font-black text-white shadow-lg shadow-orange-900/10 transition-[transform,background-color] active:scale-[0.96] disabled:cursor-not-allowed">{busy === 'accepting' ? <Loader2 className="h-4 w-4 animate-spin" /> : <Check className="h-4 w-4" />}{busy === 'accepting' ? '인수 처리 중…' : `${selectedTransferMemberIds.length}명 인수`}</button>
                </div>
                <div className="mt-6 overflow-hidden rounded-2xl border border-slate-200">
                    <div className="flex items-center justify-between bg-slate-50 px-4 py-3"><p className="text-sm font-black text-slate-800">묶음 구성원</p><button onClick={() => setSelectedTransferMemberIds(selectedTransferMemberIds.length === pendingTransferMembers.length ? [] : pendingTransferMembers.map(member => member.id))} disabled={pendingTransferMembers.length === 0} className="min-h-9 rounded-lg px-2 text-xs font-bold text-slate-600 transition-colors hover:bg-slate-100 disabled:text-slate-300">{selectedTransferMemberIds.length === pendingTransferMembers.length && pendingTransferMembers.length > 0 ? '선택 해제' : '대기자 전체 선택'}</button></div>
                    {detailLoading ? <div className="flex items-center justify-center gap-2 px-4 py-14 text-sm text-slate-400"><Loader2 className="h-4 w-4 animate-spin" />구성원을 불러오는 중…</div> : transferMembers.length === 0 ? <div className="px-4 py-14 text-center text-sm text-slate-400">이 묶음에 기록된 사람이 없습니다.</div> : <div className="divide-y divide-slate-100">{transferMembers.map(member => { const isSelected = selectedTransferMemberIds.includes(member.id); return <div key={member.id} className={cn('flex items-center gap-3 px-4 py-3 transition-colors', isSelected ? 'bg-[var(--groo-seed-bg-brand-weak)]' : '')}><div className="w-6 shrink-0">{member.status === 'pending' ? <input aria-label={`${member.personName} 선택`} type="checkbox" checked={isSelected} onChange={() => toggleTransferMember(member.id)} className="h-5 w-5 rounded border-slate-300 accent-[var(--groo-seed-fg-brand-contrast)]" /> : <CheckCircle2 className="h-5 w-5 text-[var(--groo-seed-fg-positive)]" />}</div><div className="flex min-w-0 flex-1 items-center gap-3"><div className={cn('flex h-9 w-9 shrink-0 items-center justify-center rounded-xl', member.status === 'accepted' ? 'bg-[var(--groo-seed-bg-positive-weak)] text-[var(--groo-seed-fg-positive)]' : 'bg-slate-100 text-slate-500')}><UserRound className="h-4 w-4" /></div><div className="min-w-0"><p className="truncate text-sm font-bold text-slate-800">{member.personName}</p><p className="mt-0.5 truncate text-xs text-slate-400">{member.phone || '연락처 없음'}</p></div></div>{member.status === 'accepted' ? <span className="shrink-0 text-right text-xs font-bold text-[var(--groo-seed-fg-positive)]">{member.destinationDepartmentName || '부서'}{member.destinationGroupName ? ` · ${member.destinationGroupName}` : ' · 조 미지정'}<span className="mt-0.5 block font-medium text-slate-400">{dateLabel(member.accepted_at)} 인수</span></span> : <span className="shrink-0 rounded-full border border-amber-200 bg-amber-50 px-2.5 py-1 text-[11px] font-black text-amber-700">대기</span>}</div>; })}</div>}
                </div>
                <p className="mt-4 text-xs leading-5 text-slate-400">인수는 기존 person을 유지한 새 소속 추가입니다. 과거 출발 부서의 기도 원문 열람 권한은 인수되지 않고, 본인만 자신의 전체 기도 이력을 계속 볼 수 있습니다.</p>
            </section>}
        </main>
    );
}
