# 관리자 의존성 취약점 처리 결과

2026-09-08. 최초 npm 진단 19개 → SheetJS 교체 후 18개 → Next 및 호환 의존성 갱신 후 **0개**. 이 결과는 해당 시점의 알려진 npm 패키지 진단이며 서비스 전체 보안 감사 완료를 뜻하지 않는다.

## 변경과 검증

- next: 16.3.4
- eslint-config-next: 16.3.4
- dompurify: 3.4.15
- @tiptap/core: 3.31.3
- @tiptap/pm: 3.31.3
- xlsx: 0.20.3

Next.js는 공식 16 계열 16.3.4와 일치하는 ESLint 설정으로 교체했다. 나머지는 사전 dry-run으로 확인한 현재 선언 범위 내 업데이트이며 강제 메이저 업그레이드나 설치 스크립트 실행은 하지 않았다. SheetJS는 공식 CDN 0.20.3과 잠금파일의 무결성 해시를 사용한다.

관리자 109개 시험·출시 빌드 통과. 실제 RichTextEditor를 데이터 저장이 없는 임시 로컬 화면에서 열어 한글, 체크 목록, 굵게, undo/redo와 출력 HTML을 확인했다. 임시 화면은 제거했다. 공개 라이선스 페이지도 새 버전에서 렌더링을 확인했다. UI 자동화의 첫 paragraph 입력 대상은 실패하여 실제 contenteditable 컨테이너를 확인한 뒤 재검증했다.

다음은 전체 관리자 로그인·권한별 저장/복구·기기 통합 회귀와 최종 배포 환경의 재현 설치다. 편집기 독립 시험이 실제 공지 발행이나 모든 저장 흐름까지 검증한 것은 아니다. 원격 push·배포·실사용자 발송은 하지 않았다.

## 증거

- `evidence/admin-npm-audit-before-20260908.json`: 최초 19개.
- `evidence/admin-npm-audit-after-xlsx-20260908.json`: SheetJS 교체 후 18개.
- `evidence/admin-audit-fix-plan-20260908.json` 및 `.log`: 사전 계획.
- `evidence/admin-audit-fix-result-20260908.json`: 수정 후 진단 0개.
- `evidence/admin-build-security-deps-20260908.log`, `evidence/admin-tests-security-deps-20260908.log`: 빌드·시험.
- `evidence/admin-security-deps-verification-20260908.json`: 버전·잠금파일 해시·브라우저 검증 범위.

공식 근거: [Next.js 16 업그레이드 안내](https://nextjs.org/docs/app/guides/upgrading/version-16), [16.3.4 릴리스](https://github.com/vercel/next.js/releases/tag/v16.3.4), [SheetJS 공식 설치](https://docs.sheetjs.com/docs/getting-started/installation/nodejs/).
