import Link from 'next/link';

export default function LicensesPage() {
    return <article className="mx-auto max-w-3xl px-6 py-12 text-slate-800 dark:text-slate-200">
        <Link href="/legal/terms" className="text-groo-600 underline">서비스 안내</Link>
        <h1 className="mt-6 text-3xl font-bold">오픈소스 라이선스</h1>
        <p className="mt-4 leading-7">그루에 사용한 오픈소스 소프트웨어와 글꼴의 라이선스 및 저작권 고지를 확인할 수 있습니다.</p>
        <a href="/third-party-notices.txt" className="mt-6 inline-block text-groo-600 underline">라이선스·저작권 고지 원문 보기</a>
        <p className="mt-4 text-sm leading-6 text-slate-500">고지에는 관리자 웹의 개발·빌드 도구도 포함됩니다. 그루의 이용약관과 각 소프트웨어의 라이선스는 별도입니다.</p>
    </article>;
}
