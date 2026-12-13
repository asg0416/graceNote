'use client';
import { useEffect, useState } from 'react';
import Link from 'next/link';
import { supabase } from '@/lib/supabase';
import { servicePolicy } from '@/lib/servicePolicy';

export default function PolicyConsentGate({ children, review = false }: { children: React.ReactNode; review?: boolean }) {
    const [state, setState] = useState<'loading' | 'required' | 'accepted' | 'error'>('loading');
    const [age, setAge] = useState(false);
    const [terms, setTerms] = useState(false);
    const [privacy, setPrivacy] = useState(false);
    const [sensitive, setSensitive] = useState(false);
    const [ai, setAi] = useState(false);
    const [busy, setBusy] = useState(false);
    const [error, setError] = useState('');
    const [message, setMessage] = useState('');
    const [retry, setRetry] = useState(0);
    useEffect(() => {
        let active = true;
        let generation = 0;
        const check = async () => {
            const current = ++generation;
            const { data: { session } } = await supabase.auth.getSession();
            if (!active || current !== generation) return;
            if (!session) { if (review) window.location.assign('/login'); else setState('accepted'); return; }
            const { data, error } = await supabase.from('user_policy_consents')
                .select('policy_version,age_confirmed,terms_accepted,privacy_accepted,sensitive_accepted,ai_accepted')
                .eq('user_id', session.user.id).order('recorded_at', { ascending: false }).limit(1).maybeSingle();
            if (!active || current !== generation) return;
            if (error) { setState('error'); return; }
            if (review) { setAge(data?.age_confirmed === true); setTerms(data?.terms_accepted === true); setPrivacy(data?.privacy_accepted === true); setSensitive(data?.sensitive_accepted === true); setAi(data?.ai_accepted === true); }
            setState(data?.policy_version === servicePolicy.version && data.age_confirmed && data.terms_accepted && data.privacy_accepted ? 'accepted' : 'required');
        };
        void check();
        const { data: { subscription } } = supabase.auth.onAuthStateChange(() => { void check(); });
        return () => { active = false; subscription.unsubscribe(); };
    }, [retry, review]);
    if (state === 'accepted' && !review) return children;
    if (state === 'loading') return <main className="grid min-h-screen place-items-center">이용 동의를 확인하고 있습니다.</main>;
    if (state === 'error') return <main className="grid min-h-screen place-items-center"><div className="space-y-4 p-6"><p>이용 동의를 확인하지 못했습니다.</p><button onClick={() => { setState('loading'); setRetry(v => v + 1); }} className="rounded-xl bg-groo-600 px-5 py-3 text-white">다시 확인</button></div></main>;
    return <main className="mx-auto max-w-xl px-6 py-12 text-slate-800 dark:text-slate-100">
        <h1 className="text-2xl font-bold">{review ? '이용 동의 설정' : '그루 이용을 시작하기 전에'}</h1>
        <p className="mt-3 leading-7">만 14세 이상만 직접 가입할 수 있습니다. 필수 동의와 선택 동의를 각각 확인해 주세요.</p>
        {!servicePolicy.publicationReady && <p className="my-5 rounded-xl bg-groo-50 p-4 text-sm leading-6 dark:bg-slate-800">{servicePolicy.draftNotice}</p>}
        <div className="my-5 flex flex-wrap gap-4 text-sm underline"><Link href="/legal/terms" target="_blank">이용약관 읽기</Link><Link href="/legal/privacy" target="_blank">개인정보처리방침 읽기</Link><Link href="/legal/deletion" target="_blank">계정 삭제 안내</Link><Link href="/account-deletion">계정 삭제 요청</Link></div>
        <form onSubmit={async e => {
            e.preventDefault(); if (busy || !age || !terms || !privacy) return;
            setBusy(true); setError(''); setMessage('');
            try {
            const { error } = await supabase.rpc('record_policy_consents', {
                p_version: servicePolicy.version, p_age_confirmed: age, p_terms_accepted: terms,
                p_privacy_accepted: privacy, p_sensitive_accepted: sensitive, p_ai_accepted: ai,
            });
            setBusy(false);
            if (error) setError('동의를 저장하지 못했습니다. 문서 버전과 연결을 확인한 뒤 다시 시도해 주세요.');
            else { setState('accepted'); if (review) setMessage('동의 설정을 저장했습니다.'); }
            } catch { setError('동의를 저장하지 못했습니다. 연결을 확인해 주세요.'); }
            finally { setBusy(false); }
        }}>
            <fieldset disabled={busy} className="space-y-4">
                <label className="flex gap-3 rounded-xl border-2 border-groo-200 bg-groo-50/70 p-4 text-sm font-semibold leading-6 dark:border-groo-800 dark:bg-slate-800/80">
                    <input
                        type="checkbox"
                        checked={age && terms && privacy && sensitive && ai}
                        onChange={e => {
                            const checked = e.target.checked;
                            setAge(checked);
                            setTerms(checked);
                            setPrivacy(checked);
                            setSensitive(checked);
                            setAi(checked);
                        }}
                        className="mt-1 h-4 w-4 shrink-0 accent-groo-600"
                    />
                    <span>전체 동의하기 (필수 및 선택 항목 모두 포함)</span>
                </label>
                {[
                    { label: '[필수] 만 14세 이상입니다.', value: age, set: setAge },
                    { label: '[필수] 이용약관에 동의합니다.', value: terms, set: setTerms },
                    { label: '[필수] 계정·인증·서비스 제공을 위한 개인정보 수집·이용에 동의합니다.', value: privacy, set: setPrivacy },
                    { label: '[선택] 교회 공동체 기능을 위한 신념·기도 등 민감정보 처리에 동의합니다.', value: sensitive, set: setSensitive },
                    { label: '[선택] 직접 선택한 내용을 외부 AI로 전송해 문장을 정리하는 데 동의합니다.', value: ai, set: setAi },
                ].map(item => <label key={item.label} className="flex gap-3 rounded-xl border border-slate-200 p-4 text-sm leading-6 dark:border-slate-700"><input type="checkbox" checked={item.value} onChange={e => item.set(e.target.checked)} className="mt-1 h-4 w-4 shrink-0 accent-groo-600" /><span>{item.label}</span></label>)}
            </fieldset>
            <p className="my-4 text-xs leading-6 text-slate-500">선택 항목은 기본으로 동의하지 않으며, 해당 기능을 사용하기 전에 다시 안내합니다. 동의 버전과 서버 기록 시각을 저장합니다.</p>
            {message && <p role="status" className="my-4 text-sm text-teal-700 dark:text-teal-300">{message}</p>}
            {error && <p role="alert" className="my-4 text-sm text-red-600">{error}</p>}
            <button disabled={busy || !age || !terms || !privacy} className="w-full rounded-xl bg-groo-600 py-4 font-bold text-white disabled:opacity-40">{busy ? '저장 중…' : review ? '동의 설정 저장' : '동의하고 계속'}</button>
            <button type="button" disabled={busy} onClick={() => { void supabase.auth.signOut().then(() => window.location.assign('/login')); }} className="mt-3 w-full py-3 text-sm">{review ? '로그아웃' : '동의하지 않고 로그아웃'}</button>
        </form>
    </main>;
}
