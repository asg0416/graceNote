'use client';

import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { servicePolicy } from '@/lib/servicePolicy';
import { canShowErasureExecution, executeAccountErasure } from '@/lib/accountErasure';

type DeletionRequest = { id: string; status: string; requested_at: string };
const labels: Record<string, string> = { requested: '요청 접수', needs_handoff: '요청 접수 · 권한 이관 확인 필요', processing: '삭제 처리 중', completed: '삭제 완료', cancelled: '요청 취소' };

export default function AccountDeletionPage() {
    const [request, setRequest] = useState<DeletionRequest | null>(null);
    const [signedIn, setSignedIn] = useState(false);
    const [ready, setReady] = useState(false);
    const [busy, setBusy] = useState(false);
    const [confirmed, setConfirmed] = useState(false);
    const [error, setError] = useState('');
    const [canExecute, setCanExecute] = useState(false);
    const [executionConfirmed, setExecutionConfirmed] = useState(false);
    const [completedReceipt, setCompletedReceipt] = useState('');
    const load = useCallback(async () => {
        setReady(false); setError(''); setRequest(null); setConfirmed(false);
        setExecutionConfirmed(false); setCanExecute(false);
        try {
            const { data: { user }, error: authError } = await supabase.auth.getUser();
            if (authError && authError.name !== 'AuthSessionMissingError') throw authError;
            setSignedIn(!!user);
            setCanExecute(!!user && canShowErasureExecution(process.env.NEXT_PUBLIC_SUPABASE_URL, servicePolicy.publicationReady, user?.app_metadata));
            if (user) {
                const { data, error } = await supabase.from('account_deletion_requests').select('id,status,requested_at').eq('user_id', user.id).order('requested_at', { ascending: false }).limit(1).maybeSingle();
                if (error) throw error;
                setRequest(data);
            }
            setReady(true);
        } catch { setError('계정과 요청 상태를 확인하지 못했습니다. 다시 확인해 주세요.'); }
    }, []);
    useEffect(() => {
        void load();
        const { data: { subscription } } = supabase.auth.onAuthStateChange(() => { void load(); });
        return () => subscription.unsubscribe();
    }, [load]);
    const submit = async (cancel = false) => {
        if (busy || !ready || !signedIn || (!cancel && !confirmed)) return;
        setBusy(true); setError('');
        try {
            const { error } = cancel
                ? await supabase.rpc('cancel_account_deletion', { p_request_id: request?.id })
                : await supabase.rpc('request_account_deletion', { p_confirm: true });
            if (error) throw error;
            await load();
        } catch { setError('처리하지 못했습니다. 요청 상태를 다시 확인해 주세요.'); }
        finally { setBusy(false); }
    };
    const open = request && ['requested', 'needs_handoff', 'processing'].includes(request.status);
    const execute = async () => {
        if (busy || !ready || !signedIn || !canExecute || !executionConfirmed || !request || !['requested', 'needs_handoff', 'processing'].includes(request.status)) return;
        setBusy(true); setError('');
        try {
            await executeAccountErasure(supabase, request.id, executionConfirmed);
            setCompletedReceipt(request.id);
            // The receipt survives the local SIGNED_OUT event and failed reloads.
            await supabase.auth.signOut({ scope: 'local' });
        } catch (e) {
            // A failed response may follow irreversible work; discard the old request state.
            await load();
            setError(e instanceof Error ? e.message : '진행 상태를 확인하지 못했습니다.');
        }
        finally { setBusy(false); setExecutionConfirmed(false); }
    };
    if (completedReceipt) return <article className="mx-auto max-w-xl px-6 py-12 text-slate-800 dark:text-slate-200">
        <h1 className="text-3xl font-bold">계정 삭제 완료</h1>
        <p role="status" className="mt-4 leading-7">계정 삭제 처리가 완료되었습니다. 삭제한 계정으로는 다시 로그인할 수 없습니다.</p>
        <p className="mt-4 break-all text-sm">요청 번호: {completedReceipt}</p>
        <p className="mt-4 text-sm leading-6">공유 콘텐츠·백업의 처리 범위와 기간은 계정 삭제 안내에서 확인할 수 있습니다.</p>
        <Link href="/legal/deletion" className="mt-6 inline-block text-groo-600 underline">계정 삭제 안내</Link>
    </article>;
    return <article className="mx-auto max-w-xl px-6 py-12 text-slate-800 dark:text-slate-200">
        <Link href="/legal/deletion" className="text-groo-600 underline">계정 삭제 안내</Link>
        <h1 className="mt-6 text-3xl font-bold">계정 삭제 요청</h1>
        <p className="mt-4 leading-7">앱을 삭제하거나 교회 명부에서 나가는 것과 계정 삭제는 다릅니다. 본인 계정으로 요청하고 처리 상태를 확인하세요.</p>
        <p className="mt-4 rounded-2xl border border-groo-200 bg-groo-50 p-4 text-sm leading-6 dark:bg-slate-800 dark:border-groo-800">{canExecute ? '요청 접수만으로 삭제가 시작되지는 않습니다. 아래에서 별도로 확인하고 실행하면 되돌릴 수 없는 삭제가 시작됩니다.' : '개발 검증 단계입니다. 현재 화면은 요청을 접수하며 계정과 기록을 자동 삭제하지 않습니다. 실제 삭제 처리와 결과 통지는 출시 전 검증 중입니다.'}</p>
        {error && <div role="alert" className="mt-6 text-red-700 dark:text-red-400">{error}<button onClick={() => void load()} className="ml-3 underline">다시 확인</button></div>}
        {!ready && !error && <p role="status" className="mt-6">확인 중…</p>}
        {ready && !signedIn && <p className="mt-6"><Link href="/login" className="text-groo-600 underline">본인 계정으로 로그인</Link>한 뒤 이 페이지를 다시 열어 주세요.</p>}
        {ready && signedIn && <>
            {request && <section aria-label="최근 요청" className="my-6 rounded-2xl bg-white p-5 dark:bg-slate-900">
                <p role="status" className="font-bold">{labels[request.status] || '상태 확인 필요'}</p>
                <p className="mt-2 text-sm">접수: {new Date(request.requested_at).toLocaleString('ko-KR')}</p>
                <p className="mt-2 break-all text-sm">요청 번호: {request.id}</p>
                {request.status === 'needs_handoff' && <p className="mt-3 text-sm leading-6">삭제 요청은 접수되었습니다. 관리자 권한 또는 교회 공용 파일의 인계 확인이 필요합니다.</p>}
                {['requested', 'needs_handoff'].includes(request.status) && <button disabled={busy} onClick={() => void submit(true)} className="mt-4 underline disabled:opacity-50">요청 취소</button>}
            </section>}
            {request && canExecute && ['requested', 'needs_handoff', 'processing'].includes(request.status) && <section aria-label="계정 삭제 실행" className="my-6 rounded-2xl border border-slate-200 p-5 dark:border-slate-700">
                <p className="leading-7">실행하면 모든 로그인 세션이 종료되고 계정·연락처·본인 기록이 삭제됩니다. 이미 삭제된 정보는 취소로 복구할 수 없습니다.</p>
                <label className="mt-4 flex gap-3 leading-7"><input type="checkbox" checked={executionConfirmed} disabled={busy} onChange={e => setExecutionConfirmed(e.target.checked)} className="mt-1 size-5 accent-groo-500" />삭제 범위와 복구 불가 안내를 확인했으며 실제 삭제를 실행합니다.</label>
                <button disabled={busy || !executionConfirmed} onClick={() => void execute()} className="mt-4 rounded-xl bg-red-700 px-6 py-3 font-bold text-white disabled:opacity-50">{busy ? '처리 중…' : request.status === 'needs_handoff' ? '인계 상태 확인 후 삭제 재시도' : request.status === 'processing' ? '같은 삭제 요청 재시도' : '계정 영구 삭제 실행'}</button>
            </section>}
            {!open && request?.status !== 'completed' && <div className="mt-6">
                <label className="flex gap-3 leading-7"><input type="checkbox" checked={confirmed} disabled={busy} onChange={e => setConfirmed(e.target.checked)} className="mt-1 size-5 accent-groo-500" />삭제 안내를 확인했으며 본인 계정의 삭제를 요청합니다.</label>
                <button disabled={!confirmed || busy} onClick={() => void submit()} className="mt-6 w-full rounded-xl bg-groo-600 px-6 py-3 font-bold text-white disabled:opacity-50">{busy ? '처리 중…' : '삭제 요청 접수'}</button>
            </div>}
        </>}
    </article>;
}
