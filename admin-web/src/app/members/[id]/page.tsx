'use client';

import { fetchPersonPrayerHistory } from '@/lib/personPrayerHistory';
import { isMembershipCurrent } from '@/lib/currentMembership';
import {
    mapCanonicalDirectoryRow,
    mapCanonicalMembershipRow,
    PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT,
    routeIdentityForCanonicalRow,
    selectCanonicalDirectoryRow,
    selectCanonicalMembershipRow,
    type CanonicalDirectoryRow,
    type DirectoryRouteIdentity,
} from '@/lib/personDepartmentDirectoryDetail';

/* eslint-disable @typescript-eslint/no-explicit-any */

import { displayBrandColor } from '@/lib/brandColors';
import { useEffect, useState, use, Suspense } from 'react';
import { useRouter, useSearchParams } from 'next/navigation';
import { supabase } from '@/lib/supabase';
import {
    ArrowLeft,
    Phone,
    Users,
    Layers,
    Calendar,
    Heart,
    StickyNote,
    History,
    Save,
    Loader2,
    CheckCircle2,
    MessageSquare,
    Sparkles,
    ChevronRight,
    UserCheck,
    Archive
} from 'lucide-react';
import RichTextEditor from '@/components/RichTextEditor';
import PersonChurchTransferDialog from '@/components/PersonChurchTransferDialog';
import { dialog } from '@/components/DialogProvider';
import {
    setPersonDepartmentActiveStatus,
    upsertMemberPersonMembership,
} from '@/lib/memberWriteRpc';
import { clsx, type ClassValue } from 'clsx';
import { twMerge } from 'tailwind-merge';

function cn(...inputs: ClassValue[]) {
    return twMerge(clsx(inputs));
}

const formatMembershipRole = (role?: string | null) => {
    if (role === 'leader') return '조장';
    if (role === 'admin') return '관리자';
    return '조원';
};

const formatMembershipStatus = (status?: string | null) => {
    if (status === 'active') return '현재 활동';
    if (status === 'inactive') return '비활성';
    if (status === 'ended') return '종료';
    return status || '이력';
};

const formatShortDate = (value?: string | null) => {
    if (!value) return null;
    return value.slice(0, 10).replaceAll('-', '. ');
};

const getDateValue = (value?: string | null) => {
    if (!value) return null;
    const time = new Date(value).getTime();
    return Number.isFinite(time) ? time : null;
};

const isAfterDate = (left?: string | null, right?: string | null) => {
    const leftValue = getDateValue(left);
    const rightValue = getDateValue(right);
    if (leftValue === null || rightValue === null) return false;
    return leftValue > rightValue;
};

const maxDateText = (...values: Array<string | null | undefined>) => {
    const validValues = values
        .filter((value): value is string => Boolean(value))
        .sort((left, right) => (getDateValue(right) ?? 0) - (getDateValue(left) ?? 0));

    return validValues[0] || null;
};

const minDateText = (...values: Array<string | null | undefined>) => {
    const validValues = values
        .filter((value): value is string => Boolean(value))
        .sort((left, right) => (getDateValue(left) ?? 0) - (getDateValue(right) ?? 0));

    return validValues[0] || null;
};

const clampMembershipToGroupPeriod = (membership: any) => {
    const startsAt = maxDateText(membership.starts_at, membership.groups?.active_from);
    const endsAt = minDateText(membership.ends_at, membership.groups?.ended_at);

    if (startsAt && endsAt && isAfterDate(startsAt, endsAt)) {
        return null;
    }

    return {
        ...membership,
        starts_at: startsAt || membership.starts_at,
        ends_at: endsAt || membership.ends_at,
    };
};

const isMembershipActiveToday = (membership: any) => isMembershipCurrent(membership);

const getMembershipHistoryKey = (membership: any) => [
    membership.departments?.name || '부서 없음',
    membership.groups?.name || '조 미배정',
    membership.role || 'member',
    membership.status || 'history',
].join('|');

const rangesOverlapOrTouch = (left: any, right: any) => {
    const dayMs = 24 * 60 * 60 * 1000;
    const leftStart = getDateValue(left.starts_at) ?? 0;
    const rightStart = getDateValue(right.starts_at) ?? 0;
    const leftEnd = getDateValue(left.ends_at) ?? leftStart;
    const rightEnd = getDateValue(right.ends_at) ?? rightStart;

    return rightStart <= leftEnd + dayMs && rightEnd + dayMs >= leftStart;
};

const consolidateHistoricalMemberships = (memberships: any[]) => {
    const sorted = memberships
        .map(clampMembershipToGroupPeriod)
        .filter((membership): membership is any => Boolean(membership))
        .sort((left, right) => {
            const leftStart = getDateValue(left.starts_at) ?? 0;
            const rightStart = getDateValue(right.starts_at) ?? 0;
            if (leftStart !== rightStart) return leftStart - rightStart;
            return String(left.id || '').localeCompare(String(right.id || ''));
        });

    const consolidated: any[] = [];

    sorted.forEach((membership) => {
        const key = getMembershipHistoryKey(membership);
        const existing = consolidated.find((item) => (
            item.__historyKey === key && rangesOverlapOrTouch(item, membership)
        ));

        if (!existing) {
            consolidated.push({ ...membership, __historyKey: key });
            return;
        }

        const existingStart = getDateValue(existing.starts_at);
        const incomingStart = getDateValue(membership.starts_at);
        const existingEnd = getDateValue(existing.ends_at);
        const incomingEnd = getDateValue(membership.ends_at);

        if (incomingStart !== null && (existingStart === null || incomingStart < existingStart)) {
            existing.starts_at = membership.starts_at;
        }

        if (incomingEnd !== null && (existingEnd === null || incomingEnd > existingEnd)) {
            existing.ends_at = membership.ends_at;
        }
    });

    return consolidated
        .sort((left, right) => {
            const leftStart = getDateValue(left.starts_at) ?? 0;
            const rightStart = getDateValue(right.starts_at) ?? 0;
            return rightStart - leftStart;
        });
};

const mergeSavedMember = (currentMember: any, savedMember: any) => ({
    ...currentMember,
    ...savedMember,
    // Keep the URL/list compatibility key for either explicit route while
    // retaining the canonical membership_id returned by the writer.
    ...(currentMember?.route_identity
        ? {
            id: currentMember.id,
            membership_id: savedMember.membership_id || currentMember.membership_id || (
                currentMember.route_identity === 'membership' ? currentMember.id : null
            ),
            route_identity: currentMember.route_identity,
            legacy_member_directory_id: currentMember.legacy_member_directory_id || null,
        }
        : {}),
});

type MemberDetailPageProps = { params: Promise<{ id: string }> };

