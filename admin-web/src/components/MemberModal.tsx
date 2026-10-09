'use client';

import { useState, useEffect } from 'react';
import { supabase } from '@/lib/supabase';
import { Modal } from '@/components/Modal';
import { dialog } from '@/components/DialogProvider';
import RichTextEditor from '@/components/RichTextEditor';
import {
    movePersonMembershipToGroup,
    upsertMemberPersonMembership,
} from '@/lib/memberWriteRpc';
import { checkDirectoryDuplicate, directorySuggestionKey } from '@/lib/directoryDuplicate';
import {
    mapCanonicalDirectoryRow,
    PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT,
    routeIdentityForCanonicalRow,
} from '@/lib/personDepartmentDirectoryDetail';

export interface MemberProfile {
    id: string;
    membership_id?: string | null;
    legacy_member_directory_id?: string | null;
    route_identity?: 'legacy' | 'membership';
    full_name: string;
    phone: string | null;
    spouse_name: string | null;
    children_info: string | null;
    family_name?: string | null;
    group_name: string | null;
    group_id?: string | null;
    unassign_group?: boolean;
    department_id: string | null;
    role_in_group: string;
    birth_date: string | null;
    wedding_anniversary: string | null;
    notes: string | null;
    avatar_url?: string | null;
    starts_at?: string | null;
    ends_at?: string | null;
    is_linked: boolean;
    person_id: string | null;
    church_id?: string | null;
    is_active?: boolean;
    family_id?: string | null;
    departments?: { name: string; color_hex: string };
}

interface MemberModalProps {
    isOpen: boolean;
    onClose: () => void;
    onSuccess: (member: MemberProfile) => void | Promise<void>;
    member?: MemberProfile; // If provided, it's Edit mode
    churchId: string;
    departmentId?: string;
    groupId?: string;
    groupName?: string;
    departments: { id: string; name: string; profile_mode?: 'individual' | 'couple' | null }[];
    groups?: { id?: string; department_id: string; name: string }[]; // For local state support (Regrouping Dashboard)
    persistImmediately?: boolean; // If false, will not call Supabase and just return the data on success
    effectiveWeekDate?: string | null;
}

