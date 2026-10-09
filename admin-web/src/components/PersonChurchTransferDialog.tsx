'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { transferPersonChurch } from '@/lib/personChurchTransfer';
import { Modal } from '@/components/Modal';

type Choice = { id: string; name: string };
const fieldClass = 'mt-2 w-full rounded-xl border border-slate-300 bg-white p-3 text-sm dark:border-slate-600 dark:bg-slate-800 focus:outline-none focus:ring-2 focus:ring-teal-600 disabled:opacity-50';

export default function PersonChurchTransferDialog({ personId, name, churchId, onClose, onTransferred }: {
    personId: string; name: string; churchId: string;
    onClose: () => void; onTransferred: (membershipId: string) => void;
}) {
    const [churches, setChurches] = useState<Choice[]>([]);
    const [departments, setDepartments] = useState<Choice[]>([]);
    const [groups, setGroups] = useState<Choice[]>([]);
    const [destination, setDestination] = useState('');
    const [department, setDepartment] = useState('');
    const [group, setGroup] = useState('');
    const [reason, setReason] = useState('');
    const [confirmed, setConfirmed] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');

    useEffect(() => {
        let active = true;
        void supabase.from('churches').select('id,name').neq('id', churchId).order('name').then(({ data, error }) => {
            if (!active) return;
            if (error) setError('교회 목록을 불러오지 못했습니다.');
            else setChurches(data || []);
        });
        return () => { active = false; };
    }, [churchId]);
    useEffect(() => {
        if (!destination) return;
        let active = true;
        void supabase.from('departments').select('id,name').eq('church_id', destination).eq('is_active', true).order('name').then(({ data, error }) => {
            if (!active) return;
            if (error) setError('부서 목록을 불러오지 못했습니다.');
            else setDepartments(data || []);
        });
        return () => { active = false; };
    }, [destination]);
    useEffect(() => {
        if (!department) return;
        let active = true;
        void supabase.from('groups').select('id,name').eq('church_id', destination).eq('department_id', department).eq('is_active', true).order('name').then(({ data, error }) => {
            if (!active) return;
            if (error) setError('조 목록을 불러오지 못했습니다.');
            else setGroups(data || []);
        });
        return () => { active = false; };
    }, [destination, department]);

    const handleClose = () => {
        if (!busy) onClose();
    };

    return <Modal
        isOpen
        onClose={handleClose}
        title="교회 이동"
        subtitle="이전 소속 종료 및 새 교회 연결"
        maxWidth="md"
        contentClassName="p-0"
    >
        <form onSubmit={async event => {
            event.preventDefault();
            if (busy || !confirmed) return;
            setBusy(true); setError('');
            try {
                const saved = await transferPersonChurch(supabase, { personId, churchId: destination, departmentId: department, groupId: group, reason });
                onTransferred(saved.membership_id);
            } catch (cause) { setError(cause instanceof Error ? cause.message : '교회 이동에 실패했습니다.'); }
            finally { setBusy(false); }
        }}>
            <p className="border-b border-slate-200 px-6 py-4 text-sm leading-6 text-slate-500 dark:border-slate-700 dark:text-slate-400">{name} 님의 이전 소속을 종료하고 새 교회에 연결합니다. 인물과 기존 기록은 보존됩니다.</p>
            <fieldset disabled={busy} className="space-y-4 p-6">
                <label className="block text-sm font-semibold">새 교회
                    <select required value={destination} className={fieldClass} onChange={e => { setDestination(e.target.value); setDepartment(''); setGroup(''); setDepartments([]); setGroups([]); setConfirmed(false); setError(''); }}>
                        <option value="">교회 선택</option>{churches.map(c => <option key={c.id} value={c.id}>{c.name}</option>)}
                    </select>
                </label>
                <label className="block text-sm font-semibold">새 부서
                    <select required disabled={!destination} value={department} className={fieldClass} onChange={e => { setDepartment(e.target.value); setGroup(''); setGroups([]); setConfirmed(false); }}>
                        <option value="">부서 선택</option>{departments.map(d => <option key={d.id} value={d.id}>{d.name}</option>)}
                    </select>
                </label>
                <label className="block text-sm font-semibold">새 조
                    <select disabled={!department} value={group} className={fieldClass} onChange={e => { setGroup(e.target.value); setConfirmed(false); }}>
                        <option value="">미배정</option>{groups.map(g => <option key={g.id} value={g.id}>{g.name}</option>)}
                    </select>
                </label>
                <label className="block text-sm font-semibold">이동 사유
                    <textarea required maxLength={500} value={reason} onChange={e => setReason(e.target.value)} className={fieldClass} rows={2} />
                </label>
                <p className="rounded-xl bg-groo-50 p-3 text-sm leading-6 dark:bg-slate-800">새 교회에는 이름·전화번호와 새 소속만 연결됩니다. 이전 교회의 기도·관리 메모·가족 정보는 새 교회에 공개되지 않습니다. 관리자 권한과 미래 조편성이 있으면 먼저 정리해야 합니다.</p>
                <label className="flex items-start gap-3 text-sm leading-6">
                    <input type="checkbox" required checked={confirmed} onChange={e => setConfirmed(e.target.checked)} className="mt-1 h-4 w-4 accent-groo-600" />
                    <span>본인의 이동 요청과 선택한 교회·부서를 확인했습니다.</span>
                </label>
                {error && <p role="alert" className="text-sm text-red-600 dark:text-red-400">{error}</p>}
            </fieldset>
            <footer className="flex justify-end gap-3 border-t border-slate-200 p-6 dark:border-slate-700">
                <button type="button" disabled={busy} onClick={handleClose} className="rounded-xl bg-slate-100 px-4 py-3 text-sm font-semibold dark:bg-slate-800">취소</button>
                <button type="submit" disabled={busy || !confirmed || !department || !reason.trim()} className="rounded-xl bg-groo-600 px-4 py-3 text-sm font-semibold text-white disabled:opacity-40">{busy ? '이동 중…' : '교회 이동 확정'}</button>
            </footer>
        </form>
    </Modal>;
}
