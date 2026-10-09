'use client';

import React, { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import { supabase } from '@/lib/supabase';
import {
    UserCheck,
    Search,
    Loader2,
    Mail,
    Clock,
    CheckCircle2,
    XCircle,
    ShieldCheck,
    Phone,
    Building2,
    Calendar,
    ChevronDown,
    ChevronUp,
    KeyRound,
    Save,
    BriefcaseBusiness,
    RefreshCw,
    AlertCircle
} from 'lucide-react';
import { cn } from '@/lib/utils';
import { dialog } from '@/components/DialogProvider';
import {
    ADMIN_SCOPE_ROLE_LABELS,
    buildAdminScopeDraft,
    emptyAdminScopeDraft,
    saveAdminScopeDraft,
    type AdminScopeDraft,
    type AdminScopeRow,
    type DepartmentAdminScopeRole,
} from '@/lib/adminScopes';

interface RequestItem {
    id: string;
    full_name: string;
    email: string | null;
    phone: string | null;
    admin_status: 'pending' | 'approved' | 'rejected' | 'none';
    role: string;
    is_master: boolean;
    church_id: string | null;
    department_id?: string | null;
    created_at: string;
    churches?: { name: string } | null;
    departments?: { name: string } | null;
}

interface ViewerProfile {
    id: string;
    role: string | null;
    admin_status: string | null;
    is_master: boolean;
    church_id: string | null;
    churches?: { name: string } | null;
}

interface DepartmentOption {
    id: string;
    church_id: string;
    name: string;
    is_active?: boolean | null;
    ended_at?: string | null;
}

type JoinedName = { name?: string | null } | Array<{ name?: string | null }> | null;

type RequestQueryRecord = Omit<RequestItem, 'churches' | 'departments'> & {
    churches?: JoinedName;
    departments?: JoinedName;
};

interface AdminScopeEditorProps {
    requestName: string;
    departments: DepartmentOption[];
    scopes: AdminScopeRow[] | undefined;
    draft: AdminScopeDraft | undefined;
    loading: boolean;
    saving: boolean;
    canEdit: boolean;
    error: string | null;
    message: string | null;
    onToggleChurchAdmin: (checked: boolean) => void;
    onToggleDepartment: (role: DepartmentAdminScopeRole, departmentId: string) => void;
    onSave: () => void;
}

function AdminScopeEditor({
    requestName,
    departments,
    scopes,
    draft,
    loading,
    saving,
    canEdit,
    error,
    message,
    onToggleChurchAdmin,
    onToggleDepartment,
    onSave,
}: AdminScopeEditorProps) {
    const [nowMs] = useState(() => Date.now());
    const selectedDepartmentIds = (role: DepartmentAdminScopeRole) =>
        new Set(draft?.departmentIdsByRole[role] || []);
    const hasDepartmentScopes = draft
        ? Object.values(draft.departmentIdsByRole).some((departmentIds) => departmentIds.length > 0)
        : false;

    const isClosedDepartment = (department: DepartmentOption) => (
        department.is_active === false
        || Boolean(department.ended_at && new Date(department.ended_at).getTime() <= nowMs)
    );

    return (
        <div className="mt-8 rounded-2xl border border-groo-600/15 bg-white/80 p-6 shadow-sm dark:border-groo-500/15 dark:bg-slate-950/30 sm:p-8 md:col-span-3" data-testid={`admin-scope-editor-${requestName}`}>
            <div className="flex flex-col gap-4 border-b border-slate-100 pb-5 dark:border-slate-800 sm:flex-row sm:items-start sm:justify-between">
                <div className="flex items-start gap-3">
                    <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-groo-600/10 text-groo-600 dark:bg-groo-500/10 dark:text-groo-400">
                        <KeyRound className="h-5 w-5" />
                    </div>
                    <div>
                        <h4 className="text-sm font-black text-slate-900 dark:text-white">세부 관리자 권한</h4>
                        <p className="mt-1 text-xs font-medium leading-5 text-slate-500 dark:text-slate-400">
                            {requestName}님의 현재 범위를 확인하고 같은 교회 부서 권한을 조정합니다.
                        </p>
                    </div>
                </div>
                <span className="inline-flex w-fit items-center gap-1.5 rounded-lg border border-slate-200 bg-slate-50 px-3 py-1.5 text-[10px] font-black text-slate-500 dark:border-slate-700 dark:bg-slate-900 dark:text-slate-400">
                    <BriefcaseBusiness className="h-3.5 w-3.5" />
                    승인 완료 계정
                </span>
            </div>

            {loading ? (
                <div className="flex items-center gap-2 py-6 text-xs font-bold text-slate-400" role="status">
                    <Loader2 className="h-4 w-4 animate-spin" />
                    현재 권한을 불러오는 중입니다.
                </div>
            ) : (
                <>
                    <div className="pt-5">
                        <p className="mb-3 text-[10px] font-black uppercase tracking-widest text-slate-400">현재 적용 범위</p>
                        {scopes && scopes.length > 0 ? (
                            <div className="flex flex-wrap gap-2">
                                {scopes.map((scope) => {
                                    const departmentName = scope.department_id
                                        ? departments.find((department) => department.id === scope.department_id)?.name || '부서 정보 없음'
                                        : null;
                                    return (
                                        <span
                                            key={scope.id}
                                            className="inline-flex items-center gap-1.5 rounded-lg border border-[var(--groo-seed-stroke-positive-weak)] bg-[var(--groo-seed-bg-positive-weak)] px-3 py-2 text-xs font-black text-[var(--groo-seed-fg-positive)]"
                                        >
                                            <CheckCircle2 className="h-3.5 w-3.5" />
                                            {ADMIN_SCOPE_ROLE_LABELS[scope.scope_role]}
                                            {departmentName ? ` · ${departmentName}` : ''}
                                        </span>
                                    );
                                })}
                            </div>
                        ) : (
                            <div className="rounded-xl border border-dashed border-amber-200 bg-amber-50/70 px-4 py-3 dark:border-amber-500/20 dark:bg-amber-500/5">
                                <p className="text-xs font-black text-amber-700 dark:text-amber-300">세부 권한 미지정</p>
                                <p className="mt-1 text-xs font-medium leading-5 text-amber-700/80 dark:text-amber-200/80">
                                    필요한 범위를 아래에서 선택해 저장하세요. 승인 상태만으로 세부 권한을 자동 부여하지 않습니다.
                                </p>
                            </div>
                        )}
                    </div>

                    {canEdit && draft ? (
                        <div className="mt-6 space-y-5 border-t border-slate-100 pt-6 dark:border-slate-800">
                            <div className="flex items-center justify-between gap-4">
                                <div>
                                    <p className="text-[10px] font-black uppercase tracking-widest text-slate-400">권한 편집</p>
                                    <p className="mt-1 text-xs font-medium text-slate-500 dark:text-slate-400">현재 권한 효력은 서버 권한 정책을 따릅니다. 저장에 실패하면 선택 내용은 유지됩니다.</p>
                                </div>
                                <button
                                    type="button"
                                    onClick={onSave}
                                    disabled={saving}
                                    data-groo-variant="brandSolid"
                                    className="inline-flex h-9 shrink-0 items-center gap-2 rounded-lg px-3.5 text-xs font-black text-white shadow-sm transition disabled:cursor-not-allowed disabled:opacity-50"
                                >
                                    {saving ? <Loader2 className="h-3.5 w-3.5 animate-spin" /> : <Save className="h-3.5 w-3.5" />}
                                    {saving ? '저장 중' : '권한 저장'}
                                </button>
                            </div>

                            <label className="flex cursor-pointer items-start gap-3 rounded-xl border border-slate-200 bg-slate-50/70 p-4 transition hover:border-groo-600/40 dark:border-slate-700 dark:bg-slate-900/50">
                                <input
                                    type="checkbox"
                                    checked={draft.churchAdmin}
                                    onChange={(event) => onToggleChurchAdmin(event.target.checked)}
                                    disabled={saving || (!draft.churchAdmin && hasDepartmentScopes)}
                                    className="mt-0.5 h-4 w-4 accent-groo-600"
                                />
                                <span>
                                    <span className="block text-sm font-black text-slate-800 dark:text-slate-100">{ADMIN_SCOPE_ROLE_LABELS.church_admin}</span>
                                    <span className="mt-1 block text-xs font-medium leading-5 text-slate-500 dark:text-slate-400">소속 교회의 모든 부서와 관리자 업무를 관리합니다. 부서 권한과 함께 지정할 수 없습니다.</span>
                                </span>
                            </label>

                            <div className="grid grid-cols-1 gap-4 lg:grid-cols-2">
                                {(['department_pastor', 'department_officer'] as DepartmentAdminScopeRole[]).map((role) => {
                                    const selected = selectedDepartmentIds(role);
                                    const otherRole = role === 'department_pastor' ? 'department_officer' : 'department_pastor';
                                    const selectedInOtherRole = selectedDepartmentIds(otherRole);
                                    return (
                                        <fieldset key={role} className="rounded-xl border border-slate-200 p-4 dark:border-slate-700">
                                            <legend className="px-1 text-sm font-black text-slate-800 dark:text-slate-100">{ADMIN_SCOPE_ROLE_LABELS[role]}</legend>
                                            <p className="mb-3 mt-1 text-xs font-medium text-slate-500 dark:text-slate-400">여러 부서를 동시에 선택할 수 있으며, 한 부서에는 한 역할만 지정합니다.</p>
                                            <div className="space-y-2">
                                                {departments.length > 0 ? departments.map((department) => {
                                                    const checked = selected.has(department.id);
                                                    const closed = isClosedDepartment(department);
                                                    const assignedToOtherRole = selectedInOtherRole.has(department.id);
                                                    return (
                                                        <label
                                                            key={`${role}-${department.id}`}
                                                            className={cn(
                                                                'flex items-center gap-3 rounded-lg px-3 py-2 text-xs font-bold transition',
                                                                closed && !checked
                                                                    ? 'cursor-not-allowed text-slate-400 dark:text-slate-600'
                                                                    : 'cursor-pointer text-slate-700 hover:bg-slate-50 dark:text-slate-300 dark:hover:bg-slate-800/60'
                                                            )}
                                                        >
                                                            <input
                                                                                        type="checkbox"
                                                                checked={checked}
                                                                onChange={() => onToggleDepartment(role, department.id)}
                                                                disabled={saving || (draft.churchAdmin && !checked) || (assignedToOtherRole && !checked) || (closed && !checked)}
                                                                className="h-4 w-4 accent-groo-600"
                                                            />
                                                            <span className="min-w-0 flex-1 truncate">{department.name}</span>
                                                            {closed && <span className="text-[10px] font-black text-slate-400">종료</span>}
                                                        </label>
                                                    );
                                                }) : (
                                                    <p className="rounded-lg bg-slate-50 px-3 py-3 text-xs font-bold text-slate-400 dark:bg-slate-900">선택 가능한 부서가 없습니다.</p>
                                                )}
                                            </div>
                                        </fieldset>
                                    );
                                })}
                            </div>
                        </div>
                    ) : null}

                    {message && (
                        <p className="mt-4 flex items-center gap-2 text-xs font-bold text-emerald-600 dark:text-emerald-400" role="status">
                            <CheckCircle2 className="h-4 w-4" />
                            {message}
                        </p>
                    )}
                    {error && (
                        <p className="mt-4 flex items-start gap-2 rounded-xl border border-rose-200 bg-rose-50 px-3 py-3 text-xs font-bold leading-5 text-rose-700 dark:border-rose-500/20 dark:bg-rose-500/10 dark:text-rose-300" role="alert">
                            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
                            <span>{error}</span>
                        </p>
                    )}
                </>
            )}

            {!canEdit && !loading && (
                <p className="mt-5 flex items-center gap-2 text-xs font-bold text-slate-400">
                    <RefreshCw className="h-3.5 w-3.5" />
                    master 또는 교회 전체 관리자만 이 범위를 변경할 수 있습니다.
                </p>
            )}
        </div>
    );
}

export default function AdminRequestsPage() {
    const [loading, setLoading] = useState(true);
    const [requests, setRequests] = useState<RequestItem[]>([]);
    const [searchTerm, setSearchTerm] = useState('');
    const [activeTab, setActiveTab] = useState<'pending' | 'completed'>('pending');
    const [profile, setProfile] = useState<ViewerProfile | null>(null);
    const [canEditScopes, setCanEditScopes] = useState(false);
    const [expandedRows, setExpandedRows] = useState<Set<string>>(new Set());
    const [scopeRowsByAccount, setScopeRowsByAccount] = useState<Record<string, AdminScopeRow[]>>({});
    const [scopeDraftsByAccount, setScopeDraftsByAccount] = useState<Record<string, AdminScopeDraft>>({});
    const [departmentsByChurch, setDepartmentsByChurch] = useState<Record<string, DepartmentOption[]>>({});
    const [scopeLoadingByAccount, setScopeLoadingByAccount] = useState<Record<string, boolean>>({});
    const [scopeSavingByAccount, setScopeSavingByAccount] = useState<Record<string, boolean>>({});
    const [scopeErrorsByAccount, setScopeErrorsByAccount] = useState<Record<string, string | null>>({});
    const [scopeMessagesByAccount, setScopeMessagesByAccount] = useState<Record<string, string | null>>({});
    const router = useRouter();

    const fetchScopeEditorData = React.useCallback(async (request: RequestItem) => {
        if (!canEditScopes || request.admin_status !== 'approved' || !request.church_id) return;

        setScopeLoadingByAccount((current) => ({ ...current, [request.id]: true }));
        setScopeErrorsByAccount((current) => ({ ...current, [request.id]: null }));
        setScopeMessagesByAccount((current) => ({ ...current, [request.id]: null }));

        try {
            const [scopeResult, departmentResult] = await Promise.all([
                supabase
                    .from('account_admin_scopes')
                    .select('id, account_id, church_id, department_id, scope_role, status, starts_at, ends_at, granted_at, revoked_at')
                    .eq('account_id', request.id)
                    .eq('church_id', request.church_id)
                    .eq('status', 'active')
                    .order('scope_role', { ascending: true })
                    .order('department_id', { ascending: true }),
                supabase
                    .from('departments')
                    .select('id, church_id, name, is_active, ended_at')
                    .eq('church_id', request.church_id)
                    .order('name', { ascending: true }),
            ]);

            if (scopeResult.error) throw scopeResult.error;
            if (departmentResult.error) throw departmentResult.error;

            const scopes = ((scopeResult.data || []) as AdminScopeRow[]).filter((scope) => (
                scope.status === 'active'
                && new Date(scope.starts_at).getTime() <= Date.now()
                && (!scope.ends_at || new Date(scope.ends_at).getTime() > Date.now())
            ));
            const departments = (departmentResult.data || []) as DepartmentOption[];
            setScopeRowsByAccount((current) => ({ ...current, [request.id]: scopes }));
            setScopeDraftsByAccount((current) => ({
                ...current,
                [request.id]: buildAdminScopeDraft(scopes),
            }));
            setDepartmentsByChurch((current) => ({ ...current, [request.church_id as string]: departments }));
        } catch (error) {
            console.error('Error fetching administrator scopes:', error);
            setScopeErrorsByAccount((current) => ({
                ...current,
                [request.id]: '현재 세부 권한을 불러오지 못했습니다. 잠시 후 다시 펼쳐 주세요.',
            }));
        } finally {
            setScopeLoadingByAccount((current) => ({ ...current, [request.id]: false }));
        }
    }, [canEditScopes]);

    const toggleRow = (request: RequestItem) => {
        const id = request.id;
        const newSet = new Set(expandedRows);
        if (newSet.has(id)) {
            newSet.delete(id);
        } else {
            newSet.add(id);
            if (activeTab === 'completed' && request.admin_status === 'approved') {
                void fetchScopeEditorData(request);
            }
        }
        setExpandedRows(newSet);
    };

    const fetchRequests = React.useCallback(async (currentProfile: ViewerProfile) => {
        setLoading(true);
        try {
            let query = supabase
                .from('profiles')
                .select(`
                    id,
                    full_name,
                    email,
                    phone,
                    admin_status,
                    role,
                    is_master,
                    church_id,
                    department_id,
                    created_at,
                    churches (name),
                    departments!profiles_department_id_fkey (name)
                `)
                .neq('admin_status', 'none');

            if (currentProfile.role === 'admin' && !currentProfile.is_master) {
                query = query.eq('church_id', currentProfile.church_id);
            }

            const { data, error } = await query.order('created_at', { ascending: false });

            if (error) throw error;

            // 데이터 구조 가공: Supabase 조인이 배열로 오거나 객체로 올 경우 모두 대응
            const formattedData: RequestItem[] = ((data || []) as unknown as RequestQueryRecord[]).map(item => {
                // 교회 정보 추출
                let churchObj = null;
                if (item.churches) {
                    const churchData = Array.isArray(item.churches) ? item.churches[0] : item.churches;
                    if (churchData?.name) {
                        churchObj = { name: churchData.name };
                    }
                }

                // 부서 정보 추출
                let deptObj = null;
                if (item.departments) {
                    const deptData = Array.isArray(item.departments) ? item.departments[0] : item.departments;
                    if (deptData?.name) {
                        deptObj = { name: deptData.name };
                    }
                }

                return {
                    ...item,
                    churches: churchObj,
                    departments: deptObj
                };
            });

            setRequests(formattedData);
        } catch (error) {
            console.error('Error fetching requests:', error);
        } finally {
            setLoading(false);
        }
    }, []);

    const init = React.useCallback(async () => {
        const { data: { session } } = await supabase.auth.getSession();
        if (!session) {
            router.push('/login');
            return;
        }

        const { data: currentProfile, error: profileError } = await supabase
            .from('profiles')
            .select('id, role, admin_status, is_master, church_id, churches(name)')
            .eq('id', session.user.id)
            .single();

        if (profileError || !currentProfile) {
            router.push('/login?error=unauthorized');
            return;
        }

        let hasFullChurchScope = Boolean(currentProfile.is_master);
        if (!hasFullChurchScope && currentProfile.role === 'admin' && currentProfile.admin_status === 'approved' && currentProfile.church_id) {
            const { data: canManage, error: scopeError } = await supabase.rpc('can_manage_department', {
                p_church_id: currentProfile.church_id,
                p_department_id: null,
            });
            if (scopeError) {
                console.error('Error checking administrator scope:', scopeError);
            }
            hasFullChurchScope = !scopeError && canManage === true;
        }

        if (!hasFullChurchScope) {
            router.push('/login?error=unauthorized');
            return;
        }

        const viewerProfile: ViewerProfile = {
            ...(currentProfile as Omit<ViewerProfile, 'churches'>),
            churches: Array.isArray(currentProfile.churches)
                ? currentProfile.churches[0] || null
                : currentProfile.churches || null,
        };
        setProfile(viewerProfile);
        setCanEditScopes(true);
        await fetchRequests(viewerProfile);
    }, [router, fetchRequests]);

    useEffect(() => {
        init();
    }, [init]);

    const handleStatusChange = async (targetId: string, newStatus: 'approved' | 'rejected') => {
        try {
            const { error } = await supabase
                .from('profiles')
                .update({
                    admin_status: newStatus,
                    role: newStatus === 'approved' ? 'admin' : 'member'
                })
                .eq('id', targetId);

            if (error) throw error;
            if (profile) await fetchRequests(profile);
        } catch (error) {
            console.error('Error updating status:', error);
            await dialog.alert('상태 업데이트 중 오류가 발생했습니다.');
        }
    };

    const updateScopeDraft = (accountId: string, update: (draft: AdminScopeDraft) => AdminScopeDraft) => {
        setScopeDraftsByAccount((current) => ({
            ...current,
            [accountId]: update(current[accountId] || emptyAdminScopeDraft()),
        }));
        setScopeErrorsByAccount((current) => ({ ...current, [accountId]: null }));
        setScopeMessagesByAccount((current) => ({ ...current, [accountId]: null }));
    };

    const toggleChurchAdminScope = (accountId: string, checked: boolean) => {
        updateScopeDraft(accountId, (draft) => ({ ...draft, churchAdmin: checked }));
    };

    const toggleDepartmentScope = (accountId: string, role: DepartmentAdminScopeRole, departmentId: string) => {
        updateScopeDraft(accountId, (draft) => {
            const existing = new Set(draft.departmentIdsByRole[role]);
            if (existing.has(departmentId)) {
                existing.delete(departmentId);
            } else {
                existing.add(departmentId);
            }
            return {
                ...draft,
                departmentIdsByRole: {
                    ...draft.departmentIdsByRole,
                    [role]: [...existing].sort(),
                },
            };
        });
    };

    const handleScopeSave = async (request: RequestItem) => {
        if (!request.church_id || !canEditScopes) return;
        const draft = scopeDraftsByAccount[request.id];
        const currentScopes = scopeRowsByAccount[request.id] || [];
        if (!draft) return;

        setScopeSavingByAccount((current) => ({ ...current, [request.id]: true }));
        setScopeErrorsByAccount((current) => ({ ...current, [request.id]: null }));
        setScopeMessagesByAccount((current) => ({ ...current, [request.id]: null }));
        try {
            const result = await saveAdminScopeDraft(supabase, {
                accountId: request.id,
                churchId: request.church_id,
                currentScopes,
                draft,
            });
            await fetchScopeEditorData(request);
            setScopeMessagesByAccount((current) => ({
                ...current,
                [request.id]: result.grantedCount || result.revokedCount
                    ? '세부 권한을 저장했습니다.'
                    : '변경된 세부 권한이 없습니다.',
            }));
        } catch (error) {
            console.error('Error saving administrator scopes:', error);
            setScopeErrorsByAccount((current) => ({
                ...current,
                [request.id]: error instanceof Error
                    ? error.message
                    : '세부 권한을 저장하지 못했습니다. 변경 내용은 유지되므로 다시 시도해 주세요.',
            }));
        } finally {
            setScopeSavingByAccount((current) => ({ ...current, [request.id]: false }));
        }
    };

    const filteredRequests = requests.filter(req => {
        const matchesTab = activeTab === 'pending'
            ? req.admin_status === 'pending'
            : (req.admin_status === 'approved' || req.admin_status === 'rejected');

        const matchesSearch =
            req.full_name?.toLowerCase().includes(searchTerm.toLowerCase()) ||
            req.email?.toLowerCase().includes(searchTerm.toLowerCase()) ||
            req.churches?.name?.toLowerCase().includes(searchTerm.toLowerCase());

        return matchesTab && matchesSearch;
    });

    return (
        <div className="space-y-8 sm:space-y-12 max-w-7xl mx-auto">
            <header className="space-y-8">
                <div className="flex flex-col md:flex-row md:items-end justify-between gap-6">
                    <div className="space-y-1.5">
                        <div className="inline-flex items-center gap-2 px-3 py-1 bg-groo-600/10 dark:bg-groo-500/10 text-groo-600 dark:text-groo-400 rounded-full text-[10px] font-black uppercase tracking-widest border border-groo-600/20 mb-2">
                            <UserCheck className="w-3.5 h-3.5" />
                            Admin Management
                        </div>
                        <h1 className="text-3xl sm:text-4xl font-black text-slate-900 dark:text-white tracking-tighter">
                            관리자 권한 요청 <span className="text-groo-600 dark:text-groo-400">내역</span>
                        </h1>
                        <p className="text-slate-500 dark:text-slate-500 font-bold text-xs sm:text-sm tracking-tight">
                            {profile?.is_master
                                ? '전체 교회의 관리자 권한 신청 내역을 검토하고 승인할 수 있습니다.'
                                : `${profile?.churches?.name || '소속 교회'}의 관리자 권한 신청 내역입니다.`}
                        </p>
                    </div>

                    <div className="flex bg-white dark:bg-[#111827]/40 p-1 rounded-2xl border border-slate-200 dark:border-slate-800 shadow-sm min-w-[240px]">
                        <button
                            onClick={() => setActiveTab('pending')}
                            className={cn(
                                "flex-1 px-4 py-2 rounded-xl text-xs font-black transition-all duration-300",
                                activeTab === 'pending'
                                    ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                    : "text-slate-400 hover:text-slate-600 dark:hover:text-slate-300"
                            )}
                        >
                            대기 중인 요청
                        </button>
                        <button
                            onClick={() => setActiveTab('completed')}
                            className={cn(
                                "flex-1 px-4 py-2 rounded-xl text-xs font-black transition-all duration-300",
                                activeTab === 'completed'
                                    ? "bg-[var(--groo-seed-bg-brand-weak)] text-[var(--groo-seed-fg-brand-contrast)] ring-1 ring-[var(--groo-seed-stroke-brand-weak)]"
                                    : "text-slate-400 hover:text-slate-600 dark:hover:text-slate-300"
                            )}
                        >
                            처리 완료
                        </button>
                    </div>
                </div>

                <div className="relative group">
                    <Search className="absolute left-4 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-300 group-focus-within:text-teal-500 transition-colors" />
                    <input
                        type="text"
                        placeholder="이름, 이메일, 교회명으로 검색..."
                        value={searchTerm}
                        onChange={(e) => setSearchTerm(e.target.value)}
                        className="w-full h-[56px] pl-12 pr-6 bg-white dark:bg-[#111827]/40 border border-slate-200 dark:border-slate-800 rounded-2xl text-slate-700 dark:text-slate-200 font-bold text-sm focus:outline-none focus:ring-4 focus:ring-teal-500/10 focus:border-teal-500 transition-all shadow-sm group-hover:border-slate-300 dark:group-hover:border-slate-700"
                    />
                </div>
            </header>

            <div className="bg-white dark:bg-[#111827]/60 backdrop-blur-xl border border-slate-200 dark:border-slate-800/60 rounded-2xl sm:rounded-3xl shadow-xl dark:shadow-2xl overflow-hidden mb-12">
                {loading ? (
                    <div className="py-20 flex flex-col items-center justify-center gap-6">
                        <div className="relative">
                            <div className="w-16 h-16 border-4 border-groo-600/20 border-t-teal-600 rounded-full animate-spin" />
                            <Loader2 className="absolute top-1/2 left-1/2 -translate-x-1/2 -translate-y-1/2 w-6 h-6 text-groo-600 animate-pulse" />
                        </div>
                        <p className="text-slate-400 font-black text-xs uppercase tracking-[0.3em] animate-pulse">Requesting Data...</p>
                    </div>
                ) : filteredRequests.length === 0 ? (
                    <div className="py-20 flex flex-col items-center justify-center gap-8 text-center px-10">
                        <div className="w-24 h-24 bg-gradient-to-b from-slate-50 to-slate-100 dark:from-slate-800/50 dark:to-slate-900/50 border border-slate-200/50 dark:border-slate-700/50 rounded-full flex items-center justify-center shadow-inner">
                            <ShieldCheck className="w-12 h-12 text-slate-300 dark:text-slate-600" />
                        </div>
                        <div className="space-y-3">
                            <h3 className="text-2xl font-black text-slate-900 dark:text-white tracking-tight">표시할 요청이 없습니다</h3>
                            <p className="text-slate-500 font-medium max-w-sm mx-auto text-sm leading-relaxed">
                                현재 선택된 항목에 해당하는 권한 요청 내역이 없습니다. 다른 탭을 확인하거나 검색어를 지워보세요.
                            </p>
                        </div>
                    </div>
                ) : (
                    <div className="overflow-x-auto">
                        <table className="w-full border-separate border-spacing-y-0">
                            <thead>
                                <tr className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] bg-slate-50/50 dark:bg-slate-800/20">
                                    <th className="pl-6 sm:pl-10 py-5 text-left">신청자</th>
                                    <th className="px-6 py-5 text-left hidden md:table-cell">소속 요약</th>
                                    <th className="px-6 py-5 text-center">진행 상태</th>
                                    <th className="pr-6 sm:pr-10 py-5 text-right">관리 제어</th>
                                </tr>
                            </thead>
                            <tbody className="divide-y divide-slate-100 dark:divide-slate-800/50">
                                {filteredRequests.map((req) => {
                                    const isExpanded = expandedRows.has(req.id);
                                    return (
                                        <React.Fragment key={req.id}>
                                            <tr
                                                onClick={() => toggleRow(req)}
                                                className={cn(
                                                    "group cursor-pointer transition-all duration-300",
                                                    isExpanded
                                                        ? "bg-groo-50/50 dark:bg-groo-500/5 shadow-sm"
                                                        : "hover:bg-slate-50 dark:hover:bg-slate-800/40"
                                                )}
                                            >
                                                <td className="pl-6 sm:pl-10 py-5">
                                                    <div className="flex items-center gap-4">
                                                        <div className="w-10 h-10 rounded-xl bg-slate-100 dark:bg-slate-800/40 flex items-center justify-center text-slate-400 font-black group-hover:scale-105 group-hover:bg-groo-600 group-hover:text-white transition-all duration-300 text-sm">
                                                            {req.full_name?.[0] || 'U'}
                                                        </div>
                                                        <div>
                                                            <p className="font-black text-slate-900 dark:text-white text-base tracking-tight hover:text-groo-600 dark:hover:text-groo-400 transition-colors leading-none mb-1">{req.full_name}</p>
                                                            <p className="text-[9px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest leading-none">{req.email}</p>
                                                        </div>
                                                    </div>
                                                </td>
                                                <td className="px-6 py-5 hidden md:table-cell text-left">
                                                    <div className="flex flex-col">
                                                        <span className="text-xs font-bold text-slate-600 dark:text-slate-300">{req.churches?.name}</span>
                                                        {req.departments?.name && (
                                                            <span className="text-[10px] text-slate-400 font-bold">
                                                                {req.departments.name}
                                                            </span>
                                                        )}
                                                    </div>
                                                </td>
                                                <td className="px-6 py-5 text-center">
                                                    {req.admin_status === 'pending' ? (
                                                        <span className="inline-flex items-center gap-1.5 px-3 py-1 bg-yellow-50 dark:bg-yellow-500/5 border border-yellow-200/50 dark:border-yellow-500/20 text-yellow-600 dark:text-yellow-500 text-[10px] font-black uppercase tracking-wider rounded-lg">
                                                            <Clock className="w-3 h-3" />
                                                            대기중
                                                        </span>
                                                    ) : req.admin_status === 'approved' ? (
                                                        <span className="inline-flex items-center gap-1.5 px-3 py-1 bg-emerald-50 dark:bg-emerald-500/5 border border-emerald-200/50 dark:border-emerald-500/20 text-emerald-600 dark:text-emerald-500 text-[10px] font-black uppercase tracking-wider rounded-lg">
                                                            <CheckCircle2 className="w-3 h-3" />
                                                            승인됨
                                                        </span>
                                                    ) : (
                                                        <span className="inline-flex items-center gap-1.5 px-3 py-1 bg-rose-50 dark:bg-rose-500/5 border border-rose-200/50 dark:border-rose-500/20 text-rose-600 dark:text-rose-500 text-[10px] font-black uppercase tracking-wider rounded-lg">
                                                            <XCircle className="w-3 h-3" />
                                                            거절됨
                                                        </span>
                                                    )}
                                                </td>
                                                <td className="pr-6 sm:pr-10 py-5 text-right">
                                                    <div className="flex items-center justify-end gap-2">
                                                        {req.admin_status === 'pending' && (
                                                            <div className="flex items-center gap-2 animate-in fade-in slide-in-from-right-2 duration-200">
                                                                <button
                                                                    onClick={(e) => { e.stopPropagation(); handleStatusChange(req.id, 'rejected'); }}
                                                                    className="h-8 px-3 text-[10px] font-black text-rose-600 bg-rose-50 dark:bg-rose-500/10 border border-rose-200/50 dark:border-rose-500/20 rounded-lg hover:bg-rose-600 hover:text-white transition-all"
                                                                >
                                                                    거절
                                                                </button>
                                                                <button data-groo-variant="brandSolid"
                                                                    onClick={(e) => { e.stopPropagation(); handleStatusChange(req.id, 'approved'); }}
                                                                    className="h-8 px-4 text-[10px] font-black text-white rounded-lg shadow-sm transition-all"
                                                                >
                                                                    승인
                                                                </button>
                                                            </div>
                                                        )}
                                                        <button
                                                            className="w-8 h-8 rounded-lg flex items-center justify-center hover:bg-slate-200 dark:hover:bg-slate-700 transition-colors text-slate-400"
                                                            title="상세 정보"
                                                        >
                                                            {isExpanded ? <ChevronUp className="w-4 h-4" /> : <ChevronDown className="w-4 h-4" />}
                                                        </button>
                                                    </div>
                                                </td>
                                            </tr>
                                            {isExpanded && (
                                                <tr className="animate-in slide-in-from-top-2 duration-300">
                                                    <td colSpan={4} className="px-6 pb-6 pt-2">
                                                        <div className="grid grid-cols-1 md:grid-cols-3 gap-8 p-8 bg-slate-50/50 dark:bg-slate-900/50 rounded-2xl border border-slate-200/50 dark:border-slate-800/50">
                                                            <div className="space-y-4">
                                                                <h4 className="text-[10px] font-black text-slate-400 uppercase tracking-widest px-1">기본 연락 정보</h4>
                                                                <div className="space-y-3">
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <Mail className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">E-mail</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">{req.email || '미등록'}</p>
                                                                        </div>
                                                                    </div>
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <Phone className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">Phone</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">{req.phone || '미등록'}</p>
                                                                        </div>
                                                                    </div>
                                                                </div>
                                                            </div>

                                                            <div className="space-y-4">
                                                                <h4 className="text-[10px] font-black text-slate-400 uppercase tracking-widest px-1">상세 소속 정보</h4>
                                                                <div className="space-y-3">
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <Building2 className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">Church Name</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">{req.churches?.name || '정보 없음'}</p>
                                                                        </div>
                                                                    </div>
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <ShieldCheck className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">Department</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">{req.departments?.name || '정보 없음'}</p>
                                                                        </div>
                                                                    </div>
                                                                </div>
                                                            </div>

                                                            <div className="space-y-4">
                                                                <h4 className="text-[10px] font-black text-slate-400 uppercase tracking-widest px-1">신청 타임라인</h4>
                                                                <div className="space-y-3">
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <Calendar className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">Request Date</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">
                                                                                {new Date(req.created_at).toLocaleDateString('ko-KR', { month: 'long', day: 'numeric', year: 'numeric' })}
                                                                            </p>
                                                                        </div>
                                                                    </div>
                                                                    <div className="flex items-center gap-3 group/info">
                                                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800 flex items-center justify-center text-slate-400 group-hover/info:text-groo-500 transition-colors">
                                                                            <Clock className="w-4 h-4" />
                                                                        </div>
                                                                        <div>
                                                                            <p className="text-[10px] font-bold text-slate-400 leading-none mb-1">Time</p>
                                                                            <p className="text-xs font-bold text-slate-700 dark:text-slate-300">
                                                                                {new Date(req.created_at).toLocaleTimeString('ko-KR', { hour: '2-digit', minute: '2-digit' })}
                                                                            </p>
                                                                        </div>
                                                                    </div>
                                                                </div>
                                                            </div>
                                                            {activeTab === 'completed' && req.admin_status === 'approved' && !req.is_master && req.church_id && (
                                                                <AdminScopeEditor
                                                                    requestName={req.full_name}
                                                                    departments={departmentsByChurch[req.church_id] || []}
                                                                    scopes={scopeRowsByAccount[req.id]}
                                                                    draft={scopeDraftsByAccount[req.id]}
                                                                    loading={scopeLoadingByAccount[req.id] === true}
                                                                    saving={scopeSavingByAccount[req.id] === true}
                                                                    canEdit={canEditScopes}
                                                                    error={scopeErrorsByAccount[req.id] || null}
                                                                    message={scopeMessagesByAccount[req.id] || null}
                                                                    onToggleChurchAdmin={(checked) => toggleChurchAdminScope(req.id, checked)}
                                                                    onToggleDepartment={(role, departmentId) => toggleDepartmentScope(req.id, role, departmentId)}
                                                                    onSave={() => void handleScopeSave(req)}
                                                                />
                                                            )}
                                                        </div>
                                                    </td>
                                                </tr>
                                            )}
                                        </React.Fragment>
                                    );
                                })}
                            </tbody>
                        </table>
                    </div>
                )}
            </div>

        </div>
    );
}