export default function MemberDetailPage(props: MemberDetailPageProps) {
    return (
        <Suspense fallback={
            <div className="min-h-[60vh] flex flex-col items-center justify-center gap-6">
                <Loader2 className="w-12 h-12 text-groo-600 animate-spin" />
                <p className="text-slate-400 font-black uppercase tracking-widest text-xs">성도 정보 불러오는 중...</p>
            </div>
        }>
            <MemberDetailPageContent {...props} />
        </Suspense>
    );
}

function MemberDetailPageContent({ params }: MemberDetailPageProps) {
    const { id } = use(params);
    const searchParams = useSearchParams();
    const routeIdentityParam = searchParams.get('identity');
    const routeIdentity: DirectoryRouteIdentity | null = routeIdentityParam === null || routeIdentityParam === 'legacy'
        ? 'legacy'
        : routeIdentityParam === 'membership' ? 'membership' : null;
    const [loading, setLoading] = useState(true);
    const [isMaster, setIsMaster] = useState(false);
    const [showTransfer, setShowTransfer] = useState(false);
    const [member, setMember] = useState<any>(null);
    const [profile, setProfile] = useState<any>(null);
    const [prayers, setPrayers] = useState<any[]>([]);
    const [isEditingNote, setIsEditingNote] = useState(false);
    const [isEditingProfile, setIsEditingProfile] = useState(false);
    const [isEditingFamily, setIsEditingFamily] = useState(false);
    const [note, setNote] = useState('');
    const [isSaving, setIsSaving] = useState(false);
    const [editingMember, setEditingMember] = useState<any>(null);
    const [isPrayersLoading, setIsPrayersLoading] = useState(false);
    const [hasMorePrayers, setHasMorePrayers] = useState(true);
    const [page, setPage] = useState(0);
    const PAGE_SIZE = 10;
    const [phase2Data, setPhase2Data] = useState<any>(null);
    const [phase2Error, setPhase2Error] = useState<string | null>(null);

    const router = useRouter();

    useEffect(() => {
        const fetchMemberData = async () => {
            setLoading(true);
            try {
                const { data: { session } } = await supabase.auth.getSession();
                if (!session) {
                    router.push('/login');
                    return;
                }

                const { data: currentProfile } = await supabase
                    .from('profiles')
                    .select('church_id, is_master, role, admin_status')
                    .eq('id', session.user.id)
                    .single();

                const isAuthorized = currentProfile && (currentProfile.is_master || (currentProfile.role === 'admin' && currentProfile.admin_status === 'approved'));
                if (!isAuthorized) {
                    router.push('/login?error=unauthorized');
                    return;
                }

                setIsMaster(Boolean(currentProfile.is_master));

                // The identity query parameter is explicit. A legacy URL
                // remains unchanged; membership routes must opt into the
                // canonical key and are never guessed from the value shape.
                if (!routeIdentity) {
                    setMember(null);
                    setPhase2Data(null);
                    setPhase2Error(null);
                    return;
                }
                const { data: canonicalRows, error: memberError } = await supabase
                    .from('person_department_directory_read')
                    .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
                    .eq(routeIdentity === 'membership' ? 'membership_id' : 'legacy_member_directory_id', id);

                if (memberError) throw memberError;
                const selectedCanonical = routeIdentity === 'membership'
                    ? selectCanonicalMembershipRow(canonicalRows || [], id)
                    : selectCanonicalDirectoryRow(canonicalRows || [], id);
                if (!selectedCanonical) {
                    setMember(null);
                    setPhase2Data(null);
                    setPhase2Error(null);
                    return;
                }

                const memberData = mapCanonicalDirectoryRow(selectedCanonical, { routeIdentity });

                // Restrict Church Admin to their own church.
                if (!currentProfile.is_master && memberData.church_id !== currentProfile.church_id) {
                    console.error('Redirecting due to church_id mismatch:', {
                        memberChurchId: memberData.church_id,
                        adminChurchId: currentProfile.church_id
                    });
                    router.push('/members');
                    return;
                }

                const personId = memberData.person_id;
                const { data: canonicalAffiliations, error: affiliationError } = personId
                    ? await supabase
                        .from('person_department_directory_read')
                        .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
                        .eq('church_id', memberData.church_id)
                        .eq('person_id', personId)
                        .order('starts_at', { ascending: false })
                    : { data: [selectedCanonical], error: null };
                if (affiliationError) console.error('Error fetching affiliations:', affiliationError);
                const affiliationRows = (canonicalAffiliations || [selectedCanonical]) as CanonicalDirectoryRow[];

                const allAffiliations = affiliationRows
                    .map(row => mapCanonicalDirectoryRow(row, {
                        routeIdentity: routeIdentityForCanonicalRow(row),
                    }));
                // Department details are scoped to the selected department;
                // never borrow family notes from another department history.
                const sameDepartmentAffiliations = allAffiliations.filter(affiliation =>
                    affiliation.department_id === memberData.department_id
                );
                const familySource = sameDepartmentAffiliations.find(row => row.spouse_name || row.children_info || row.wedding_anniversary);
                memberData.spouse_name = memberData.spouse_name || familySource?.spouse_name || null;
                memberData.children_info = memberData.children_info || familySource?.children_info || null;
                memberData.wedding_anniversary = memberData.wedding_anniversary || familySource?.wedding_anniversary || null;

                setPhase2Data(null);
                setPhase2Error(null);
                try {
                    if (personId) {
                        const phase2Memberships = affiliationRows
                            .map(row => mapCanonicalMembershipRow(row));
                        const phase2MemberProfiles = affiliationRows
                            .map(row => ({
                                membership_id: row.membership_id,
                                member_directory_id: row.legacy_member_directory_id,
                                profile_id: row.profile_id,
                            }));
                        setPhase2Data({
                            person: {
                                id: personId,
                                display_name: memberData.display_name,
                                normalized_phone: memberData.normalized_phone,
                                primary_profile_id: memberData.profile_id,
                                updated_at: memberData.updated_at,
                            },
                            memberProfiles: phase2MemberProfiles,
                            memberships: phase2Memberships,
                        });
                    } else {
                        setPhase2Error('성도에 연결된 사람 정보를 찾지 못했습니다.');
                    }
                } catch (phase2Err: any) {
                    console.warn('Phase 2 read-only panel unavailable:', phase2Err);
                    setPhase2Error(phase2Err?.message || 'Phase 2 데이터를 불러오지 못했습니다.');
                }

                // Attach canonical affiliations to the existing display shape.
                (memberData as any)._affiliations = allAffiliations;

                setMember(memberData);
                setNote(memberData.notes || '');

                if (memberData.profile_id) {
                    const { data } = await supabase
                        .from('profiles')
                        .select('*')
                        .eq('id', memberData.profile_id)
                        .eq('church_id', memberData.church_id)
                        .maybeSingle();
                    if (data) setProfile(data);
                } else if (memberData.phone) {
                    // Suggestions are not identity proof and never link automatically.
                    const { data: candidates, error: candidateError } = await supabase
                        .from('profiles').select('id,full_name,phone,email,person_id')
                        .eq('church_id', memberData.church_id).eq('full_name', memberData.full_name);
                    if (candidateError) throw candidateError;
                    const phone = String(memberData.phone).replace(/\D/g, '');
                    const matches = (candidates || []).filter(candidate => String(candidate.phone || '').replace(/\D/g, '') === phone);
                    setProfile(matches.length === 1 ? matches[0] : null);
                } else {
                    setProfile(null);
                }

                setPage(0);
                setPrayers([]);
                setHasMorePrayers(true);

            } catch (err) {
                console.error('Error fetching member details:', err);
            } finally {
                setLoading(false);
            }
        };

        fetchMemberData();
    }, [id, routeIdentity, router]);

    useEffect(() => {
        if (!member?.id || !member.church_id) return;

        const fetchPrayers = async () => {
            setIsPrayersLoading(true);
            try {
                const newPrayers = await fetchPersonPrayerHistory(
                    supabase, member, page, PAGE_SIZE,
                );

                setPrayers(prev => {
                    const combined = [...prev, ...newPrayers];
                    const unique = Array.from(new Map(combined.map(p => [p.id, p])).values());

                    // Sort by first_published_at (most accurate for timeline)
                    unique.sort((a, b) => {
                        const dateA = a.first_published_at || a.weeks?.week_date || a.updated_at || '0';
                        const dateB = b.first_published_at || b.weeks?.week_date || b.updated_at || '0';
                        return dateB.localeCompare(dateA);
                    });
                    return unique;
                });

                if (newPrayers.length === 0) {
                    setHasMorePrayers(false);
                }
            } catch (err) {
                console.error('Error fetching prayers:', err);
            } finally {
                setIsPrayersLoading(false);
            }
        };

        fetchPrayers();
    }, [page, member?.id, member?.person_id, member?.church_id]);

    const handleSaveDetail = async (field: string, value: any) => {
        setIsSaving(true);
        try {
            const membershipId = member.membership_id || (
                routeIdentity === 'membership' ? id : null
            );
            if (!membershipId) {
                throw new Error('canonical 소속 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
            }

            const isPersonBasicField = new Set([
                'full_name', 'phone', 'birth_date', 'wedding_anniversary', 'avatar_url',
            ]).has(field);
            const updatedMember = await upsertMemberPersonMembership(supabase, {
                ...member,
                id: null,
                membership_id: membershipId,
                legacy_member_directory_id: member.legacy_member_directory_id || null,
                ...(member.group_id !== undefined ? { group_id: member.group_id } : {}),
                person_id: member.person_id || null,
                church_id: member.church_id || null,
                department_id: member.department_id || null,
                is_active: null,
                [field]: value,
                // The detail page starts from the full canonical snapshot;
                // only the edited nullable section is opted into.
                update_person_basics: isPersonBasicField,
                update_department_details: !isPersonBasicField,
            });
            setMember(mergeSavedMember(member, updatedMember));
        } catch (err: any) {
            console.error('Error saving detail:', err);
            await dialog.alert('정보 저장 중 오류가 발생했습니다: ' + (err.message || '알 수 없는 오류'));
        } finally {
            setIsSaving(false);
        }
    };

    const handleLinkAccount = async () => {
        if (!member || !profile) return;
        const personId = member.person_id || null;
        if (!personId) {
            await dialog.alert('성도 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
            return;
        }
        if (!(await dialog.confirm(`${profile.full_name} (${profile.email || '이메일 미등록'}) 계정을 이 성도와 연결할까요? 기존 계정에 별도 인물 이력이 있으면 자동으로 합치지 않습니다.`))) return;
        setIsSaving(true);
        try {
            const { error } = await supabase.rpc('link_person_account', {
                p_person_id: personId,
                p_profile_id: profile.id,
            });
            if (error) throw error;
            setMember({ ...member, profile_id: profile.id, is_linked: true });
            await dialog.alert('계정 연동이 성공적으로 완료되었습니다.');
        } catch (err: any) {
            console.error('Error linking account:', err);
            await dialog.alert('계정 연동 중 오류가 발생했습니다: ' + (err.message || '알 수 없는 오류'));
        } finally {
            setIsSaving(false);
        }
    };

    const handleUpdateMember = async (section: 'profile' | 'family') => {
        setIsSaving(true);
        try {
            const membershipId = member.membership_id || (
                routeIdentity === 'membership' ? id : null
            );
            if (!membershipId) {
                throw new Error('canonical 소속 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
            }
            const updateData: any = {};
            if (section === 'profile') {
                updateData.full_name = editingMember.full_name;
                updateData.phone = editingMember.phone;
                updateData.birth_date = editingMember.birth_date;
                updateData.wedding_anniversary = editingMember.wedding_anniversary;
            } else if (section === 'family') {
                updateData.spouse_name = editingMember.spouse_name;
                updateData.children_info = editingMember.children_info;
            }

            const updatedMember = await upsertMemberPersonMembership(supabase, {
                ...member,
                ...editingMember,
                ...updateData,
                id: null,
                membership_id: membershipId,
                legacy_member_directory_id: member.legacy_member_directory_id || null,
                ...(member.group_id !== undefined ? { group_id: member.group_id } : {}),
                person_id: member.person_id || null,
                church_id: member.church_id || null,
                department_id: member.department_id || null,
                is_active: null,
                update_person_basics: section === 'profile',
                update_department_details: section === 'family',
            });
            setMember(mergeSavedMember(member, updatedMember));
            if (section === 'profile') setIsEditingProfile(false);
            if (section === 'family') setIsEditingFamily(false);
            await dialog.alert('정보가 수정되었습니다.');
        } catch (err: any) {
            console.error(err);
            await dialog.alert('수정 중 오류가 발생했습니다: ' + (err.message || '알 수 없는 오류'));
        } finally {
            setIsSaving(false);
        }
    };

    const handleToggleActive = async () => {
        if (!routeIdentity) {
            await dialog.alert('잘못된 명부 식별 방식입니다.');
            return;
        }
        const newStatus = member.is_active === false;
        if (!(await dialog.confirm(`이 성도의 현재 소속을 ${newStatus ? '활성화' : '비활성화'} 하시겠습니까?`, { destructive: !newStatus }))) return;

        setIsSaving(true);
        try {
            const personId = member.person_id || phase2Data?.person?.id;
            if (!personId || !member.church_id || !member.department_id) {
                throw new Error('성도의 소속 정보를 확인할 수 없습니다. 화면을 새로고침해 주세요.');
            }
            await setPersonDepartmentActiveStatus(supabase, {
                personId,
                churchId: member.church_id,
                departmentId: member.department_id,
                isActive: newStatus,
            });

            const { data: refreshedRows, error: refreshError } = await supabase
                .from('person_department_directory_read')
                .select(PERSON_DEPARTMENT_DIRECTORY_DETAIL_SELECT)
                .eq(routeIdentity === 'membership' ? 'membership_id' : 'legacy_member_directory_id', id)
                .eq('church_id', member.church_id);
            if (refreshError) throw refreshError;

            const refreshedCanonical = routeIdentity === 'membership'
                ? selectCanonicalMembershipRow(refreshedRows || [], id)
                : selectCanonicalDirectoryRow(refreshedRows || [], id);
            if (!refreshedCanonical) throw new Error('현재 소속 정보를 찾을 수 없습니다.');
            const refreshedMember = mapCanonicalDirectoryRow(refreshedCanonical, { routeIdentity });
            (refreshedMember as any)._affiliations = member._affiliations || [refreshedMember];
            setMember(refreshedMember);
            await dialog.alert(`현재 부서 소속이 ${newStatus ? '활성화' : '비활성화'} 되었습니다.`);
            window.location.reload();
        } catch {
            await dialog.alert('오류 발생');
        } finally {
            setIsSaving(false);
        }
    };

    if (loading) {
        return (
            <div className="min-h-[60vh] flex flex-col items-center justify-center gap-6">
                <Loader2 className="w-12 h-12 text-groo-600 animate-spin" />
                <p className="text-slate-400 font-black uppercase tracking-widest text-xs">성도 정보 불러오는 중...</p>
            </div>
        );
    }

    if (!member) {
        return (
            <div className="p-20 text-center space-y-4">
                <p className="text-slate-500 font-bold">성도 정보를 찾을 수 없습니다.</p>
                <button onClick={() => router.back()} className="text-groo-600 font-black flex items-center gap-2 mx-auto">
                    <ArrowLeft className="w-4 h-4" /> 뒤로 가기
                </button>
            </div>
        );
    }

    const phase2Memberships = phase2Data?.memberships || [];
    const phase2ActiveAffiliations = phase2Memberships.filter(isMembershipActiveToday);
    const phase2HistoricalAffiliations = consolidateHistoricalMemberships(
        phase2Memberships.filter((membership: any) => !isMembershipActiveToday(membership))
    );
    const linkedProfileCount = phase2Data?.memberProfiles?.filter((mp: any) => mp.profile_id).length || 0;
    const legacyAffiliations = member._affiliations?.length > 0 ? member._affiliations : [member];
    const usesPhase2Affiliations = Boolean(phase2Data?.person);
    const formatGroupLabel = (groupName?: string | null) => {
        const trimmed = groupName?.trim();
        if (!trimmed) return null;
        return trimmed.includes('조') || trimmed.includes('부') ? trimmed : `${trimmed} 조`;
    };

    return (
        <div className="max-w-5xl mx-auto space-y-8 pb-20">
            {showTransfer && isMaster && member.person_id && <PersonChurchTransferDialog
                personId={member.person_id} name={member.full_name} churchId={member.church_id}
                onClose={() => setShowTransfer(false)}
                onTransferred={membershipId => { setShowTransfer(false); router.push(`/members/${membershipId}?identity=membership`); }}
            />}
            {/* Header / Navigation */}
            <div className="flex items-center justify-between">
                <button
                    onClick={() => router.back()}
                    className="flex items-center gap-2 text-slate-500 hover:text-groo-600 transition-colors font-black text-sm group"
                >
                    <div className="w-10 h-10 rounded-xl bg-slate-100 dark:bg-slate-800 flex items-center justify-center group-hover:bg-groo-50 dark:group-hover:bg-groo-500/10 transition-all">
                        <ArrowLeft className="w-5 h-5" />
                    </div>
                    뒤로 가기
                </button>
                <div className="flex flex-wrap items-center gap-3">
                    {isMaster && member.person_id && <button type="button" aria-haspopup="dialog" aria-expanded={showTransfer}
                        onClick={() => setShowTransfer(true)} className="rounded-xl border border-slate-300 px-4 py-2 text-sm font-semibold dark:border-slate-600">교회 이동</button>}
                    {member.is_active === false ? (
                        <button data-groo-variant="brandSolid"
                            onClick={handleToggleActive}
                            disabled={isSaving}
                            className="px-4 py-2 text-[10px] font-black rounded-2xl transition-all uppercase tracking-widest flex items-center gap-2 shadow-sm"
                        >
                            <CheckCircle2 className="w-3.5 h-3.5" /> 소속 다시 활성화
                        </button>
                    ) : (
                        <button
                            onClick={handleToggleActive}
                            disabled={isSaving}
                            className="px-4 py-2 bg-rose-50 dark:bg-rose-500/10 text-rose-600 dark:text-rose-400 text-[10px] font-black rounded-2xl border border-rose-100 dark:border-rose-500/20 hover:bg-rose-100 transition-all uppercase tracking-widest flex items-center gap-2 shadow-sm"
                        >
                            <Users className="w-3.5 h-3.5" /> 소속 비활성화
                        </button>
                    )}
                    <div className="w-px h-6 bg-slate-200 dark:bg-slate-800 mx-1" />
                    {member.is_linked ? (
                        <span className="px-4 py-2 bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)] text-[10px] font-black rounded-2xl border border-[var(--groo-seed-stroke-positive-weak)] dark:border-[var(--groo-seed-stroke-positive-weak)] uppercase tracking-widest flex items-center gap-2">
                            <CheckCircle2 className="w-4 h-4" /> 연동 완료
                        </span>
                    ) : (
                        <div className="flex items-center gap-3">
                            <span className="px-4 py-2 bg-slate-100 dark:bg-slate-800 text-slate-400 text-[10px] font-black rounded-2xl border border-slate-200 dark:border-slate-700 uppercase tracking-widest">
                                앱 미사용
                            </span>
                            {profile && (
                                <button data-groo-variant="brandSolid"
                                    onClick={handleLinkAccount}
                                    disabled={isSaving}
                                    className="px-4 py-2 text-[10px] font-black rounded-2xl transition-all uppercase tracking-widest flex items-center gap-2 shadow-sm"
                                >
                                    {isSaving ? <Loader2 className="w-3 h-3 animate-spin" /> : <Save className="w-3.5 h-3.5" />}
                                    계정 연결 확인
                                </button>
                            )}
                        </div>
                    )}
                </div>
            </div>

            <div className="grid grid-cols-1 lg:grid-cols-3 gap-8">
                {/* Left Column: Profile Card */}
                <div className="lg:col-span-1 space-y-6">
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 shadow-xl overflow-hidden group/profile">
                        <div className="p-10 flex flex-col items-center text-center space-y-6">
                            <div className="w-24 h-24 rounded-2xl border border-[var(--groo-seed-stroke-brand-weak)] bg-[var(--groo-seed-bg-brand-weak)] dark:bg-[var(--groo-seed-bg-brand-weak)] flex items-center justify-center text-[var(--groo-seed-fg-brand-contrast)] text-4xl font-black shadow-sm">
                                {member.full_name?.[0]}
                            </div>
                            <div className="w-full relative">
                                {!isEditingProfile ? (
                                    <>
                                        <h1 className="text-3xl font-black text-slate-900 dark:text-white tracking-tighter">{member.full_name}</h1>
                                        <p className="text-[var(--groo-seed-fg-brand-contrast)] dark:text-[var(--groo-seed-fg-brand-contrast)] font-black text-xs uppercase tracking-widest mt-2">성도상세 프로필</p>
                                        <button
                                            onClick={() => {
                                                setEditingMember({ ...member });
                                                setIsEditingProfile(true);
                                            }}
                                            className="absolute -top-2 -right-2 px-3 py-1 bg-slate-50 dark:bg-slate-800 text-[10px] font-black text-slate-400 rounded-lg opacity-0 group-hover/profile:opacity-100 transition-all hover:text-groo-600 cursor-pointer"
                                        >
                                            수정
                                        </button>
                                    </>
                                ) : (
                                    <div className="space-y-3">
                                        <input
                                            type="text"
                                            value={editingMember?.full_name || ''}
                                            onChange={e => setEditingMember({ ...editingMember, full_name: e.target.value })}
                                            className="w-full bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-xl px-4 py-2 font-black text-center text-xl focus:outline-none focus:ring-2 focus:ring-[var(--groo-seed-stroke-brand-weak)]"
                                            placeholder="성함"
                                        />
                                        <div className="flex gap-2">
                                            <button onClick={() => setIsEditingProfile(false)} className="flex-1 py-2 text-[10px] font-black text-slate-400 hover:bg-slate-100 rounded-lg cursor-pointer"
                                            >취소</button>
                                            <button data-groo-variant="brandSolid" onClick={() => handleUpdateMember('profile')} className="flex-1 py-2 text-[10px] font-black rounded-lg cursor-pointer"
                                            >저장</button>
                                        </div>
                                    </div>
                                )}
                            </div>

                            <div className="w-full pt-8 space-y-4 border-t border-slate-100 dark:border-slate-800/60">
                                <div className="flex items-center justify-between">
                                    <div className="flex items-center gap-3 text-slate-400">
                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800/40 flex items-center justify-center">
                                            <Phone className="w-4 h-4" />
                                        </div>
                                        <span className="text-[10px] font-black uppercase tracking-widest">연락처</span>
                                    </div>
                                    {isEditingProfile ? (
                                        <input
                                            type="text"
                                            value={editingMember?.phone || ''}
                                            onChange={e => setEditingMember({ ...editingMember, phone: e.target.value })}
                                            className="w-32 bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-lg px-2 py-1 text-right text-sm font-bold focus:outline-none"
                                        />
                                    ) : (
                                        <span className="text-sm font-bold text-slate-700 dark:text-slate-200">{member.phone || '없음'}</span>
                                    )}
                                </div>
                                <div className="flex items-center justify-between">
                                    <div className="flex items-center gap-3 text-slate-400">
                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800/40 flex items-center justify-center">
                                            <Calendar className="w-4 h-4" />
                                        </div>
                                        <span className="text-[10px] font-black uppercase tracking-widest">생년월일</span>
                                    </div>
                                    {isEditingProfile ? (
                                        <input
                                            type="date"
                                            value={editingMember?.birth_date || ''}
                                            onChange={e => setEditingMember({ ...editingMember, birth_date: e.target.value })}
                                            className="bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-lg px-2 py-1 text-right text-xs font-bold focus:outline-none"
                                        />
                                    ) : (
                                        <span className="text-sm font-bold text-slate-700 dark:text-slate-200">{member.birth_date || '미등록'}</span>
                                    )}
                                </div>
                                <div className="flex items-center justify-between">
                                    <div className="flex items-center gap-3 text-slate-400">
                                        <div className="w-8 h-8 rounded-lg bg-slate-50 dark:bg-slate-800/40 flex items-center justify-center">
                                            <Sparkles className="w-4 h-4" />
                                        </div>
                                        <span className="text-[10px] font-black uppercase tracking-widest">결혼기념일</span>
                                    </div>
                                    {isEditingProfile ? (
                                        <input
                                            type="date"
                                            value={editingMember?.wedding_anniversary || ''}
                                            onChange={e => setEditingMember({ ...editingMember, wedding_anniversary: e.target.value })}
                                            className="bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-lg px-2 py-1 text-right text-xs font-bold focus:outline-none"
                                        />
                                    ) : (
                                        <span className="text-sm font-bold text-slate-700 dark:text-slate-200">{member.wedding_anniversary || '미등록'}</span>
                                    )}
                                </div>
                            </div>
                        </div>
                    </div>

                    {/* Family Info Card */}
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 p-8 space-y-6 shadow-xl shadow-slate-900/[0.03] group/family">
                        <div className="flex items-center justify-between px-2">
                            <h3 className="text-xs font-black text-slate-400 uppercase tracking-[0.2em] flex items-center gap-3">
                                <Heart className="w-4 h-4 text-rose-500" /> 가족 정보
                            </h3>
                            <p className="text-[8px] font-black text-slate-300 uppercase tracking-widest">Family Info</p>
                            {!isEditingFamily ? (
                                <button
                                    onClick={() => {
                                        setEditingMember({ ...member });
                                        setIsEditingFamily(true);
                                    }}
                                    className="px-3 py-1 bg-white dark:bg-slate-800 text-[10px] font-black text-slate-400 rounded-lg opacity-0 group-hover/family:opacity-100 transition-all hover:text-rose-500 cursor-pointer"
                                >
                                    수정
                                </button>
                            ) : (
                                <div className="flex gap-2">
                                    <button onClick={() => setIsEditingFamily(false)} className="px-2 py-1 text-[10px] font-black text-slate-400">취소</button>
                                    <button data-groo-variant="brandSolid" onClick={() => handleUpdateMember('family')} className="px-2 py-1 text-[10px] font-black rounded-lg">저장</button>
                                </div>
                            )}
                        </div>
                        <div className="space-y-4 px-2">
                            <div className="space-y-1">
                                <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest">배우자</p>
                                {isEditingFamily ? (
                                    <input
                                        type="text"
                                        value={editingMember?.spouse_name || ''}
                                        onChange={e => setEditingMember({ ...editingMember, spouse_name: e.target.value })}
                                        className="w-full bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-lg px-2 py-1 text-sm font-bold"
                                    />
                                ) : (
                                    <p className="text-sm font-bold text-slate-700 dark:text-slate-200">{member.spouse_name || '정보 없음'}</p>
                                )}
                            </div>
                            <div className="space-y-1">
                                <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest">자녀</p>
                                {isEditingFamily ? (
                                    <textarea
                                        value={editingMember?.children_info || ''}
                                        onChange={e => setEditingMember({ ...editingMember, children_info: e.target.value })}
                                        rows={2}
                                        className="w-full bg-slate-50 dark:bg-slate-900 border border-slate-200 dark:border-slate-800 rounded-lg px-2 py-1 text-sm font-bold leading-relaxed"
                                    />
                                ) : (
                                    <p className="text-sm font-bold text-slate-700 dark:text-slate-200 leading-relaxed">{member.children_info || '정보 없음'}</p>
                                )}
                            </div>
                        </div>
                    </div>

                    {/* Current Affiliations */}
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 p-8 space-y-6 shadow-xl shadow-slate-900/[0.03]">
                        <div className="flex items-center justify-between px-2">
                            <h3 className="text-xs font-black text-slate-400 uppercase tracking-[0.2em] flex items-center gap-3">
                                <Layers className="w-4 h-4 text-[var(--groo-seed-fg-brand-contrast)]" /> 현재 소속
                            </h3>
                            <p className="text-[8px] font-black text-slate-300 uppercase tracking-widest">Active Affiliations</p>
                        </div>
                        <div className="grid grid-cols-1 gap-2">
                            {usesPhase2Affiliations ? (
                                phase2ActiveAffiliations.length > 0 ? (
                                    phase2ActiveAffiliations.map((membership: any) => (
                                        <div
                                            key={membership.id}
                                            className="relative overflow-hidden p-4 bg-slate-50/70 dark:bg-slate-900/35 rounded-2xl border border-slate-100 dark:border-slate-800/60 group/aff"
                                        >
                                            <div
                                                className="absolute inset-y-0 left-0 w-1.5"
                                                style={{ backgroundColor: displayBrandColor(membership.groups?.color_hex || membership.departments?.color_hex || '#16877A') }}
                                            />
                                            <div className="flex items-start justify-between gap-3">
                                                <div className="flex items-start gap-3 min-w-0">
                                                    <div className="w-9 h-9 rounded-xl bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] flex items-center justify-center shrink-0">
                                                        <UserCheck className="w-4 h-4 text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)]" />
                                                    </div>
                                                    <div className="min-w-0">
                                                        <p className="text-sm font-black text-slate-900 dark:text-white truncate">
                                                            {membership.departments?.name || '부서 없음'}
                                                        </p>
                                                        <p className="text-[11px] font-bold text-slate-500 dark:text-slate-400 mt-1">
                                                            {membership.groups?.name || '조 미배정'}
                                                        </p>
                                                    </div>
                                                </div>
                                                <span className={cn(
                                                    "px-2.5 py-1 rounded-xl text-[10px] font-black shrink-0",
                                                    membership.role === 'leader'
                                                        ? "bg-amber-50 text-amber-600 dark:bg-amber-500/10 dark:text-amber-300"
                                                        : "bg-slate-100 text-slate-500 dark:bg-slate-800 dark:text-slate-300"
                                                )}>
                                                    {formatMembershipRole(membership.role)}
                                                </span>
                                            </div>
                                        </div>
                                    ))
                                ) : (
                                    <div className="p-4 bg-white dark:bg-slate-800/40 rounded-2xl border border-slate-100 dark:border-slate-800/60">
                                        <span className="text-xs font-bold text-slate-500 dark:text-slate-400 text-center block">
                                            현재 활동 중인 소속이 없습니다.
                                        </span>
                                    </div>
                                )
                            ) : legacyAffiliations.length > 0 ? (
                                legacyAffiliations.map((aff: any) => (
                                    <div
                                        key={aff.id}
                                        className="flex items-center justify-between p-3.5 bg-white dark:bg-slate-800/40 rounded-2xl border border-slate-100 dark:border-slate-800/60 group/aff"
                                    >
                                        <div className="flex items-center gap-2">
                                            <div className="w-1.5 h-1.5 rounded-full bg-[var(--groo-seed-bg-positive-solid)]" />
                                            <span className="text-[11px] font-black text-slate-800 dark:text-slate-200 uppercase tracking-tighter">
                                                {aff.departments?.name}
                                            </span>
                                        </div>
                                        <div className="px-2 py-0.5 bg-white dark:bg-slate-900 border border-slate-200 dark:border-slate-700 rounded-lg shadow-sm">
                                            <span className="text-[10px] font-black text-[var(--groo-seed-fg-brand-contrast)] dark:text-[var(--groo-seed-fg-brand-contrast)]">
                                                {formatGroupLabel(aff.group_name) || '조 미배정'}
                                            </span>
                                        </div>
                                    </div>
                                ))
                            ) : (
                                <div className="p-3.5 bg-white dark:bg-slate-800/40 rounded-2xl border border-slate-100 dark:border-slate-800/60">
                                    <span className="text-xs font-bold text-slate-500 dark:text-slate-400 text-center block">
                                        {member.departments?.name} | {member.group_name || '미정'}
                                    </span>
                                </div>
                            )}
                        </div>
                    </div>

                    {/* Person History Summary */}
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 p-8 space-y-6 shadow-xl shadow-slate-900/[0.03]">
                        <div className="flex items-center justify-between px-2">
                            <h3 className="text-xs font-black text-slate-500 dark:text-slate-300 uppercase tracking-[0.2em] flex items-center gap-3">
                                <Archive className="w-4 h-4 text-slate-500" /> 소속 이력
                            </h3>
                            <p className="text-[8px] font-black text-slate-300 uppercase tracking-widest">History</p>
                        </div>

                        {phase2Error ? (
                            <div className="p-4 rounded-2xl bg-amber-50 dark:bg-amber-500/10 border border-amber-100 dark:border-amber-500/20">
                                <p className="text-[11px] font-bold text-amber-700 dark:text-amber-300 leading-relaxed">
                                    소속 이력을 불러오지 못했습니다. 기본 성도 정보는 정상 표시됩니다.
                                </p>
                            </div>
                        ) : phase2Data ? (
                            <div className="space-y-5">
                                <div className="grid grid-cols-2 gap-3">
                                    <div className="p-4 rounded-2xl bg-slate-50 dark:bg-slate-900/50 border border-slate-100 dark:border-slate-800">
                                        <p className="text-[9px] font-black text-slate-400 uppercase tracking-widest">현재 활동</p>
                                        <p className="mt-1 text-2xl font-black text-slate-900 dark:text-white">{phase2ActiveAffiliations.length}개</p>
                                    </div>
                                    <div className="p-4 rounded-2xl bg-slate-50 dark:bg-slate-900/50 border border-slate-100 dark:border-slate-800">
                                        <p className="text-[9px] font-black text-slate-400 uppercase tracking-widest">앱 계정</p>
                                        <p className="mt-1 text-sm font-black text-slate-900 dark:text-white">
                                            {linkedProfileCount > 0 ? '연결됨' : '미연동'}
                                        </p>
                                    </div>
                                </div>

                                {phase2HistoricalAffiliations.length > 0 ? (
                                    <div className={cn(
                                        "space-y-2",
                                        phase2HistoricalAffiliations.length > 3 && "max-h-[360px] overflow-y-auto pr-2"
                                    )}>
                                        {phase2HistoricalAffiliations.map((membership: any) => {
                                            const startDate = formatShortDate(membership.starts_at);
                                            const endDate = formatShortDate(membership.ends_at);

                                            return (
                                                <div key={membership.id} className="p-4 rounded-2xl bg-slate-50/80 dark:bg-slate-900/40 border border-dashed border-slate-200 dark:border-slate-800">
                                                    <div className="flex items-start justify-between gap-3">
                                                        <div className="min-w-0">
                                                            <p className="text-sm font-black text-slate-700 dark:text-slate-200 truncate">
                                                                {membership.departments?.name || '부서 없음'}
                                                            </p>
                                                            <p className="text-[11px] font-bold text-slate-500 dark:text-slate-400 mt-1">
                                                                {membership.groups?.name || '조 미배정'} · {formatMembershipRole(membership.role)}
                                                            </p>
                                                            {(startDate || endDate) && (
                                                                <p className="text-[10px] font-bold text-slate-400 mt-2">
                                                                    {startDate || '시작일 미상'} ~ {endDate || '현재'}
                                                                </p>
                                                            )}
                                                        </div>
                                                        <span className="px-2.5 py-1 rounded-xl bg-white dark:bg-slate-800 border border-slate-200 dark:border-slate-700 text-[10px] font-black text-slate-500 dark:text-slate-300 shrink-0">
                                                            {formatMembershipStatus(membership.status)}
                                                        </span>
                                                    </div>
                                                </div>
                                            );
                                        })}
                                        {phase2HistoricalAffiliations.length > 3 && (
                                            <p className="px-1 pt-1 text-[10px] font-bold text-slate-400">
                                                스크롤해서 나머지 이력을 확인할 수 있습니다.
                                            </p>
                                        )}
                                    </div>
                                ) : (
                                    <div className="p-4 rounded-2xl bg-slate-50 dark:bg-slate-900/50 border border-slate-100 dark:border-slate-800">
                                        <p className="text-xs font-bold text-slate-400 text-center">종료되거나 비활성화된 소속 이력이 없습니다.</p>
                                    </div>
                                )}
                            </div>
                        ) : (
                            <div className="p-4 rounded-2xl bg-slate-50 dark:bg-slate-900/50 border border-slate-100 dark:border-slate-800">
                                <p className="text-xs font-bold text-slate-400">소속 이력을 확인하는 중입니다.</p>
                            </div>
                        )}
                    </div>

                </div>

                {/* Right Column: Detailed Info & Timeline */}
                <div className="lg:col-span-2 space-y-8">
                    {/* Notes Section */}
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 shadow-xl overflow-hidden group/notes">
                        <div className="p-8 border-b border-slate-100 dark:border-slate-800/60 flex items-center justify-between">
                            <div className="flex items-center gap-4">
                                <div className="w-10 h-10 rounded-2xl bg-amber-50 dark:bg-amber-500/10 flex items-center justify-center text-amber-500">
                                    <StickyNote className="w-5 h-5" />
                                </div>
                                <div>
                                    <h2 className="text-xl font-black text-slate-900 dark:text-white tracking-tighter">기타 사항 (메모)</h2>
                                    <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest mt-0.5">메모 및 특이사항</p>
                                </div>
                            </div>
                            {!isEditingNote ? (
                                <button
                                    onClick={() => setIsEditingNote(true)}
                                    className="px-4 py-2 bg-slate-50 dark:bg-slate-800 text-slate-500 dark:text-slate-400 text-xs font-black rounded-xl hover:bg-slate-100 transition-all opacity-0 group-hover/notes:opacity-100"
                                >
                                    수정하기
                                </button>
                            ) : (
                                <div className="flex items-center gap-2">
                                    <button onClick={() => { setNote(member.notes || ''); setIsEditingNote(false); }} className="text-xs font-bold text-slate-400 hover:text-slate-600 transition-colors">취소</button>
                                    <button data-groo-variant="brandSolid"
                                        disabled={isSaving}
                                        onClick={() => handleSaveDetail('notes', note).then(() => setIsEditingNote(false))}
                                        className="px-5 py-2.5 text-xs font-black rounded-xl transition-all flex items-center gap-2 shadow-sm"
                                    >
                                        {isSaving ? <Loader2 className="w-3 h-3 animate-spin" /> : <Save className="w-3.5 h-3.5" />}
                                        저장
                                    </button>
                                </div>
                            )}
                        </div>
                        <div className="p-8">
                            <RichTextEditor
                                content={note}
                                onChange={setNote}
                                editable={isEditingNote}
                                placeholder="아직 기록된 메모가 없습니다. 특이사항이나 심방 내용 등을 기록해 보세요."
                            />
                        </div>
                    </div>

                    {/* Prayer Timeline */}
                    <div className="bg-white dark:bg-[#111827]/60 rounded-3xl border border-slate-200 dark:border-slate-800 shadow-xl overflow-hidden">
                        <div className="p-8 border-b border-slate-100 dark:border-slate-800/60 flex items-center justify-between">
                            <div className="flex items-center gap-4">
                                <div className="w-10 h-10 rounded-2xl bg-groo-50 dark:bg-groo-500/10 flex items-center justify-center text-groo-600">
                                    <History className="w-5 h-5" />
                                </div>
                                <div>
                                    <h2 className="text-xl font-black text-slate-900 dark:text-white tracking-tighter">기도 제목 타임라인</h2>
                                    <p className="text-[10px] font-black text-slate-400 uppercase tracking-widest mt-0.5">기도 제목 히스토리</p>
                                </div>
                            </div>
                            <div className="flex items-center gap-2 px-3 py-1.5 bg-slate-50 dark:bg-slate-800/40 rounded-xl">
                                <span className="text-[10px] font-black text-slate-500 uppercase">{prayers.length}건 기록됨</span>
                            </div>
                        </div>

                        <div className="p-8">
                            {prayers.length === 0 && !isPrayersLoading ? (
                                <div className="py-20 text-center space-y-4">
                                    <div className="w-16 h-16 rounded-3xl bg-slate-100 dark:bg-slate-800 flex items-center justify-center mx-auto text-slate-400">
                                        <MessageSquare className="w-8 h-8 opacity-20" />
                                    </div>
                                    <div className="space-y-1">
                                        <p className="text-sm font-black text-slate-900 dark:text-white">기록된 기도 제목이 없습니다.</p>
                                        <p className="text-xs text-slate-500 font-bold">조장님이 앱에서 입력하시거나,<br />성도가 직접 작성한 내역이 여기에 표시됩니다.</p>
                                    </div>
                                </div>
                            ) : (
                                <div className="max-h-[700px] overflow-y-auto pr-4 custom-scrollbar">
                                    <div className="space-y-6 relative before:absolute before:left-[19px] before:top-4 before:bottom-4 before:w-0.5 before:bg-slate-100 dark:before:bg-slate-800">
                                        {prayers.map((prayer, idx) => {
                                            const currentDate = new Date(prayer.weeks?.week_date || prayer.updated_at || 0);
                                            const prevDate = idx > 0 ? new Date(prayers[idx - 1].weeks?.week_date || prayers[idx - 1].updated_at || 0) : null;

                                            const showIndicator = !prevDate ||
                                                currentDate.getFullYear() !== prevDate.getFullYear() ||
                                                currentDate.getMonth() !== prevDate.getMonth();

                                            return (
                                                <div key={prayer.id}>
                                                    {showIndicator && (
                                                        <div className="relative pl-12 mb-6 mt-8 first:mt-2">
                                                            <div className="absolute left-[14px] top-1/2 -translate-y-1/2 w-3 h-3 rounded-full bg-white dark:bg-slate-900 border-2 border-groo-500 z-20" />
                                                            <div className="flex items-center gap-3">
                                                                <span className="text-lg font-black text-slate-900 dark:text-white">
                                                                    {currentDate.getFullYear()}년 {currentDate.getMonth() + 1}월
                                                                </span>
                                                                <div className="h-px flex-1 bg-gradient-to-r from-slate-200 dark:from-slate-800 to-transparent" />
                                                            </div>
                                                        </div>
                                                    )}
                                                    <div className="relative pl-12 group mb-6">
                                                        <div className="absolute left-0 top-1 w-10 h-10 rounded-2xl bg-white dark:bg-slate-900 border-2 border-slate-100 dark:border-slate-800 flex items-center justify-center z-10 transition-colors group-hover:border-groo-500">
                                                            <div className="w-2 h-2 rounded-full bg-groo-500" />
                                                        </div>
                                                        <div className="bg-slate-50/50 dark:bg-slate-900/40 border border-slate-100 dark:border-slate-800/40 rounded-3xl p-6 transition-all hover:border-groo-100 dark:hover:border-groo-500/20 hover:bg-white dark:hover:bg-slate-800 group-hover:shadow-lg group-hover:shadow-groo-500/[0.02]">
                                                            <div className="flex items-center justify-between mb-4">
                                                                <div className="flex items-center gap-3">
                                                                    <span className="text-[10px] font-black text-groo-600 dark:text-groo-400 uppercase tracking-widest bg-groo-50 dark:bg-groo-500/10 px-2 py-1 rounded-lg border border-groo-100 dark:border-groo-500/20">
                                                                        {prayer.weeks?.name || (prayer.weeks?.week_date ? new Date(prayer.weeks.week_date).toLocaleDateString() : '날짜 미상')}
                                                                    </span>
                                                                    {/** Group Origin Indicator **/}
                                                                    {(() => {
                                                                        const legacyGroupName = prayer.directory_member_id
                                                                            ? member._affiliations?.find((a: any) => a.id === prayer.directory_member_id)?.group_name
                                                                            : null;
                                                                        const groupLabel = formatGroupLabel(prayer.groups?.name || legacyGroupName);
                                                                        return groupLabel ? (
                                                                            <span className="text-[9px] font-black text-[var(--groo-seed-fg-positive)] dark:text-[var(--groo-seed-fg-positive)] uppercase tracking-tighter bg-[var(--groo-seed-bg-positive-weak)] dark:bg-[var(--groo-seed-bg-positive-weak)] px-2 py-0.5 rounded-md border border-[var(--groo-seed-stroke-positive-weak)] dark:border-[var(--groo-seed-stroke-positive-weak)]">
                                                                                {groupLabel}
                                                                            </span>
                                                                        ) : null;
                                                                    })()}
                                                                    <span className="text-[10px] font-bold text-slate-400 uppercase tracking-widest">{prayer.updated_at ? new Date(prayer.updated_at).toLocaleDateString() : '-'}</span>
                                                                </div>
                                                                {prayer.ai_refined_content && (
                                                                    <div className="flex items-center gap-1.5 text-[9px] font-black text-groo-500 uppercase tracking-widest">
                                                                        <Sparkles className="w-3 h-3" />
                                                                        AI Refined
                                                                    </div>
                                                                )}
                                                            </div>
                                                            <div className="space-y-4">
                                                                <div className="space-y-2">
                                                                    <p className="text-[9px] font-black text-slate-300 uppercase tracking-widest">Original Content</p>
                                                                    <p className="text-sm font-bold text-slate-700 dark:text-slate-200 leading-relaxed">{prayer.content}</p>
                                                                </div>
                                                                {prayer.ai_refined_content && (
                                                                    <div className="pt-4 border-t border-slate-100 dark:border-slate-800/60 space-y-2">
                                                                        <p className="text-[9px] font-black text-groo-400 uppercase tracking-widest">AI 정리본</p>
                                                                        <p className="text-sm font-bold text-groo-600/80 dark:text-groo-400 leading-relaxed italic">{prayer.ai_refined_content}</p>
                                                                    </div>
                                                                )}
                                                            </div>
                                                        </div>
                                                    </div>
                                                </div>
                                            );
                                        })}
                                    </div>

                                    {hasMorePrayers && (
                                        <div className="mt-8 mb-4 flex justify-center">
                                            <button
                                                disabled={isPrayersLoading}
                                                onClick={() => setPage(prev => prev + 1)}
                                                className="px-6 py-3 bg-slate-50 dark:bg-slate-800/60 text-slate-500 dark:text-slate-400 text-xs font-black rounded-2xl border border-slate-100 dark:border-slate-700/50 hover:bg-groo-50 dark:hover:bg-groo-500/10 hover:text-groo-600 transition-all flex items-center gap-2 group"
                                            >
                                                {isPrayersLoading ? (
                                                    <Loader2 className="w-4 h-4 animate-spin" />
                                                ) : (
                                                    <>
                                                        더 많은 기록 보기
                                                        <ChevronRight className="w-4 h-4 group-hover:translate-x-1 transition-transform" />
                                                    </>
                                                )}
                                            </button>
                                        </div>
                                    )}

                                    {isPrayersLoading && page > 0 && (
                                        <div className="py-8 flex justify-center">
                                            <Loader2 className="w-6 h-6 text-groo-500 animate-spin opacity-40" />
                                        </div>
                                    )}
                                </div>
                            )}
                        </div>
                    </div>
                </div>
            </div>
        </div>
    );
}
