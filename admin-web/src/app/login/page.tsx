'use client';

import { useEffect, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { useRouter } from 'next/navigation';
import { Mail, Lock, Loader2, ArrowRight, ShieldCheck, Moon, Sun, Eye, EyeOff } from 'lucide-react';
import { useTheme } from 'next-themes';
import Link from 'next/link';
import AdminSocialAuthButtons from '@/components/AdminSocialAuthButtons';
import { Modal } from '@/components/Modal';

function getErrorMessage(error: unknown) {
    return error instanceof Error ? error.message : String(error);
}

function getAuthQueryErrorMessage(errorCode: string | null) {
    if (errorCode === 'callback_failed') return '소셜 로그인 인증 처리 중 오류가 발생했습니다. 다시 시도해 주세요.';
    if (errorCode === 'rejected') return '관리자 권한 신청이 반려되었습니다. 교회 관리자에게 문의해 주세요.';
    if (errorCode === 'profile_not_found') return '계정 정보를 찾지 못했습니다. 다시 로그인하거나 관리자 권한을 신청해 주세요.';
    return null;
}

export default function LoginPage() {
    const [email, setEmail] = useState('');
    const [password, setPassword] = useState('');
    const [showPassword, setShowPassword] = useState(false);
    const [loading, setLoading] = useState(false);
    const [error, setError] = useState<string | null>(null);
    const { theme, setTheme } = useTheme();
    const router = useRouter();

    // Modal State
    const [showForgotModal, setShowForgotModal] = useState(false);
    const [forgotEmail, setForgotEmail] = useState('');
    const [forgotLoading, setForgotLoading] = useState(false);
    const [forgotMessage, setForgotMessage] = useState<string | null>(null);

    useEffect(() => {
        const errorCode = new URL(window.location.href).searchParams.get('error');
        const queryError = getAuthQueryErrorMessage(errorCode);
        if (queryError) setError(queryError);
    }, []);

    const handleLogin = async (e: React.FormEvent) => {
        e.preventDefault();
        setLoading(true);
        setError(null);

        try {
            const { data, error } = await supabase.auth.signInWithPassword({
                email,
                password,
            });

            if (error) throw error;

            if (data.user) {
                const { data: profile, error: profileError } = await supabase
                    .from('profiles')
                    .select('is_master, role, admin_status')
                    .eq('id', data.user.id)
                    .single();

                const isAuthorized = profile && (profile.is_master || (profile.role === 'admin' && profile.admin_status === 'approved'));

                if (profileError) {
                    await supabase.auth.signOut();
                    setError('로그인 정보를 불러오는 중 오류가 발생했습니다.');
                    return;
                }

                if (!isAuthorized) {
                    // If user exists but is not an admin, redirect to upgrade page
                    if (profile && profile.role !== 'admin') {
                        router.push('/upgrade');
                        return;
                    }

                    // If user is admin but not approved (pending, rejected, etc.)
                    await supabase.auth.signOut();
                    setError('관리자 권한이 없습니다. 승인 대기 중인지 확인해 주세요.');
                    return;
                }

                router.push('/');
            }
        } catch (err) {
            const message = getErrorMessage(err);
            setError(message === 'Invalid login credentials' ? '이메일 또는 비밀번호가 잘못되었습니다.' : message);
        } finally {
            setLoading(false);
        }
    };

    const handleForgotPassword = async (e: React.FormEvent) => {
        e.preventDefault();
        setForgotLoading(true);
        setForgotMessage(null);

        try {
            const { error } = await supabase.auth.resetPasswordForEmail(forgotEmail, {
                redirectTo: `${window.location.origin}/update-password`,
            });

            if (error) throw error;

            setForgotMessage('비밀번호 재설정 링크가 이메일로 전송되었습니다.');
            setForgotEmail('');
        } catch (err) {
            setForgotMessage(`오류: ${getErrorMessage(err)}`);
        } finally {
            setForgotLoading(false);
        }
    };

    const closeForgotModal = () => {
        if (forgotLoading) return;
        setShowForgotModal(false);
        setForgotMessage(null);
        setForgotEmail('');
    };

    return (
        <div className="min-h-screen flex flex-col lg:flex-row bg-slate-50 dark:bg-[#0a0f1d] transition-colors duration-500 overflow-hidden">
            {/* Left Side: Illustration / Branding */}
            <div className="hidden lg:flex lg:w-1/2 relative bg-[#fffaf7] dark:bg-[#111827] items-center justify-center p-20 overflow-hidden">
                <div className="absolute inset-0 bg-gradient-to-br from-white via-[#fff7f2] to-[#f3f4f5] dark:from-[#1a2330] dark:via-[#111827] dark:to-[#0a0f1d]" />
                <div className="absolute top-[-10%] left-[-10%] w-[500px] h-[500px] bg-white/80 dark:bg-white/5 rounded-full blur-[100px]" />
                <div className="absolute bottom-[-10%] right-[-10%] w-[400px] h-[400px] bg-[var(--groo-seed-bg-brand-weak)] dark:bg-[var(--groo-seed-bg-brand-weak)] rounded-full blur-[80px]" />

                <div className="relative z-10 max-w-lg space-y-8">
                    <div className="w-32 h-32 flex items-center justify-center">
                        <img src="/logo-icon.png" alt="Logo" className="w-32 h-32 object-contain filter drop-shadow-[0_15px_35px_rgba(0,0,0,0.15)] drop-shadow-[0_5px_10px_rgba(0,0,0,0.1)]" />
                    </div>
                    <div className="space-y-4">
                        <h2 className="text-5xl font-black text-slate-900 dark:text-white leading-tight tracking-tighter uppercase">
                            프리미엄 <br />
                            <span className="text-[var(--groo-seed-fg-brand-contrast)] dark:text-[#ffb999]">교회 관리 시스템</span>
                        </h2>
                        <p className="text-slate-600 dark:text-slate-300 text-lg font-medium leading-relaxed">
                            그루 어드민 시스템에 오신 것을 환영합니다.<br />
                            효율적인 성도 관리와 투명한 운영을 위한 최적의 플랫폼입니다.
                        </p>
                    </div>
                    <div className="flex items-center gap-10 pt-10">
                        <div className="space-y-1">
                            <p className="text-slate-800 dark:text-white font-black text-2xl">고효율 플랫폼</p>
                            <p className="text-slate-500 dark:text-slate-400 text-[10px] font-bold uppercase tracking-widest">자동화 시스템</p>
                        </div>
                        <div className="w-[1px] h-10 bg-slate-200 dark:bg-slate-700" />
                        <div className="space-y-1">
                            <p className="text-slate-800 dark:text-white font-black text-2xl">엔터프라이즈 급</p>
                            <p className="text-slate-500 dark:text-slate-400 text-[10px] font-bold uppercase tracking-widest">강력한 보안 인프라</p>
                        </div>
                    </div>
                </div>
            </div>

            {/* Right Side: Login Form */}
            <div className="flex-1 flex items-center justify-center p-6 sm:p-12 relative animate-in fade-in duration-700">
                {/* Theme Toggle */}
                <div className="absolute top-8 right-8">
                    <button
                        onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}
                        className="w-12 h-12 bg-white dark:bg-slate-800/40 border border-slate-200 dark:border-slate-800 rounded-2xl flex items-center justify-center text-slate-500 dark:text-slate-400 hover:text-groo-600 dark:hover:text-white transition-all shadow-lg dark:shadow-none"
                    >
                        {theme === 'dark' ? <Sun className="w-5 h-5" /> : <Moon className="w-5 h-5" />}
                    </button>
                </div>

                <div className="w-full max-w-[440px] space-y-12">
                    <div className="space-y-4 lg:hidden text-center">
                        <div className="inline-flex items-center justify-center w-24 h-24 bg-white dark:bg-slate-900 rounded-2xl shadow-xl border border-slate-100 dark:border-slate-800 animate-bounce-slow">
                            <img src="/logo-icon.png" alt="Logo" className="w-16 h-16 object-contain" />
                        </div>
                        <h1 className="text-3xl font-black text-slate-900 dark:text-white tracking-tighter uppercase">그루</h1>
                    </div>

                    <div className="hidden lg:block space-y-4">
                        <div className="inline-flex items-center gap-2 px-3 py-1 bg-[var(--groo-seed-bg-brand-weak)] dark:bg-[var(--groo-seed-bg-brand-weak)] border border-[var(--groo-seed-stroke-brand-weak)] rounded-full">
                            <ShieldCheck className="w-3.5 h-3.5 text-[var(--groo-seed-fg-brand-contrast)]" />
                            <span className="text-[10px] font-black text-[var(--groo-seed-fg-brand-contrast)] uppercase tracking-wider">보안 로그인 세션</span>
                        </div>
                        <h1 className="text-5xl font-black text-slate-900 dark:text-white tracking-tighter">로그인</h1>
                        <p className="text-slate-500 dark:text-slate-500 font-bold text-base tracking-tight leading-relaxed">준비된 관리자 계정으로 <br />안전하게 시스템에 접속하세요.</p>
                    </div>

                    <div className="bg-white/80 dark:bg-[#111827]/60 backdrop-blur-2xl p-8 sm:p-10 rounded-3xl border border-white dark:border-slate-800/80 shadow-2xl dark:shadow-none">
                        <form onSubmit={handleLogin} className="space-y-8">
                            {error && (
                                <div className="p-4 bg-red-50 dark:bg-red-500/10 border border-red-100 dark:border-red-500/20 rounded-2xl text-red-600 dark:text-red-400 text-xs font-black text-center flex items-center justify-center gap-2 animate-shake">
                                    <ShieldCheck className="w-4 h-4" />
                                    {error}
                                </div>
                            )}

                            <div className="space-y-6">
                                <div className="space-y-2.5">
                                    <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">관리자 이메일 계정</label>
                                    <div className="relative group">
                                        <Mail className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                                        <input
                                            type="email"
                                            required
                                            value={email}
                                            onChange={(e) => setEmail(e.target.value)}
                                            className="w-full pl-14 pr-6 py-4.5 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-2 focus:ring-[var(--groo-seed-bg-brand-weak)] text-slate-900 dark:text-white font-bold placeholder:text-slate-300 dark:placeholder:text-slate-700 transition-all text-sm"
                                            placeholder="admin@gracenote.com"
                                        />
                                    </div>
                                </div>

                                <div className="space-y-2.5">
                                    <div className="flex items-center justify-between ml-1">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em]">보안 비밀번호</label>
                                        <button
                                            type="button"
                                            onClick={() => setShowForgotModal(true)}
                                            className="text-[10px] font-black text-groo-600 dark:text-groo-400 hover:underline uppercase tracking-widest"
                                        >
                                            비밀번호 찾기
                                        </button>
                                    </div>
                                    <div className="relative group">
                                        <Lock className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-[var(--groo-seed-fg-brand-contrast)] transition-colors" />
                                        <input
                                            type={showPassword ? 'text' : 'password'}
                                            required
                                            value={password}
                                            onChange={(e) => setPassword(e.target.value)}
                                            className="w-full pl-14 pr-14 py-4.5 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-[var(--groo-seed-stroke-brand-solid)] focus:ring-2 focus:ring-[var(--groo-seed-bg-brand-weak)] text-slate-900 dark:text-white font-bold placeholder:text-slate-300 dark:placeholder:text-slate-700 transition-colors text-sm"
                                            placeholder="••••••••"
                                        />
                                        <button
                                            type="button"
                                            aria-label={showPassword ? '비밀번호 숨기기' : '비밀번호 보기'}
                                            aria-pressed={showPassword}
                                            onClick={() => setShowPassword((current) => !current)}
                                            className="absolute right-3 top-1/2 flex h-10 w-10 -translate-y-1/2 cursor-pointer items-center justify-center rounded-xl border-0 text-slate-400 transition-colors hover:bg-slate-100 hover:text-groo-600 focus:outline-none focus:ring-0 focus-visible:outline-none focus-visible:ring-0 dark:text-slate-600 dark:hover:bg-slate-800 dark:hover:text-groo-400"
                                        >
                                            {showPassword ? <EyeOff className="h-5 w-5" /> : <Eye className="h-5 w-5" />}
                                        </button>
                                    </div>
                                </div>
                            </div>

                            <button
                                type="submit"
                                data-groo-variant="brandSolid"
                                data-groo-loading={loading ? "true" : undefined}
                                disabled={loading}
                                className="w-full relative group overflow-hidden rounded-2xl"
                            >
                                <div data-groo-surface className="absolute inset-0 bg-gradient-to-r from-groo-600 to-groo-600 group-hover:scale-105 transition-transform duration-500" />
                                <div data-groo-label className="relative h-14 sm:h-16 flex items-center justify-center gap-3 text-white font-black text-lg uppercase tracking-widest">
                                    {loading ? (
                                        <Loader2 className="w-6 h-6 animate-spin" />
                                    ) : (
                                        <>
                                            로그인
                                            <ArrowRight className="w-5 h-5 group-hover:translate-x-1.5 transition-transform" />
                                        </>
                                    )}
                                </div>
                            </button>
                        </form>

                        <div className="mt-8">
                            <AdminSocialAuthButtons disabled={loading} onError={setError} />
                        </div>

                        <div className="mt-10 pt-8 border-t border-slate-100 dark:border-slate-800/60 text-center">
                            <p className="text-xs font-bold text-slate-500 dark:text-slate-500 mb-4">아직 관리자 계정이 없으신가요?</p>
                            <Link
                                href="/register"
                                className="inline-flex items-center gap-2 text-xs font-black text-groo-600 dark:text-groo-400 hover:text-groo-700 dark:hover:text-groo-300 transition-colors uppercase tracking-widest group"
                            >
                                관리자 권한 신청하기
                                <ArrowRight className="w-3.5 h-3.5 group-hover:translate-x-1 transition-transform" />
                            </Link>
                        </div>
                    </div>

                    <p className="text-center text-[10px] sm:text-[11px] font-bold text-slate-400 dark:text-slate-500 uppercase tracking-widest leading-relaxed">
                        © 2025 그루 Admin System. All Rights Reserved.
                    </p>
                </div>
            </div>

            {/* Forgot Password Modal */}
            {showForgotModal && (
                <Modal
                    isOpen={showForgotModal}
                    onClose={closeForgotModal}
                    title="비밀번호 찾기"
                    subtitle="Password Reset"
                    maxWidth="md"
                    contentClassName="p-0"
                >
                    <p className="border-b border-slate-100 px-6 py-4 text-sm leading-6 text-slate-500 dark:border-slate-800 dark:text-slate-400">가입하신 이메일 주소를 입력하시면<br />비밀번호 재설정 링크를 보내드립니다.</p>

                    <form onSubmit={handleForgotPassword} className="space-y-4 p-6">
                            <div className="space-y-2">
                                <label className="text-[10px] font-bold text-slate-400 uppercase tracking-widest">이메일 주소</label>
                                <input
                                    type="email"
                                    required
                                    value={forgotEmail}
                                    onChange={(e) => setForgotEmail(e.target.value)}
                                    className="w-full px-4 py-3 bg-slate-50 dark:bg-slate-800 border border-slate-200 dark:border-slate-700 rounded-xl focus:outline-none focus:ring-2 focus:ring-teal-500/50"
                                    placeholder="admin@gracenote.com"
                                />
                            </div>

                            {forgotMessage && (
                                <div className={`p-3 rounded-lg text-xs font-bold ${forgotMessage.startsWith('오류') ? 'bg-red-50 text-red-600' : 'bg-green-50 text-green-600'}`}>
                                    {forgotMessage}
                                </div>
                            )}

                            <div className="flex gap-3 pt-4">
                                <button
                                    type="button"
                                    onClick={closeForgotModal}
                                    disabled={forgotLoading}
                                    className="flex-1 py-3 bg-slate-100 dark:bg-slate-800 text-slate-600 dark:text-slate-300 rounded-xl font-bold text-sm hover:bg-slate-200 dark:hover:bg-slate-700 transition-colors"
                                >
                                    취소
                                </button>
                                <button data-groo-variant="neutralSolid"
                                    type="submit"
                                    disabled={forgotLoading}
                                    className="flex-1 py-3 bg-groo-600 text-white rounded-xl font-bold text-sm hover:bg-groo-500 transition-colors flex items-center justify-center gap-2"
                                >
                                    {forgotLoading && <Loader2 className="w-4 h-4 animate-spin" />}
                                    이메일 발송
                                </button>
                            </div>
                        </form>
                </Modal>
            )}
        </div>
    );
}
