# 먼저 볼 문서

[그루 그림 안내서 PDF · 6쪽](../../output/pdf/GROO_VISUAL_GUIDE.pdf) — 핵심 DB 관계도, 앱 화면 구성, 조장·성도 매뉴얼, 관리자·졸업 흐름. 현재 구현과 미완료를 구분합니다.

# 그루 개선·출시 준비 작업 기록

**전체 요청의 완료 기준·현재 상태·다음 작업은 [요구사항 관리 보고서](REQUIREMENTS_REPORT.md)를 기준으로 확인한다. 후속 결과는 [점검 기록](FOLLOW_UP_LOG.md)에 누적하며, [작업 상태표](WORK_STATUS.md)는 요약이다. person 중심 DB 전환·레거시 통합·출시 정책 및 탈퇴 구현은 아직 미완료다.** [DB 구조 안내](DATABASE_GUIDE.md)와 [검색 가능한 구조 지도](DATABASE_MAP.html)를 추가했고, 개발 DB의 38개 테이블 설명과 사용하지 않는 관리 RPC 4개의 접근 제한을 적용했다.

기준일: 2026-09-07. 상태: 운영 복제본의 개발 DB·파일 복원 완료 / 개발 AI·알림 발송 격리 / person 권한 및 주중 신규 교인 시즌 동기화 수정 / Android 실기기 출석·기도 저장·통계·재로그인 검증 완료. 전체 완료 또는 출시 승인 상태가 아니다.

운영 Storage 다운로드 CLI의 임시 인증 역할 발급을 발견하여 중단하고 사용자 승인 아래 읽기 전용 영향 확인을 수행했다. [경위와 확인 결과](INCIDENT-2026-09-07.md). 기존의 '운영 변경 없음' 설명은 해당 사건 이전 작업에 한정되며, 이후 전체 작업에 적용할 수 없다.

## 작업 경계

- 운영 GraceNote (`eejqiddsdovrabcsxznu`): 읽기 및 백업 내보내기만 허용. SQL 변경, 배포, 설정 변경, 데이터 수정 금지.
- 개발 GraceNote-dev (`eftdfxmdiefdduksdpwg`): 기존 상태를 백업한 다음 운영 복제본으로 정렬하고 수정·검증.
- 사용자 지정 순서: 운영 복제 → 개발 코드 수정 → 검증 → 운영 배포 직전 중단.
- 로컬 `dev` 기준. 원격 push는 자동 배포를 유발하므로 이번 작업에서 실행하지 않는다.
- 기존 웹앱 유지. 우선 목표는 Android 실제 기기 설치·실행. 정식 스토어 배포는 하지 않는다.
- 기존 레이아웃, 글꼴, 간격, 인터랙션 유지. 리브랜딩은 키트의 색상·브랜드 에셋 적용.
- 개발 DB는 백업·복원 예행연습 후 운영 스냅샷으로 복원했다. 이후 개발 전용 테스트 계정과 AI 제한 기능을 추가했다.

## 복원 전 확인한 상태

| 항목 | 운영 | 개발 |
| --- | --- | --- |
| PostgreSQL | 17.6.1.063 | 17.6.1.063 |
| public 테이블 | 38 | 37 |
| public 함수 | 102 | 96 |
| public RLS 정책 | 70 | 68 |
| public 테이블 RLS 비활성 | 0 | 0 |
| 서버 함수 | 5 | 6 (개발 OTP 포함) |

복원 전에는 운영에만 `ai_request_logs`가 존재했다. 현재 개발에도 복원되어 있다. 마이그레이션 이력과 실제 정의를 별도로 비교해야 한다.
아래 함수는 운영과 개발 정의가 다르거나 개발에 없다.

- `apply_regrouping_season`
- `can_manage_group_week_record_submission`
- `clamp_membership_period_before_write`
- `ensure_current_week_exists_for_active_churches`
- `notify_on_event`
- `phase3_guard_regrouping_season_period`
- `phase3_regrouping_season_is_current`
- `repair_applied_regrouping_live_state`
- `repair_applied_regrouping_live_state_after_apply`
- `save_regrouping_memberships_unchecked`
- `sync_active_member_directory_to_current_season_assignment`
- `update_current_regrouping_group_periods`

기존 미커밋 SQL 두 개는 운영 마이그레이션 이력에 등록되어 있었으며 개발 복원으로 이력도 정렬했다. 파일 내용과 원격에 저장된 원문까지 일치하는지는 추가 대조해야 한다.

- `20260719115238_sync_new_directory_member_to_current_season.sql`
- `20260720025127_scope_attendance_prayer_writes_to_membership_leaders.sql`

## 현재 검증 결과

