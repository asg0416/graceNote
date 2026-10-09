import Link from 'next/link';
import PolicyConsentGate from '@/components/PolicyConsentGate';
export default function ConsentSettingsPage() {
    return <><div className="mx-auto max-w-xl px-6 pt-8"><Link href="/profile" className="text-sm underline">내 프로필로 돌아가기</Link></div><PolicyConsentGate review>{null}</PolicyConsentGate></>;
}
