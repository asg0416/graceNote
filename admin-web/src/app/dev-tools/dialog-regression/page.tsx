'use client';

import { useState } from 'react';
import { CheckCircle2, FlaskConical, MessageSquareText, ShieldAlert } from 'lucide-react';
import { dialog } from '@/components/DialogProvider';
import { Modal } from '@/components/Modal';

const isDevProject = process.env.NEXT_PUBLIC_SUPABASE_URL?.includes('eftdf') ?? false;
const isDevToolEnabled = isDevProject && process.env.NODE_ENV !== 'production';

const longBody = Array.from(
    { length: 28 },
    (_, index) => `${index + 1}. 긴 본문 스크롤 확인용 가상 안내입니다. 이 내용은 저장되거나 외부로 전송되지 않습니다.`,
).join('\n\n');

export default function DialogRegressionPage() {
    const [modalOpen, setModalOpen] = useState(false);
    const [busy, setBusy] = useState(false);
    const [virtualChangeCount, setVirtualChangeCount] = useState(0);
    const [lastResult, setLastResult] = useState('아직 실행한 대화상자가 없습니다.');

    const recordVirtualChange = () => setVirtualChangeCount((count) => count + 1);

    const runAlert = async () => {
        if (busy) return;
        setBusy(true);
        try {
            await dialog.alert('알림 대화상자의 확인 버튼과 닫힘 동작을 확인하세요.', {
                title: 'Alert 테스트',
            });
            setLastResult('alert: 확인됨');
        } finally {
            setBusy(false);
        }
    };

    const runConfirm = async () => {
        if (busy) return;
        setBusy(true);
        try {
            const confirmed = await dialog.confirm('가상 변경을 적용할까요?', {
                title: 'Confirm 테스트',
                confirmLabel: '적용',
                cancelLabel: '취소',
            });
            setLastResult(`confirm: ${confirmed ? '확인됨' : '취소됨'}`);
            if (confirmed) recordVirtualChange();
        } finally {
            setBusy(false);
        }
    };

    const runPrompt = async () => {
        if (busy) return;
        setBusy(true);
        try {
            const value = await dialog.prompt('가상 메모를 입력하세요.', {
                title: 'Prompt 테스트',
                inputLabel: '가상 입력',
                placeholder: '예: 테스트 메모',
                confirmLabel: '입력 확인',
                cancelLabel: '취소',
                required: true,
            });
            if (value === null) {
                setLastResult('prompt: 취소됨');
            } else {
                setLastResult(`prompt: 확인됨 (${value.length}자)`);
                recordVirtualChange();
            }
        } finally {
            setBusy(false);
        }
    };

    const runLongBody = async () => {
        if (busy) return;
        setBusy(true);
        try {
            await dialog.alert(longBody, {
                title: '긴 본문 스크롤 테스트',
                confirmLabel: '확인',
            });
            setLastResult('긴 본문: 확인됨');
        } finally {
            setBusy(false);
        }
    };

    const runModalConfirm = async () => {
        if (busy) return;
        setBusy(true);
        try {
            const confirmed = await dialog.confirm('Modal 안의 가상 변경을 적용할까요?', {
                title: '중첩 Confirm 테스트',
                confirmLabel: '적용',
                cancelLabel: '취소',
            });
            setLastResult(`Modal 내부 confirm: ${confirmed ? '확인됨' : '취소됨'}`);
            if (confirmed) recordVirtualChange();
        } finally {
            setBusy(false);
        }
    };

    if (!isDevToolEnabled) {
        return (
            <main className="min-h-screen bg-slate-50 px-6 py-16 text-slate-900 dark:bg-[#0d1221] dark:text-white">
                <section className="mx-auto max-w-xl rounded-3xl border border-slate-200 bg-white p-8 shadow-xl dark:border-slate-800 dark:bg-slate-900">
                    <div className="flex items-center gap-3 text-rose-600 dark:text-rose-300">
                        <ShieldAlert className="h-6 w-6" />
                        <span className="text-sm font-black uppercase tracking-[0.2em]">개발 도구 제한</span>
                    </div>
                    <h1 className="mt-5 text-3xl font-black tracking-tight">대화상자 회귀 도구를 사용할 수 없습니다.</h1>
                    <p className="mt-4 leading-7 text-slate-600 dark:text-slate-300">
                        이 페이지는 eftdf 개발 프로젝트의 로컬 개발 환경에서만 열 수 있습니다.
                    </p>
                </section>
            </main>
        );
    }

    return (
        <main className="min-h-screen bg-slate-50 px-4 py-8 text-slate-900 dark:bg-[#0d1221] dark:text-white sm:px-8 sm:py-12">
            <div className="mx-auto max-w-5xl space-y-8">
                <header className="rounded-3xl border border-amber-200 bg-amber-50 p-6 shadow-sm dark:border-amber-400/20 dark:bg-amber-400/10 sm:p-8">
                    <div className="flex flex-wrap items-center gap-3">
                        <span className="inline-flex items-center gap-2 rounded-full bg-amber-200/70 px-3 py-1.5 text-xs font-black uppercase tracking-[0.16em] text-amber-900 dark:bg-amber-300/20 dark:text-amber-100">
                            <FlaskConical className="h-4 w-4" />
                            DEV only
                        </span>
                        <span className="text-xs font-bold text-amber-800/70 dark:text-amber-100/70">공통 대화상자 회귀 확인</span>
                    </div>
                    <h1 className="mt-5 text-3xl font-black tracking-tight sm:text-4xl">Dialog regression lab</h1>
                    <p className="mt-3 max-w-3xl leading-7 text-slate-700 dark:text-slate-200">
                        실제 DialogProvider와 Modal을 사용해 취소, 확인, 입력, 긴 본문, 중첩 흐름을 확인합니다.
                        모든 변경은 이 화면의 가상 숫자에만 반영됩니다.
                    </p>
                </header>

                <section className="grid gap-4 sm:grid-cols-2">
                    <div className="rounded-3xl border border-slate-200 bg-white p-6 shadow-sm dark:border-slate-800 dark:bg-slate-900">
                        <p className="text-xs font-black uppercase tracking-[0.18em] text-slate-400">마지막 결과</p>
                        <p role="status" aria-live="polite" className="mt-3 min-h-12 leading-7 text-slate-700 dark:text-slate-200">{lastResult}</p>
                    </div>
                    <div className="rounded-3xl border border-teal-200 bg-teal-50 p-6 shadow-sm dark:border-teal-400/20 dark:bg-teal-400/10">
                        <p className="text-xs font-black uppercase tracking-[0.18em] text-teal-700 dark:text-teal-200">가상 변경건수</p>
                        <p className="mt-2 text-4xl font-black tabular-nums text-teal-900 dark:text-white">{virtualChangeCount}<span className="ml-2 text-base font-bold">건</span></p>
                        <p className="mt-2 text-sm font-semibold text-teal-800/80 dark:text-teal-100/80">확인 또는 입력 완료 때만 증가합니다.</p>
                    </div>
                </section>

                <section className="rounded-3xl border border-slate-200 bg-white p-6 shadow-xl shadow-slate-200/40 dark:border-slate-800 dark:bg-slate-900 dark:shadow-none sm:p-8">
                    <div className="flex items-start gap-4">
                        <div className="rounded-2xl bg-groo-50 p-3 text-groo-600 dark:bg-groo-500/10 dark:text-groo-300">
                            <MessageSquareText className="h-6 w-6" />
                        </div>
                        <div>
                            <h2 className="text-xl font-black">공통 DialogProvider</h2>
                            <p className="mt-1 text-sm leading-6 text-slate-500 dark:text-slate-400">각 버튼은 실제 공통 API를 호출합니다.</p>
                        </div>
                    </div>

                    <div className="mt-6 grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
                        <button type="button" onClick={() => void runAlert()} disabled={busy} className="rounded-2xl bg-groo-600 px-4 py-3 text-sm font-black text-white transition hover:bg-groo-700 disabled:cursor-not-allowed disabled:opacity-50">alert 열기</button>
                        <button type="button" onClick={() => void runConfirm()} disabled={busy} className="rounded-2xl border border-slate-300 bg-white px-4 py-3 text-sm font-black text-slate-800 transition hover:bg-slate-50 disabled:cursor-not-allowed disabled:opacity-50 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-100 dark:hover:bg-slate-800">confirm 열기</button>
                        <button type="button" onClick={() => void runPrompt()} disabled={busy} className="rounded-2xl border border-slate-300 bg-white px-4 py-3 text-sm font-black text-slate-800 transition hover:bg-slate-50 disabled:cursor-not-allowed disabled:opacity-50 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-100 dark:hover:bg-slate-800">prompt 열기</button>
                        <button type="button" onClick={() => void runLongBody()} disabled={busy} className="rounded-2xl border border-slate-300 bg-white px-4 py-3 text-sm font-black text-slate-800 transition hover:bg-slate-50 disabled:cursor-not-allowed disabled:opacity-50 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-100 dark:hover:bg-slate-800">긴 본문 테스트</button>
                    </div>
                </section>

                <section className="rounded-3xl border border-slate-200 bg-white p-6 shadow-xl shadow-slate-200/40 dark:border-slate-800 dark:bg-slate-900 dark:shadow-none sm:p-8">
                    <div className="flex items-start justify-between gap-4">
                        <div>
                            <h2 className="text-xl font-black">공통 Modal</h2>
                            <p className="mt-1 text-sm leading-6 text-slate-500 dark:text-slate-400">Modal을 연 상태에서 confirm을 열어 중첩 닫힘을 확인합니다.</p>
                        </div>
                        <CheckCircle2 className="h-6 w-6 shrink-0 text-teal-600 dark:text-teal-300" />
                    </div>
                    <button type="button" onClick={() => setModalOpen(true)} disabled={busy} className="mt-6 rounded-2xl bg-slate-900 px-5 py-3 text-sm font-black text-white transition hover:bg-slate-700 disabled:cursor-not-allowed disabled:opacity-50 dark:bg-white dark:text-slate-900 dark:hover:bg-slate-200">Modal 열기</button>
                </section>
            </div>

            <Modal
                isOpen={modalOpen}
                onClose={() => {
                    setModalOpen(false);
                    setLastResult('Modal: 취소됨');
                }}
                title="가상 편집 Modal"
                subtitle="Nested dialog check"
                maxWidth="md"
            >
                <div className="space-y-5">
                    <p className="leading-7 text-slate-600 dark:text-slate-300">
                        이 Modal은 가상 편집 화면입니다. 아래 확인 버튼은 실제 DialogProvider confirm을 Modal 위에 엽니다.
                    </p>
                    <div className="rounded-2xl border border-dashed border-slate-300 bg-slate-50 p-4 text-sm font-semibold leading-6 text-slate-600 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-300">
                        저장되는 데이터는 없습니다. 확인하면 화면의 가상 변경건수만 1건 늘어납니다.
                    </div>
                    <div className="flex flex-wrap justify-end gap-3">
                        <button type="button" onClick={() => { setModalOpen(false); setLastResult('Modal: 취소됨'); }} className="rounded-2xl border border-slate-300 bg-white px-4 py-3 text-sm font-black text-slate-700 transition hover:bg-slate-50 dark:border-slate-700 dark:bg-slate-950 dark:text-slate-200 dark:hover:bg-slate-800">Modal 취소</button>
                        <button type="button" onClick={() => void runModalConfirm()} disabled={busy} className="rounded-2xl bg-groo-600 px-4 py-3 text-sm font-black text-white transition hover:bg-groo-700 disabled:cursor-not-allowed disabled:opacity-50">Modal 안에서 confirm</button>
                    </div>
                </div>
            </Modal>
        </main>
    );
}