- 복원 직후 public 38개 테이블 데이터 비교: `app_config`, `fcm_tokens`만 의도적으로 다름. 정책 동일. 발송 차단용 `notify_on_event()`만 함수 차이. [복원 검증](evidence/dev-clone-verification.json)
- Storage 48개 파일을 복사하고 내려받아 해시 대조. 기존 개발에 실제 파일이 없던 39개 객체는 사전 결손으로 기록.
- 개발 SMS·푸시·알림 함수 4개는 HTTP 503으로 발송 차단. Auth/OAuth·cron·공급자 콘솔 설정까지 동일하다고 판정하지 않는다.
- 개발의 SMS·푸시·이벤트·스케줄러 함수는 인증 요청이어도 `development_delivery_disabled`(503)를 반환하도록 소스와 DEV 배포본을 맞췄다. 운영 URL에서는 이 가드가 작동하지 않도록 분기하며 운영 배포는 하지 않았다.
- Flutter의 AI 비밀과 `.env` 앱 포함을 제거. 개발 AI 서버와 관리자 API에 인증·입력 크기·요청량 제한 추가. 합성 입력으로 HTTP 검증.
- Galaxy S24+(Android 16)에서 개발 APK 설치·로그인·출석 3명·기도 초안 및 최종 등록·종료 후 기록 유지·통계 3명 표시·앱 복귀·라이선스 화면·로그아웃·재로그인을 검증했다. 사진 선택·소셜 로그인·푸시는 남아 있다. [실기기 결과](evidence/android-device-test.json)
- person·권한 필드·OTP 접근 보완을 개발 DB와 인증 함수에 적용했다. 관리자·조장 저장, 인증된 가입·사전 지정 조장 연결 및 악성 요청 차단을 로컬 SQL과 개발 HTTP로 검증했다. [보안 수정 기록](SECURITY_PERSON.md)
- 조 시작일을 일 단위로 비교해 일요일 기준 시즌 명단에서 주중 신규 교인이 누락되던 경로를 주 시작일 비교로 통일했다. 중복 등록·다음 주 조 제외를 로컬 회귀 시험과 개발 HTTP로 확인했다. [출석 권한 증거](evidence/dev-attendance-http-test.json)
- Flutter 테스트 34개, 관리자 테스트 92개가 통과했다. 앱 웹·관리자 웹 빌드는 앞선 변경 단계에서 통과했으며 최신 주차 공통 계산 변경을 포함한 웹 재빌드는 남아 있다. 최신 Android 개발 빌드는 통과했다. Flutter 정적 검사는 기존 경고·정보 항목 때문에 종료 코드는 1이었다. 다른 기존 보안 진단과 전체 회귀 검증은 남아 있다.
- 사용자 매뉴얼은 현행 메뉴 기준으로 작성하며, 미완성 기능은 제공되는 기능으로 설명하지 않는다.

## 점검 문서

- [서비스 규칙](SERVICE_RULES.md)
- [사용자 매뉴얼](USER_MANUAL.md)
- [현행 DB 관계 및 개선 방향](DATABASE.md)
- [발견 사항과 검증 계획](AUDIT.md)
- [화면 설계 현황](SCREENS.md)
- [출시 및 정책 준비](RELEASE.md)
- [라이선스 감사](LICENSE_AUDIT.md)
- [작업 증거](evidence/schema-inventory-2026-09-07.json)
- [변경 전 검사 결과](evidence/baseline-results.json)

## 진행 순서와 완료 조건

1. **환경 정렬**: 개발 백업과 복원 확인, 운영의 일관된 DB 덤프, Auth·Storage·Edge·cron 차이 기록, 개발에 복원. 운영 URL이나 실사용자 알림 토큰이 개발 발송 경로에 남지 않게 격리.
2. **현재 동작 재현**: 역할별 로그인, 성도 추가/연결/복구, 조편성 주차 경계, 출석 분모, 기도 초안·발행, 조회 범위 검증.
3. **person 개선**: 직접 legacy 쓰기와 교회 귀속 의존을 목록화. 새 제약·RPC를 먼저 검증하고 구 버전 호환을 확인한 뒤 미사용 경로만 축소.
4. **앱 환경 분리**: 개발 빌드 대상 검증, 클라이언트 비밀 제거, Android 도구·네트워크·로그인 콜백·Firebase 구성.
5. **리브랜딩**: 기존 화면 기준 이미지 확보, 역할별 색 매핑, 앱·관리자 에셋 연결, 크기와 상태 비교.
6. **정책·탈퇴**: 사용자 동의 버전, 보존·삭제 범위, 실제 처리 경로 및 재가입·권한 회수 검증.
7. **배포 전 검증**: 테스트·빌드·DB 검사·실기기·웹 회귀, 문서·라이선스 고지 완성. 운영에 반영하지 않고 결과 제공.

## 연결 및 백업 상태

연결된 Supabase MCP와 로컬 CLI 모두 두 GraceNote 프로젝트 접근을 확인했다. 사용자가 CLI 로그인을 완료했다.

운영 DB 자동 인증 CLI는 사용하지 않는다. 사용자가 입력한 기존 비밀번호로 DB를 읽기 전용 백업했고, Storage는 공개 URL GET으로 보존했다. 개발 복원은 대상 프로젝트를 고정하고 검증된 SQL 해시를 확인하는 전용 실행기로 수행한다. [상세 백업·복원 기록](BACKUP.md).