export const MemberModal: React.FC<MemberModalProps> = ({
    isOpen,
    onClose,
    onSuccess,
    member,
    churchId,
    departmentId,
    groupId,
    groupName,
    departments,
    groups,
    persistImmediately = true,
    effectiveWeekDate,
}) => {
    const [loading, setLoading] = useState(false);
    const [formData, setFormData] = useState<Partial<MemberProfile>>({
        full_name: '',
        phone: '',
        spouse_name: '',
        children_info: '',
        group_id: groupId ?? undefined,
        group_name: groupName || '',
        department_id: departmentId || '',
        role_in_group: 'member',
        birth_date: '',
        wedding_anniversary: '',
        notes: '',
        is_linked: false,
        person_id: null
    });

    const [availableGroups, setAvailableGroups] = useState<{ id?: string; name: string }[]>([]);
    const [nameSuggestions, setNameSuggestions] = useState<MemberProfile[]>([]);
    const selectedProfileMode = departments.find(department => department.id === formData.department_id)?.profile_mode || 'individual';
    const isCoupleProfileMode = selectedProfileMode === 'couple';

    useEffect(() => {
        if (member) {
            setFormData({
                ...member,
                department_id: member.department_id || departmentId,
                group_id: member.group_id ?? undefined,
            });
        } else {
            setFormData({
                full_name: '',
                phone: '',
                spouse_name: '',
                children_info: '',
                group_id: groupId ?? undefined,
                group_name: groupName || '',
                department_id: departmentId || '',
                role_in_group: 'member',
                birth_date: '',
                wedding_anniversary: '',
                notes: '',
                is_linked: false,
                person_id: null
            });
        }
    }, [member, departmentId, groupId, groupName, isOpen]);

    useEffect(() => {
        const fetchGroups = async () => {
            if (formData.department_id) {
                // If local groups are provided (Regrouping Dashboard), use them
                if (groups && groups.length > 0) {
                    const localGroups = groups
                        .filter(g => g.department_id === formData.department_id)
                        .map(g => ({ id: g.id, name: g.name }));
                    setAvailableGroups(localGroups);
                } else {
                    // Otherwise fetch from DB
                    const { data } = await supabase
                        .from('groups')
                        .select('id, name')
                        .eq('church_id', churchId)
                        .eq('department_id', formData.department_id)
                        .eq('is_active', true)
                        .order('name');
                    setAvailableGroups(data || []);
                }
            } else {
                setAvailableGroups([]);
            }
        };
        fetchGroups();
    }, [churchId, formData.department_id, groups]);

    const handleSubmit = async (e: React.FormEvent) => {
        e.preventDefault();
        if (!formData.phone?.trim()) {
            await dialog.alert('전화번호는 필수 입력 사항입니다.');
            return;
        }
        setLoading(true);
        try {
            const {
                ...dataToSave
            } = {
                ...formData,
                phone: (formData.phone || '').replace(/[^0-9]/g, ''),
                church_id: churchId,
                spouse_name: isCoupleProfileMode ? (formData.spouse_name || '') : null,
                children_info: isCoupleProfileMode ? (formData.children_info || '') : null,
                wedding_anniversary: isCoupleProfileMode ? (formData.wedding_anniversary || '') : null,
            };

            // Remove internal state keys if they exist from spread (defensive)
            const keysToDelete = ['departments', 'profiles', '_availableGroups', '_profileMode', '_affiliations'];
            keysToDelete.forEach(key => {
                delete (dataToSave as Record<string, unknown>)[key];
            });

            let result;
            if (!persistImmediately) {
                // Return dummy ID for temporary member
                result = {
                    ...dataToSave,
                    id: `temp-${Date.now()}-${Math.random().toString(36).substr(2, 9)}`,
                    is_new: true
                };
            } else if (member?.id && !member.id.startsWith('temp-')) {
                // Real update
                const membershipId = member.membership_id?.trim();
                if (!membershipId) {
                    throw new Error('canonical 소속 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
                }
                const originalDepartmentId = member.department_id || null;
                const targetDepartmentId = dataToSave.department_id || originalDepartmentId;
                const originalGroupId = member.group_id ?? null;
                const targetGroupId = dataToSave.group_id ?? null;
                const affiliationChanged = (
                    originalDepartmentId !== targetDepartmentId ||
                    originalGroupId !== targetGroupId
                );

                if (affiliationChanged && !effectiveWeekDate) {
                    throw new Error('소속 이동에는 적용 주차가 필요합니다.');
                }
                if (
                    affiliationChanged &&
                    !targetGroupId &&
                    originalDepartmentId !== targetDepartmentId
                ) {
                    throw new Error('다른 부서의 미편성 이동은 조를 선택해 주세요.');
                }

                // Save editable person/department details against the source
                // membership first. Group or department changes are applied
                // separately by the canonical period-splitting RPC below.
                const data = await upsertMemberPersonMembership(supabase, {
                    ...dataToSave,
                    id: null,
                    membership_id: membershipId,
                    legacy_member_directory_id: member.legacy_member_directory_id || null,
                    group_id: affiliationChanged ? originalGroupId : targetGroupId,
                    person_id: member.person_id || null,
                    church_id: churchId,
                    department_id: affiliationChanged ? originalDepartmentId : targetDepartmentId,
                    // The source row keeps its current group while details
                    // are saved; the move RPC handles any unassignment.
                    unassign_group: affiliationChanged ? false : dataToSave.unassign_group,
                    // This form does not change lifecycle state. In
                    // particular, an ended row must not be interpreted as an
                    // inactive-to-active transition.
                    is_active: null,
                    // This form is hydrated from the canonical detail row,
                    // so both nullable sections can be written safely.
                    update_person_basics: true,
                    // A cross-department move must not copy the source
                    // department's private detail snapshot into the target.
                    // The target pdd row is preserved or created empty by the
                    // move RPC; same-department edits can update it normally.
                    update_department_details: !affiliationChanged || originalDepartmentId === targetDepartmentId,
                });

                if (affiliationChanged) {
                    const moved = await movePersonMembershipToGroup(supabase, {
                        membershipId: data.membership_id,
                        targetGroupId,
                        targetDepartmentId,
                        effectiveWeekDate: effectiveWeekDate as string,
                    });
                    result = {
                        ...data,
                        ...moved,
                        id: moved.membership_id,
                        membership_id: moved.membership_id,
                        department_id: moved.department_id || targetDepartmentId,
                        group_id: moved.group_id,
                        group_name: targetGroupId ? (dataToSave.group_name || null) : null,
                        legacy_member_directory_id: moved.legacy_member_directory_id,
                    };
                } else {
                    result = data;
                }
            } else {
                const duplicate = await checkDirectoryDuplicate(supabase, {
                    churchId,
                    departmentId: dataToSave.department_id || '',
                    personId: dataToSave.person_id,
                    name: dataToSave.full_name || '',
                    phone: dataToSave.phone,
                });
                if (duplicate.decision === 'block') {
                    await dialog.alert(`이미 이 부서 명부에 등록된 성도입니다${duplicate.groupName ? ` (${duplicate.groupName})` : ''}. 다른 조 편성은 조편성 관리 화면에서 이동/복사해 주세요.`);
                    return;
                }
                if (duplicate.decision === 'confirm' && !(await dialog.confirm(
                    '같은 이름과 연락처의 성도가 있습니다. 기존 성도라면 취소 후 목록에서 선택해 주세요. 다른 사람으로 새로 등록하시겠습니까?'
                ))) return;

                // Insert for new member
                const data = await upsertMemberPersonMembership(supabase, {
                    ...dataToSave,
                    membership_id: null,
                    update_person_basics: true,
                    update_department_details: true,
                });
                result = data;
            }

            await onSuccess(result as MemberProfile);
            onClose();
        } catch (err) {
            const error = err as { message: string };
            console.error(error);
            await dialog.alert('오류가 발생했습니다: ' + (error.message || '알 수 없는 오류'));
        } finally {
            setLoading(false);
        }
    };

    return (
        <Modal
            isOpen={isOpen}
            onClose={onClose}
            title={member ? "성도 정보 수정" : "성도 추가"}
            subtitle={member ? "Edit Member Information" : "New Member"}
            maxWidth="2xl"
        >
            <form onSubmit={handleSubmit} className="space-y-6">
                <div className="grid grid-cols-2 gap-6">
                    <div className="space-y-2">
                        <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">이름</label>
                        <div className="relative">
                            <input
                                type="text"
                                required
                                value={formData.full_name}
                                onChange={async (e) => {
                                    const val = e.target.value;
                                    setFormData({ ...formData, full_name: val });
                                    if (!member && val.length >= 2) {
                                        const { data } = await supabase
                                            .from('person_department_directory_read')
                                            .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
                                            .eq('church_id', churchId)
                                            .in('membership_state', ['current', 'scheduled'])
                                            .ilike('full_name', `%${val}%`)
                                            .order('starts_at', { ascending: false })
                                            .order('full_name')
                                            .limit(20);
                                        const seen = new Set<string>();
                                        const dedupedSuggestions = (data || [])
                                            .map(row => mapCanonicalDirectoryRow(row, {
                                                routeIdentity: routeIdentityForCanonicalRow(row),
                                            }))
                                            .filter(candidate => {
                                            const identityKey = directorySuggestionKey({
                                                id: candidate.id || '',
                                                person_id: candidate.person_id,
                                            });
                                            if (seen.has(identityKey)) return false;
                                            seen.add(identityKey);
                                            return true;
                                            })
                                            .slice(0, 5) as MemberProfile[];

                                        setNameSuggestions(dedupedSuggestions);
                                    } else {
                                        setNameSuggestions([]);
                                    }
                                }}
                                className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                            />
                            {nameSuggestions.length > 0 && (
                                <div className="absolute top-full left-0 right-0 mt-2 bg-white dark:bg-slate-950 border border-slate-200 dark:border-slate-800 rounded-2xl shadow-2xl z-[100] overflow-hidden animate-in fade-in slide-in-from-top-1">
                                    <div className="p-2 border-b border-slate-100 dark:border-slate-800">
                                        <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest pl-2">기존 성도 정보 불러오기</p>
                                    </div>
                                    {nameSuggestions.map((m, idx) => (
                                        <button
                                            key={idx}
                                            type="button"
                                            onClick={() => {
                                                const sameDepartment = m.department_id === formData.department_id;
                                                setFormData({
                                                    ...formData,
                                                    full_name: m.full_name,
                                                    phone: m.phone || '',
                                                    // Family notes belong to the
                                                    // target department. Do not
                                                    // copy another department's
                                                    // private detail snapshot.
                                                    spouse_name: sameDepartment && isCoupleProfileMode ? (m.spouse_name || '') : '',
                                                    children_info: sameDepartment && isCoupleProfileMode ? (m.children_info || '') : '',
                                                    birth_date: m.birth_date || '',
                                                    wedding_anniversary: isCoupleProfileMode ? (m.wedding_anniversary || '') : '',
                                                    notes: sameDepartment ? (m.notes || '') : '',
                                                    family_name: sameDepartment ? (m.family_name || null) : null,
                                                    person_id: m.person_id,
                                                    is_linked: m.is_linked
                                                });
                                                setNameSuggestions([]);
                                            }}
                                            className="w-full flex items-center justify-between px-4 py-3 hover:bg-groo-50 dark:hover:bg-groo-500/10 text-left transition-colors group"
                                        >
                                            <div className="flex flex-col">
                                                <span className="text-xs font-black text-slate-900 dark:text-white">{m.full_name}</span>
                                                <span className="text-[10px] text-slate-400 font-bold">{m.phone || '연락처 없음'}</span>
                                            </div>
                                            <div className="px-2 py-1 bg-slate-100 dark:bg-slate-800 group-hover:bg-groo-600 group-hover:text-white rounded-lg text-[9px] font-black uppercase tracking-tight transition-colors">
                                                선택
                                            </div>
                                        </button>
                                    ))}
                                </div>
                            )}
                        </div>
                    </div>
                    <div className="space-y-2">
                        <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">연락처</label>
                        <input
                            type="text"
                            required
                            value={formData.phone || ''}
                            onChange={e => setFormData({ ...formData, phone: e.target.value })}
                            className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                        />
                    </div>
                </div>

                <div className="grid grid-cols-2 gap-6">
                    <div className="space-y-2">
                        <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">부서</label>
                        <select
                            required
                            value={formData.department_id || ''}
                            onChange={e => {
                                const nextProfileMode = departments.find(d => d.id === e.target.value)?.profile_mode || 'individual';
                                setFormData({
                                    ...formData,
                                    department_id: e.target.value,
                                    group_name: '',
                                    group_id: undefined,
                                    unassign_group: true,
                                    spouse_name: nextProfileMode === 'couple' ? formData.spouse_name : '',
                                    children_info: nextProfileMode === 'couple' ? formData.children_info : '',
                                    wedding_anniversary: nextProfileMode === 'couple' ? formData.wedding_anniversary : ''
                                });
                            }}
                            className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                        >
                            <option value="">부서 선택</option>
                            {departments.map(d => <option key={d.id} value={d.id}>{d.name}</option>)}
                        </select>
                    </div>
                    <div className="space-y-2">
                        <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">조 선택</label>
                        <select
                            value={formData.group_id || ''}
                            onChange={e => {
                                const selectedGroup = availableGroups.find(group => group.id === e.target.value);
                                setFormData({
                                    ...formData,
                                    group_name: selectedGroup?.name || '',
                                    group_id: selectedGroup?.id || null,
                                    unassign_group: selectedGroup?.id ? false : true,
                                });
                            }}
                            className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                        >
                            <option value="">조 선택 (없음)</option>
                            {availableGroups.map(g => (
                                <option key={g.id || g.name} value={g.id || ''}>{g.name}</option>
                            ))}
                        </select>
                    </div>
                </div>

                {isCoupleProfileMode && (
                    <div className="grid grid-cols-2 gap-6">
                        <div className="space-y-2">
                            <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">배우자</label>
                            <input
                                type="text"
                                value={formData.spouse_name || ''}
                                onChange={e => setFormData({ ...formData, spouse_name: e.target.value })}
                                className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                            />
                        </div>
                        <div className="space-y-2">
                            <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">자녀 정보</label>
                            <input
                                type="text"
                                value={formData.children_info || ''}
                                onChange={e => setFormData({ ...formData, children_info: e.target.value })}
                                className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                            />
                        </div>
                    </div>
                )}

                <div className="grid grid-cols-2 gap-6">
                    <div className="space-y-2">
                        <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">생년월일</label>
                        <input
                            type="date"
                            value={formData.birth_date || ''}
                            onChange={e => setFormData({ ...formData, birth_date: e.target.value })}
                            className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                        />
                    </div>
                    {isCoupleProfileMode && (
                        <div className="space-y-2">
                            <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">결혼기념일</label>
                            <input
                                type="date"
                                value={formData.wedding_anniversary || ''}
                                onChange={e => setFormData({ ...formData, wedding_anniversary: e.target.value })}
                                className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                            />
                        </div>
                    )}
                </div>

                <div className="space-y-2">
                    <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">직분/역할</label>
                    <select
                        value={formData.role_in_group}
                        onChange={e => setFormData({ ...formData, role_in_group: e.target.value })}
                        className="w-full px-5 py-3.5 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-2xl focus:outline-none focus:border-teal-500 font-bold"
                    >
                        <option value="member">조원</option>
                        <option value="leader">조장</option>
                    </select>
                </div>

                <div className="space-y-2">
                    <label className="text-[10px] font-black text-slate-400 uppercase tracking-widest ml-1">기타 사항 (메모)</label>
                    <RichTextEditor
                        content={formData.notes || ''}
                        onChange={val => setFormData({ ...formData, notes: val })}
                        placeholder="특이사항이나 메모를 입력하세요..."
                    />
                </div>

                <div className="flex gap-4 pt-4 shrink-0">
                    <button type="button" onClick={onClose} className="flex-1 py-4 bg-slate-100 dark:bg-slate-900 text-slate-500 font-black rounded-3xl hover:bg-slate-200 transition-all">취소</button>
                    <button data-groo-variant="brandSolid" type="submit" disabled={loading} className="flex-1 py-4 text-white font-black rounded-3xl transition-all shadow-xl shadow-orange-900/10 disabled:opacity-50">
                        {loading ? '처리 중...' : (member ? '수정하기' : '추가하기')}
                    </button>
                </div>
            </form>
        </Modal>
    );
};
