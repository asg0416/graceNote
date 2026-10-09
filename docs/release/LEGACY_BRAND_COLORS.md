# 레거시 보라색 후속 점검

## 추가 요청 반영 — 2026-09-07

사용자가 차트·포커스·분류 표시의 보라색도 주황색과 어울리는 색으로 변경하도록 추가 지시했다. 아래의 이전 보존 방침보다 이 지시가 우선한다. 브랜드 주황색과 중립 CTA는 유지하고, 남은 보라색 계열을 청록·하늘색 등으로 변경했다. 기존 의미색의 이름·상태·차트 데이터는 유지했다.

DB에 저장된 기존 조·부서 보라색은 앱과 관리자 화면에서 공통 규칙으로 변환한다. 저장된 색상과 과거 조편성 데이터를 일괄 덮어쓰지 않는다. Flutter는 `AppTheme.displayGroupColor`, 관리자는 `displayBrandColor`를 사용한다. 거의 회색인 색·기존 주황·성공색·투명도는 유지한다. 이 청록 보조색은 사용자 추가 요청에 따른 프로젝트 팔레트이며 SEED 공식 토큰이라고 부르지 않는다.

Android에 설치해 기존 출석·기도 기록과 통계를 확인했다. 최종 APK의 설치 결과는 `evidence/android-brand-build.json`으로 관리한다. 아래 설치 대기는 이전 차수 기록이다.

---

2026-09-07. 로컬 dev 작업이며 운영 배포·DB 변경은 하지 않았다.

## 수정 범위

- Flutter: 출석 전체 선택, 달력의 비활성 날짜, 기도소식 탭, 시즌 표시, 조원 관리·통계 요약 그라데이션, 개발 안내 배너의 고정 보라색을 공통 브랜드 색으로 연결했다. Material 자동 생성 색상표의 보라색 시드도 중립색으로 변경했다.
- 관리자: 화면·컴포넌트 37개 파일의 브랜드용 색상 클래스 857개와 슬라이드 미리보기·편집기 체크 표시의 직접 지정 색상을 정리했다. 기존 저장 버튼의 neutralSolid 역할을 유지했다.
- 관리자 색상 단계는 키트의 SEED carrot 스냅샷을 사용한다. 기존 `dark:` 클래스가 밝고 어두운 단계를 선택하므로 이 단계표는 고정 값으로 정의했다. 테마에 따라 다시 반전되는 팔레트 변수를 연결하면 다크 모드 글자가 어두워지는 문제가 있었다. 버튼의 의미 토큰은 기존 테마 연동을 유지한다.
- 레이아웃, 치수, 폰트, 이벤트, 데이터 처리 로직은 이번 색상 작업에서 변경하지 않았다. 관리자 37개 파일의 수정 전 사본과 색상 선언을 제외한 소스가 같은지 비교했다.

## 의도적으로 유지한 보라색

키트 구현 계약에 따라 키보드 포커스, 출석·설문 차트, 그룹·부서 구분 팔레트와 저장된 색상, 공지 종류·공개 범위·상태 구분 색상은 유지했다. 따라서 보라색 문자열이 검색되는 것만으로 미적용으로 판정하지 않는다. Flutter `primaryViolet`·`primaryIndigo`는 기존 호출 호환용 이름이며 실제 값은 브랜드 주황색이다.

## 검증

- SEED 스킬과 seed-docs MCP의 색상·Action Button 명세를 확인했다. 근거: [공식 Action Button 문서](https://seed-design.io/react/components/action-button), 저장소 `branding/groo/CODEX-IMPLEMENTATION.md`.
- 관리자 개발 계정으로 로그인, 대시보드·출석·성도 명부 표시 및 기존 밝은/어두운 테마 전환을 직접 확인했다. 실제 출석 3명·출석률 100%와 차트 색상 보존을 확인했다. 데이터 수정은 하지 않았다.
- 최종 다크 모드의 선택 탭 글자는 `rgb(255, 213, 192)`, 상세 명단 링크는 `rgb(255, 147, 100)`으로 확인했다. 전체 대비 기준을 통과했다고 판정하지 않는다. 키트에 명시된 브랜드 주황색과 흰색의 대비 제한은 그대로 남는다.
- 관리자 타입 검사·기존 테스트 92개·개발 환경 설정을 사용한 배포용 빌드 통과. 실제 배포는 하지 않았다.
- Flutter 기존 테스트 34개와 개발용 Android APK 빌드 통과.
- **새 APK 실기기 설치·화면 확인은 미완료**: 설치 시 휴대폰이 연결되지 않았고 장치 목록도 비어 있었다. 기존 실기기 저장·재로그인 검증은 이전 APK 결과이므로 새 색상 버전 검증과 구분한다.
- 모든 화면의 모든 hover·pressed·disabled·loading 조합을 직접 검수한 것은 아니다.

## 증거

- [관리자 수정 목록](evidence/legacy-brand-color-changes.json)
- [색상 외 변경 비교](evidence/legacy-brand-scope-verification.json)
- [밝은 테마](evidence/admin-attendance-brand-light.png), [어두운 테마](evidence/admin-attendance-brand-dark.png)
- [Android 새 빌드와 설치 대기 상태](evidence/android-brand-build.json)
- `evidence/admin-build-current.log`, `evidence/admin-tests-current.log`, `evidence/flutter-test-current.log`, `evidence/android-debug-build.log`
