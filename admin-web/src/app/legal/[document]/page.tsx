import Link from 'next/link';
import { notFound } from 'next/navigation';
import { isLegalDocumentKey, servicePolicy } from '@/lib/servicePolicy';

export function generateStaticParams() {
    return Object.keys(servicePolicy.documents).map(document => ({ document }));
}
export default async function LegalPage({ params }: { params: Promise<{ document: string }> }) {
    const { document } = await params;
    if (!isLegalDocumentKey(document)) notFound();
    const content = servicePolicy.documents[document];
    return <article className="mx-auto max-w-3xl px-6 py-12 text-slate-800 dark:text-slate-200">
        <Link href="/login" className="font-bold text-groo-600">그루</Link>
        <h1 className="mt-6 text-3xl font-bold">{content.title}</h1>
        <p className="mt-3 leading-7">{content.summary}</p>
        {document === 'deletion' && <Link href="/account-deletion" className="mt-4 inline-block text-groo-600 underline">계정 삭제 요청·진행 상태</Link>}
        <p className="mt-3 text-sm text-slate-500">버전 {servicePolicy.version} · {servicePolicy.effectiveDate || '시행일 미확정'}</p>
        {!servicePolicy.publicationReady && <aside className="my-6 rounded-2xl border border-groo-200 bg-groo-50 p-5 leading-7 dark:border-groo-800 dark:bg-slate-800">{servicePolicy.draftNotice}</aside>}
        <section aria-label="운영 안내" className="my-6 rounded-2xl bg-white p-5 leading-7 dark:bg-slate-900">
            <p>운영자: {servicePolicy.operatorName}</p>
            <p>개인정보 문의 담당: {servicePolicy.privacyOfficer}</p>
            <p>문의: {servicePolicy.supportEmail ? <a href={`mailto:${servicePolicy.supportEmail}`} className="underline">{servicePolicy.supportEmail}</a> : '문의 이메일 준비 중'}</p>
        </section>
        <nav aria-label="서비스 정책" className="flex flex-wrap gap-4 border-y border-slate-200 py-4 text-sm dark:border-slate-700">
            {Object.entries(servicePolicy.documents).map(([key, doc]) => <Link key={key} href={`/legal/${key}`} aria-current={key === document ? 'page' : undefined} className="underline underline-offset-4">{doc.title}</Link>)}
            <Link href="/legal/licenses" className="underline underline-offset-4">오픈소스 라이선스</Link>
        </nav>
        {content.sections.map(section => <section key={section.title} className="mt-9">
            <h2 className="text-xl font-bold">{section.title}</h2>
            {section.paragraphs.map((paragraph, index) => <p key={index} className="mt-3 whitespace-pre-line leading-8">{paragraph}</p>)}
        </section>)}
    </article>;
}
