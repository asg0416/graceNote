'use client';

import { useState, useEffect, useRef } from 'react';
import { supabase } from '@/lib/supabase';
import { useRouter } from 'next/navigation';
import { Church, Mail, Lock, Loader2, ArrowRight, User, ShieldCheck, Moon, Sun, ChevronLeft, RefreshCw } from 'lucide-react';
import { useTheme } from 'next-themes';
import Link from 'next/link';
import AdminSocialAuthButtons from '@/components/AdminSocialAuthButtons';

export default function RegisterPage() {
    const [fullName, setFullName] = useState('');
    const [email, setEmail] = useState('');
    const [password, setPassword] = useState('');
    const [confirmPassword, setConfirmPassword] = useState('');
    const [phone, setPhone] = useState('');
    const [selectedChurchId, setSelectedChurchId] = useState('');
    const [selectedDepartmentId, setSelectedDepartmentId] = useState('');
    const [churches, setChurches] = useState<{ id: string; name: string }[]>([]);
    const [departments, setDepartments] = useState<{ id: string; name: string }[]>([]);
    const [loading, setLoading] = useState(false);
    const [ageConfirmed, setAgeConfirmed] = useState(false);
    const [termsAccepted, setTermsAccepted] = useState(false);
    const [privacyAccepted, setPrivacyAccepted] = useState(false);
    const [fetchingChurches, setFetchingChurches] = useState(true);
    const [fetchingDepartments, setFetchingDepartments] = useState(false);
    const [error, setError] = useState<string | null>(null);
    const [otpSent, setOtpSent] = useState(false);
    const [otpCode, setOtpCode] = useState('');
    const [devOtpCode, setDevOtpCode] = useState<string | null>(null);
    const [resendCooldown, setResendCooldown] = useState(0);

    // Password validation states
    const [passwordChecks, setPasswordChecks] = useState({
        minLength: false,
        uppercase: false,
        lowercase: false,
        digit: false,
        specialChar: false,
    });

    useEffect(() => {
        setPasswordChecks({
            minLength: password.length >= 6,
            uppercase: /[A-Z]/.test(password),
            lowercase: /[a-z]/.test(password),
            digit: /[0-9]/.test(password),
            specialChar: /[!@#$%^&*(),.?":{}|<>]/.test(password),
        });
    }, [password]);

    useEffect(() => {
        let timer: NodeJS.Timeout;
        if (resendCooldown > 0) {
            timer = setInterval(() => {
                setResendCooldown((prev) => prev - 1);
            }, 1000);
        }
        return () => clearInterval(timer);
    }, [resendCooldown]);

    const isPasswordValid = Object.values(passwordChecks).every(Boolean);

    const { theme, setTheme } = useTheme();
    const router = useRouter();
    const otpInputRef = useRef<HTMLInputElement>(null);
    const isDevOtpMode =
        process.env.NODE_ENV !== 'production' &&
        (process.env.NEXT_PUBLIC_SUPABASE_URL || '').includes('eftdf');

    useEffect(() => {
        const fetchChurches = async () => {
            try {
                const { data, error } = await supabase
                    .from('public_church_list')
                    .select('id, name')
                    .order('name');
                if (error) throw error;
                setChurches(data || []);
            } catch (err) {
                console.error('Error fetching churches:', err);
            } finally {
                setFetchingChurches(false);
            }
        };
        fetchChurches();
    }, []);

    useEffect(() => {
        const fetchDepartments = async () => {
            if (!selectedChurchId) {
                setDepartments([]);
                setSelectedDepartmentId('');
                return;
            }

            setFetchingDepartments(true);
            try {
                const { data, error } = await supabase
                    .from('public_department_list')
                    .select('id, name')
                    .eq('church_id', selectedChurchId)
                    .order('name');
                if (error) throw error;
                setDepartments(data || []);
            } catch (err) {
                console.error('Error fetching departments:', err);
            } finally {
                setFetchingDepartments(false);
            }
        };
        fetchDepartments();
    }, [selectedChurchId]);

    const handleRegister = async (e: React.FormEvent) => {
        e.preventDefault();
        if (!ageConfirmed || !termsAccepted || !privacyAccepted) { setError('만 14세 이상 확인과 필수 동의를 완료해 주세요.'); return; }
        setLoading(true);
        setError(null);

        if (password !== confirmPassword) {
            setError('비밀번호가 일치하지 않습니다.');
            setLoading(false);
            return;
        }

        if (!isPasswordValid) {
            setError('비밀번호 보안 규칙을 모두 충족해야 합니다.');
            setLoading(false);
            return;
        }

        if (!selectedChurchId) {
            setError('관리할 교회를 선택해 주세요.');
            setLoading(false);
            return;
        }

        if (!selectedDepartmentId) {
            setError('관리할 부서를 선택해 주세요.');
            setLoading(false);
            return;
        }

        const sanitizedPhone = phone.replace(/[^0-9]/g, '');

        if (!sanitizedPhone || sanitizedPhone.length < 10) {
            setError('올바른 휴대폰 번호를 입력해 주세요.');
            setLoading(false);
            return;
        }

        try {
            // Account lookup follows phone ownership verification in the upgrade flow.
            const metadata = {
                full_name: fullName,
                role_request: 'admin',
                church_id: selectedChurchId,
                department_id: selectedDepartmentId,
                phone: sanitizedPhone,
            };

            if (isDevOtpMode) {
                const { data, error: devOtpError } = await supabase.functions.invoke('dev-auth-signup-otp', {
                    body: {
                        email,
                        password,
                        metadata,
                    },
                });

                if (devOtpError) throw devOtpError;
                if (data?.error) throw new Error(data.error);

                setDevOtpCode(typeof data?.email_otp === 'string' ? data.email_otp : null);
                setOtpSent(true);
                setOtpCode('');
                setResendCooldown(60);
            } else {
                const { data, error: signUpError } = await supabase.auth.signUp({
                    email,
                    password,
                    options: {
                        data: metadata,
                    }
                });

                if (signUpError) throw signUpError;

                if (data.user) {
                    setDevOtpCode(null);
                    setOtpSent(true);
                    setOtpCode('');
                    setResendCooldown(60);
                }
            }
        } catch (err) {
            const error = err as { message: string };
            const msg = error.message;
            if (msg.includes('User already registered') || msg.includes('already been registered')) {
                setError('이미 가입된 계정입니다. 로그인 후 관리자 권한을 신청해 주세요.');
            } else {
                setError(msg);
            }
        } finally {
            setLoading(false);
        }
    };

    const handleResendOTP = async () => {
        if (resendCooldown > 0) return;

        setError(null);
        setLoading(true);
        try {
            if (isDevOtpMode) {
                const { data, error: devOtpError } = await supabase.functions.invoke('dev-auth-signup-otp', {
                    body: {
                        email,
                        password,
                        metadata: {
                            full_name: fullName,
                            role_request: 'admin',
                            church_id: selectedChurchId,
                            department_id: selectedDepartmentId,
                            phone: phone.replace(/[^0-9]/g, ''),
                        },
                    },
                });
                if (devOtpError) throw devOtpError;
                if (data?.error) throw new Error(data.error);
                setDevOtpCode(typeof data?.email_otp === 'string' ? data.email_otp : null);
            } else {
                const { error: resendError } = await supabase.auth.resend({
                    type: 'signup',
                    email: email
                });
                if (resendError) throw resendError;
            }
            setResendCooldown(60);
        } catch (err) {
            const error = err as { message: string };
            setError(error.message || '인증 번호 재발송 중 오류가 발생했습니다.');
        } finally {
            setLoading(false);
        }
    };

    const handleVerifyOTP = async (e: React.FormEvent) => {
        e.preventDefault();
        const trimmedOtp = otpCode.replace(/[^0-9]/g, '');

        if (trimmedOtp.length !== 6) {
            setError('이메일로 받은 인증 번호 6자리를 입력해 주세요.');
            return;
        }

        setError(null);
        setLoading(true);

        try {
            const { error: verifyError } = await supabase.auth.verifyOtp({
                email,
                token: trimmedOtp,
                type: 'signup',
            });

            if (verifyError) throw verifyError;

            await supabase.auth.signOut();
            router.push('/register/success');
        } catch (err) {
            const error = err as { message?: string };
            const msg = error.message || '인증 번호 확인 중 오류가 발생했습니다.';
            if (msg.toLowerCase().includes('token')) {
                setError('인증 번호가 올바르지 않거나 만료되었습니다. 다시 확인해 주세요.');
            } else {
                setError(msg);
            }
        } finally {
            setLoading(false);
        }
    };

    return (
        <div className="min-h-screen flex flex-col lg:flex-row bg-slate-50 dark:bg-[#0a0f1d] transition-colors duration-500 overflow-hidden">
            <div className="hidden lg:flex lg:w-1/2 relative bg-groo-600 items-center justify-center p-20 overflow-hidden">
                <div className="absolute inset-0 bg-gradient-to-br from-groo-600 via-groo-700 to-groo-800" />
                <div className="absolute top-[-10%] left-[-10%] w-[500px] h-[500px] bg-white/10 rounded-full blur-[100px]" />
                <div className="absolute bottom-[-10%] right-[-10%] w-[400px] h-[400px] bg-groo-400/20 rounded-full blur-[80px]" />

                <div className="relative z-10 max-w-lg space-y-8">
                    <div className="w-24 h-24 bg-white/20 backdrop-blur-xl rounded-2xl flex items-center justify-center shadow-2xl border border-white/30">
                        <Church className="w-12 h-12 text-white" />
                    </div>
                    <div className="space-y-4">
                        <h2 className="text-5xl font-black text-white leading-tight tracking-tighter uppercase">
                            성장을 돕는 <br />
                            <span className="text-groo-200">커뮤니티 파트너</span>
                        </h2>
                        <p className="text-groo-100/70 text-lg font-medium leading-relaxed">
                            그루 관리자 시스템은 성도 관리부터 조 편성까지, 교회의 모든 효율을 극대화하는 스마트 솔루션입니다.
                        </p>
                    </div>
                    <div className="grid grid-cols-2 gap-6 pt-10">
                        <div className="p-6 bg-white/5 backdrop-blur-lg border border-white/10 rounded-2xl">
                            <p className="text-white font-black text-2xl">99.9%</p>
                            <p className="text-groo-200/60 text-xs font-bold uppercase tracking-widest mt-1">Uptime SLA</p>
                        </div>
                        <div className="p-6 bg-white/5 backdrop-blur-lg border border-white/10 rounded-2xl">
                            <p className="text-white font-black text-2xl">24/7</p>
                            <p className="text-groo-200/60 text-xs font-bold uppercase tracking-widest mt-1">Security Monitoring</p>
                        </div>
                    </div>
                </div>
            </div>

            <div className="flex-1 flex items-center justify-center p-6 sm:p-12 relative">
                <div className="absolute top-8 right-8 flex items-center gap-4 z-20">
                    <button
                        onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}
                        className="w-12 h-12 bg-white dark:bg-slate-800/40 border border-slate-200 dark:border-slate-800 rounded-2xl flex items-center justify-center text-slate-500 dark:text-slate-400 hover:text-groo-600 dark:hover:text-white transition-all shadow-lg dark:shadow-none"
                    >
                        {theme === 'dark' ? <Sun className="w-5 h-5" /> : <Moon className="w-5 h-5" />}
                    </button>
                    <Link
                        href="/login"
                        className="flex items-center gap-2 text-xs font-black text-slate-400 dark:text-slate-500 hover:text-groo-600 dark:hover:text-groo-400 transition-colors uppercase tracking-widest"
                    >
                        <ChevronLeft className="w-4 h-4" /> 로그인으로 돌아가기
                    </Link>
                </div>

                <div className="w-full max-w-[480px] space-y-10 animate-in fade-in slide-in-from-right-8 duration-1000">
                    <div className="space-y-2 lg:hidden">
                        <div className="inline-flex items-center justify-center w-16 h-16 bg-groo-600 rounded-2xl shadow-xl shadow-groo-600/20 mb-2">
                            <Church className="w-8 h-8 text-white" />
                        </div>
                        <h1 className="text-3xl font-black text-slate-900 dark:text-white tracking-tighter">관리자 계정 신청</h1>
                    </div>

                    <div className="hidden lg:block space-y-2">
                        <h1 className="text-4xl font-black text-slate-900 dark:text-white tracking-tighter">{otpSent ? '인증 번호 입력' : '관리자 신청'}</h1>
                        <p className="text-slate-500 dark:text-slate-500 font-bold text-sm tracking-tight">
                            {otpSent ? '이메일로 받은 6자리 인증 번호를 입력해 주세요.' : '교회 운영을 위한 관리자 권한을 신청합니다.'}
                        </p>
                    </div>

                    <div className="bg-white/80 dark:bg-[#111827]/60 backdrop-blur-2xl p-8 sm:p-10 rounded-3xl border border-white dark:border-slate-800/80 shadow-2xl dark:shadow-none relative">
                        {otpSent ? (
                            <div className="space-y-6">
                                {error && (
                                    <div className="p-4 bg-red-50 dark:bg-red-500/10 border border-red-100 dark:border-red-500/20 rounded-2xl text-red-600 dark:text-red-400 text-xs font-black text-center flex items-center justify-center gap-2">
                                        <ShieldCheck className="w-4 h-4" />
                                        {error}
                                    </div>
                                )}
                                <form onSubmit={handleVerifyOTP} className="rounded-3xl border border-groo-100 dark:border-groo-500/20 bg-groo-50/70 dark:bg-groo-500/10 p-6 space-y-5">
                                    <div className="w-14 h-14 rounded-2xl bg-groo-600 text-white flex items-center justify-center shadow-xl shadow-groo-600/20">
                                        <Mail className="w-7 h-7" />
                                    </div>
                                    <div className="space-y-2">
                                        <h2 className="text-xl font-black text-slate-900 dark:text-white tracking-tight">인증 번호를 보냈습니다</h2>
                                        <p className="text-sm font-bold leading-relaxed text-slate-500 dark:text-slate-400">
                                            <span className="text-groo-600 dark:text-groo-300">{email}</span> 메일함에서 6자리 인증 번호를 확인해 주세요.<br />
                                            인증이 완료되면 관리자 승인 대기 화면으로 이동합니다.
                                        </p>
                                    </div>
                                    <div className="space-y-3">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">이메일 인증 번호</label>
                                        <div
                                            role="button"
                                            tabIndex={0}
                                            onClick={() => otpInputRef.current?.focus()}
                                            onKeyDown={(event) => {
                                                if (event.key === 'Enter' || event.key === ' ') {
                                                    event.preventDefault();
                                                    otpInputRef.current?.focus();
                                                }
                                            }}
                                            className="relative"
                                        >
                                            <input
                                                ref={otpInputRef}
                                                type="text"
                                                inputMode="numeric"
                                                autoComplete="one-time-code"
                                                value={otpCode}
                                                onChange={(e) => setOtpCode(e.target.value.replace(/[^0-9]/g, '').slice(0, 6))}
                                                className="absolute inset-0 h-full w-full opacity-0"
                                                aria-label="이메일 인증 번호 6자리"
                                            />
                                            <div className="grid grid-cols-6 gap-2 sm:gap-3">
                                                {Array.from({ length: 6 }).map((_, index) => {
                                                    const char = otpCode[index] || '';
                                                    const isFocused = otpCode.length === index;
                                                    const isFilled = Boolean(char);

                                                    return (
                                                        <div
                                                            key={index}
                                                            className={`flex h-14 items-center justify-center rounded-2xl border bg-white text-xl font-black text-groo-600 shadow-sm transition-all dark:bg-slate-950/40 sm:h-16 sm:text-2xl ${
                                                                isFocused
                                                                    ? 'border-groo-500 ring-4 ring-groo-500/10'
                                                                    : isFilled
                                                                        ? 'border-groo-200 dark:border-groo-500/30'
                                                                        : 'border-slate-200 dark:border-slate-800'
                                                            }`}
                                                        >
                                                            {char}
                                                        </div>
                                                    );
                                                })}
                                            </div>
                                        </div>
                                    </div>
                                    <button data-groo-variant="neutralSolid"
                                        type="submit"
                                        disabled={loading || otpCode.length !== 6}
                                        className="w-full bg-groo-600 hover:bg-groo-500 text-white py-4 rounded-2xl font-black text-sm flex items-center justify-center gap-3 transition-all shadow-xl shadow-groo-600/20 active:scale-95 disabled:bg-slate-200 dark:disabled:bg-slate-800 disabled:text-slate-400 dark:disabled:text-slate-600"
                                    >
                                        {loading ? <Loader2 className="w-5 h-5 animate-spin" /> : '인증 완료'}
                                    </button>
                                    <div className="rounded-2xl bg-white/80 dark:bg-slate-950/30 border border-white dark:border-slate-800/80 p-4 text-xs font-bold text-slate-500 dark:text-slate-400 leading-relaxed">
                                        메일이 보이지 않으면 스팸함을 확인해 주세요. 인증 번호는 일정 시간이 지나면 만료됩니다.
                                    </div>
                                    {isDevOtpMode && devOtpCode && (
                                        <div className="rounded-2xl border border-amber-200 bg-amber-50 p-4 text-center dark:border-amber-500/20 dark:bg-amber-500/10">
                                            <p className="text-[10px] font-black uppercase tracking-[0.22em] text-amber-600 dark:text-amber-300">DEV ONLY EMAIL OTP</p>
                                            <p className="mt-2 text-3xl font-black tracking-[0.35em] text-slate-950 dark:text-white">{devOtpCode}</p>
                                            <p className="mt-2 text-[11px] font-bold text-amber-700 dark:text-amber-200">
                                                개발 서버에서만 표시됩니다. 운영 빌드에서는 노출되지 않습니다.
                                            </p>
                                        </div>
                                    )}
                                </form>

                                <div className="flex flex-col gap-4">
                                    <button
                                        type="button"
                                        onClick={handleResendOTP}
                                        disabled={loading || resendCooldown > 0}
                                        className="w-full py-4 rounded-2xl border border-slate-200 dark:border-slate-800 text-sm font-black text-slate-700 dark:text-slate-200 hover:border-groo-300 hover:text-groo-600 dark:hover:text-groo-300 transition-all disabled:text-slate-300 dark:disabled:text-slate-700 disabled:hover:border-slate-200 dark:disabled:hover:border-slate-800 flex items-center justify-center gap-2"
                                    >
                                        {loading ? <Loader2 className="w-4 h-4 animate-spin" /> : <RefreshCw className="w-4 h-4" />}
                                        {resendCooldown > 0 ? `인증 번호 재전송 (${resendCooldown}초)` : '인증 번호 다시 보내기'}
                                    </button>

                                    <button
                                        type="button"
                                        onClick={() => setOtpSent(false)}
                                        className="w-full text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest hover:text-groo-600 transition-colors"
                                    >
                                        이메일 주소 수정하기
                                    </button>
                                </div>
                            </div>
                        ) : (
                            <div className="space-y-8">
                                <AdminSocialAuthButtons
                                    disabled={loading}
                                    label="앱 소셜 계정으로 계속하기"
                                    onError={setError}
                                />

                                <form onSubmit={handleRegister} className="space-y-6">
                                {error && (
                                    <div className="space-y-4">
                                        <div className="p-4 bg-red-50 dark:bg-red-500/10 border border-red-100 dark:border-red-500/20 rounded-2xl text-red-600 dark:text-red-400 text-xs font-black text-center flex items-center justify-center gap-2">
                                            <ShieldCheck className="w-4 h-4" />
                                            {error}
                                        </div>
                                        {error.includes('이미 가입된 계정') && (
                                            <button
                                                type="button"
                                                onClick={() => router.push('/login')}
                                                className="w-full py-3 bg-groo-50 dark:bg-groo-500/10 text-groo-600 dark:text-groo-400 rounded-xl text-[11px] font-black uppercase tracking-wider hover:bg-groo-100 transition-all flex items-center justify-center gap-2"
                                            >
                                                해당 계정으로 로그인하여 신청하기
                                                <ArrowRight className="w-3 h-3" />
                                            </button>
                                        )}
                                    </div>
                                )}

                                <div className="space-y-5">
                                    <div className="space-y-2">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">관리자 성함</label>
                                        <div className="relative group">
                                            <User className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors" />
                                            <input
                                                type="text"
                                                required
                                                value={fullName}
                                                onChange={(e) => setFullName(e.target.value)}
                                                className="w-full pl-14 pr-6 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold placeholder:text-slate-300 dark:placeholder:text-slate-700 transition-all text-sm"
                                                placeholder="홍길동"
                                            />
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">관리자 이메일 주소</label>
                                        <div className="relative group">
                                            <Mail className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors" />
                                            <input
                                                type="email"
                                                required
                                                value={email}
                                                onChange={(e) => setEmail(e.target.value)}
                                                className="w-full pl-14 pr-6 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold placeholder:text-slate-300 dark:placeholder:text-slate-700 transition-all text-sm"
                                                placeholder="admin@church.com"
                                            />
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">휴대폰 번호 (앱 본인 인증용)</label>
                                        <div className="relative group">
                                            <Lock className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors" />
                                            <input
                                                type="tel"
                                                required
                                                value={phone}
                                                onChange={(e) => setPhone(e.target.value.replace(/[^0-9]/g, ''))}
                                                className="w-full pl-14 pr-6 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold placeholder:text-slate-300 dark:placeholder:text-slate-700 transition-all text-sm"
                                                placeholder="01012345678"
                                            />
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">관리 대상 교회</label>
                                        <div className="relative group">
                                            <Church className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors pointer-events-none" />
                                            <select
                                                required
                                                value={selectedChurchId}
                                                onChange={(e) => setSelectedChurchId(e.target.value)}
                                                disabled={fetchingChurches}
                                                className="w-full pl-14 pr-10 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold appearance-none transition-all text-sm"
                                            >
                                                <option value="" disabled>{fetchingChurches ? '로딩 중...' : '소속 교회를 선택해 주세요'}</option>
                                                {churches.map((church) => (
                                                    <option key={church.id} value={church.id}>{church.name}</option>
                                                ))}
                                            </select>
                                            <div className="absolute right-5 top-1/2 -translate-y-1/2 pointer-events-none border-l pl-3 border-slate-200 dark:border-slate-700 flex items-center justify-center">
                                                <div className="w-1.5 h-1.5 rounded-full bg-slate-400 group-hover:bg-groo-500" />
                                            </div>
                                        </div>
                                    </div>

                                    <div className="space-y-2">
                                        <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">관리 대상 부서</label>
                                        <div className="relative group">
                                            <ShieldCheck className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors pointer-events-none" />
                                            <select
                                                required
                                                value={selectedDepartmentId}
                                                onChange={(e) => setSelectedDepartmentId(e.target.value)}
                                                disabled={!selectedChurchId || fetchingDepartments}
                                                className="w-full pl-14 pr-10 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold appearance-none transition-all text-sm disabled:opacity-50"
                                            >
                                                <option value="" disabled>{!selectedChurchId ? '교회를 먼저 선택해 주세요' : fetchingDepartments ? '로딩 중...' : '관리할 부서를 선택해 주세요'}</option>
                                                {departments.map((dept) => (
                                                    <option key={dept.id} value={dept.id}>{dept.name}</option>
                                                ))}
                                            </select>
                                            <div className="absolute right-5 top-1/2 -translate-y-1/2 pointer-events-none border-l pl-3 border-slate-200 dark:border-slate-700 flex items-center justify-center">
                                                <div className="w-1.5 h-1.5 rounded-full bg-slate-400 group-hover:bg-groo-500" />
                                            </div>
                                        </div>
                                    </div>

                                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-4">
                                        <div className="space-y-2">
                                            <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">비밀번호 설정</label>
                                            <div className="relative group">
                                                <Lock className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors" />
                                                <input
                                                    type="password"
                                                    required
                                                    value={password}
                                                    onChange={(e) => setPassword(e.target.value)}
                                                    className="w-full pl-14 pr-6 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold placeholder:text-slate-300 transition-all text-sm"
                                                    placeholder="••••••••"
                                                />
                                            </div>
                                        </div>
                                        <div className="space-y-2">
                                            <label className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-[0.2em] ml-1">비밀번호 재확인</label>
                                            <div className="relative group">
                                                <Lock className="absolute left-5 top-1/2 -translate-y-1/2 w-5 h-5 text-slate-400 dark:text-slate-600 group-focus-within:text-teal-600 dark:group-focus-within:text-teal-400 transition-colors" />
                                                <input
                                                    type="password"
                                                    required
                                                    value={confirmPassword}
                                                    onChange={(e) => setConfirmPassword(e.target.value)}
                                                    className="w-full pl-14 pr-6 py-4 bg-slate-50 dark:bg-slate-900/50 border border-slate-200 dark:border-slate-800/60 rounded-2xl focus:outline-none focus:border-teal-500/50 text-slate-900 dark:text-white font-bold placeholder:text-slate-300 transition-all text-sm"
                                                    placeholder="••••••••"
                                                />
                                            </div>
                                        </div>
                                    </div>

                                    {/* Password Requirements Checklist */}
                                    <div className="p-5 bg-slate-50 dark:bg-slate-900/30 rounded-2xl border border-slate-100 dark:border-slate-800/40 space-y-3">
                                        <h4 className="text-[10px] font-black text-slate-400 dark:text-slate-500 uppercase tracking-widest flex items-center gap-2">
                                            <ShieldCheck className="w-3 h-3" />
                                            비밀번호 보안 규칙
                                        </h4>
                                        <div className="grid grid-cols-2 gap-x-4 gap-y-2">
                                            <PasswordRequirementItem label="6자 이상" met={passwordChecks.minLength} />
                                            <PasswordRequirementItem label="대문자 포함" met={passwordChecks.uppercase} />
                                            <PasswordRequirementItem label="소문자 포함" met={passwordChecks.lowercase} />
                                            <PasswordRequirementItem label="숫자 포함" met={passwordChecks.digit} />
                                            <PasswordRequirementItem label="특수문자 포함" met={passwordChecks.specialChar} />
                                        </div>
                                    </div>
                                </div>

                                <fieldset disabled={loading} className="space-y-3 text-sm leading-6">
                                    <label className="flex gap-3"><input type="checkbox" checked={ageConfirmed} onChange={e => setAgeConfirmed(e.target.checked)} className="accent-groo-600" />[필수] 만 14세 이상입니다.</label>
                                    <label className="flex gap-3"><input type="checkbox" checked={termsAccepted} onChange={e => setTermsAccepted(e.target.checked)} className="accent-groo-600" />[필수] 이용약관에 동의합니다.</label>
                                    <label className="flex gap-3"><input type="checkbox" checked={privacyAccepted} onChange={e => setPrivacyAccepted(e.target.checked)} className="accent-groo-600" />[필수] 개인정보 수집·이용에 동의합니다.</label>
                                    <div className="flex gap-4 underline"><a href="/legal/terms" target="_blank" rel="noreferrer">이용약관 읽기</a><a href="/legal/privacy" target="_blank" rel="noreferrer">개인정보처리방침 읽기</a></div>
                                </fieldset>
                                <button data-groo-variant="neutralSolid"
                                    type="submit"
                                    disabled={loading || !isPasswordValid || !ageConfirmed || !termsAccepted || !privacyAccepted}
                                    className="w-full bg-groo-600 hover:bg-groo-500 text-white py-5 rounded-2xl font-black text-sm flex items-center justify-center gap-3 transition-all shadow-xl shadow-groo-600/20 active:scale-95 disabled:bg-slate-200 dark:disabled:bg-slate-800 disabled:text-slate-400 dark:disabled:text-slate-600"
                                >
                                    {loading ? (
                                        <Loader2 className="w-5 h-5 animate-spin" />
                                    ) : (
                                        <>
                                            신청 완료 및 검토 요청
                                            <ArrowRight className="w-4 h-4" />
                                        </>
                                    )}
                                </button>
                                </form>
                            </div>
                        )}
                    </div>

                    <p className="text-center text-[10px] sm:text-[11px] font-bold text-slate-400 dark:text-slate-600 uppercase tracking-widest leading-relaxed">
                        만 14세 이상만 직접 가입할 수 있습니다. 동의 항목을 각각 확인해 주세요.
                    </p>
                </div>
            </div>
        </div>
    );
}

function PasswordRequirementItem({ label, met }: { label: string; met: boolean }) {
    return (
        <div className={`flex items-center gap-2 transition-all duration-300 ${met ? 'opacity-100' : 'opacity-40'}`}>
            <div className={`w-3.5 h-3.5 rounded-full flex items-center justify-center transition-all ${met ? 'bg-emerald-500 rotate-0' : 'bg-slate-300 dark:bg-slate-700 rotate-90'}`}>
                {met && <ShieldCheck className="w-2 h-2 text-white" />}
            </div>
            <span className={`text-[10px] font-black tracking-tight ${met ? 'text-emerald-600 dark:text-emerald-400' : 'text-slate-400 dark:text-slate-600'}`}>
                {label}
            </span>
        </div>
    );
}
