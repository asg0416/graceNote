# DB·코드 단순화 진행표

**2026-09-08 개발 서버 실제 제거 완료:** 사용자 전체 승인 후 중복 표 2개(330행·171행)를 백업하고 원격 제거·복원·롤백 검증을 통과했다. 실제 제거로 public 표 수 41→39개, 관련 함수 의존 0개. 성도 147·소속 284·기도 1,127·출석 2,295건 유지. 개발 시험 6개 통과, 알림 함수 2개 개발 배포 및 발송 차단 유지. 당시 Android 빌드·개발 전용 검사는 통과했으나 이후 소속 갱신 변경을 포함한 최신 설치는 미검증이다. [상세 결과](IDENTITY_MIRROR_RETIREMENT.md), [현재 DB 지도](DATABASE_MAP.html). 아래 이전 단계의 ‘개발 서버 제거 대기’는 이 결과로 갱신된다.


2026-09-08. 최우선 작업이다. 옛 구조를 유지하는 것이 목표가 아니라 사람·소속·기록의 기준을 하나로 만드는 것이 목표다. 운영 변경 없이 개발 DB와 dev 코드에서 진행한다.

## 목표 구조

- **사람:** 계정 가입 여부·교회·부서 이동과 무관한 하나의 person.
- **계정:** 로그인과 본인 person 연결. 이름·전화번호로 사람을 추정 병합하지 않는다.
- **소속:** 교회·부서·조와 시작/종료 기간. 현재 명단은 유효한 소속에서 계산한다.
- **주간 기록:** 사람과 기록 당시 부서·조·주차를 보존한다. 새 소속이 과거 기록을 바꾸지 않는다.
- **졸업·인수:** 사람을 복제하지 않고 부서 소속 종료와 같은 교회 이동 대기·인수 이력으로 관리한다. 새 부서가 이전 기도 원문 권한을 자동 인수하지 않는다.

## 실제로 정리한 것

| 변경 | 실제 상태 | 검증 |
| --- | --- | --- |
| 옛 계정 청소·직접 조 이동·공감 수 증감 함수 4개 | DEV에서 함수 자체 제거. 원본과 제한 권한 복원 SQL 보관 | 현재 앱/관리자/Edge/DB 함수 호출 없음, 예약 호출 사전 검사, RESTRICT 제거. 제거 상태 28개 회귀 및 복원 권한 검사 통과 |
| 앱·관리자의 저장 후 Phase 2 복제 표 검사 | 공통 검사에서 member_profiles와 legacy_member_directory_id 조회 제거. member_directory.person_id와 memberships의 사람·교회·부서·조 관계로 확인 | 관리자 4개·앱 5개 시험, 관리자 타입 검사 통과 |
| 옛 규칙·AI 지침 | AGENTS.md 및 SERVICE_RULES.md에 최신 우선순위·졸업 인수 정책 반영. 검증된 레거시 제거 허용을 명확히 함 | 사용자 확정 정책 기준 |

함수 제거 SQL: `supabase/candidates/drop_unused_legacy_rpcs.sql`. 기존 42단계 재현 이후 적용하는 후속 후보이며 아직 최종 배포 마이그레이션에 합쳐지지 않았다. 과거 `restrict_unused_legacy_rpcs` 검사는 함수 존재를 전제하므로 최종 제거 상태에서는 `drop_unused_legacy_rpcs` 검사로 대체했다. 과거 적용 단계 재현을 위한 옛 파일은 아직 유지한다.

근거: [제거 후 28개 회귀](evidence/legacy-rpc-removal-regressions-20260908.json), [복원 권한 검사](evidence/legacy-rpc-restore-check-20260908.log), [원본 정의 해시](evidence/retired-rpcs-before-removal-20260908.json), [관리자 검사](evidence/canonical-write-verification-admin-20260908.log), [앱 검사](evidence/canonical-write-verification-flutter-20260908.log).

## 현재 남은 전환

`member_profiles`와 `person_identifiers`는 개발 DB에서 제거 완료했다. 해당 표의 제거·복원 검증과 알림 함수 배포를 다시 대기 작업으로 세지 않는다.

- `member_directory`와 `group_members`의 실제 읽기·쓰기·동기화 사용처를 people·memberships 기준으로 대체한다.
- 예전 연결값과 동기화 함수는 대체 경로의 정상 저장·조회·과거 이력 보존을 검증한 뒤 제거한다.
- 관리자 대시보드의 예전 명부 대체 조회와 호출처 없는 앱 조원 ID 조회는 제거했다. 대시보드 소속 조회는 분할 조회로 전체 인원을 읽도록 보완했다.
- 최종 적용·복원 SQL 묶음과 앱·관리자 화면 검증은 남았다. 현재 public 표 39개 전체가 불필요한 레거시라는 뜻은 아니다.

[과거 단계별 검증 기록](DB_SIMPLIFICATION_HISTORY.md)은 당시 미적용·승인 대기를 포함한 이력이다. 최신 완료 판정으로 읽지 않는다.

완료는 **불필요한 실제 표·열·함수·동기화 제거 + 정상 기능 회귀 + 과거 이력 보존 + 복원 가능한 최종 적용 SQL**이 갖춰졌을 때 판정한다.

### 적용 순서·최종 검증 목록

`supabase/candidates/identity-retirement-manifest.json`에 중복 표 제거 후보 5개의 순서와 파일 해시, 종료 상태 SQL 시험 31개를 고정했다. `scripts/verify-identity-retirement.py`는 기본적으로 파일 무결성만 확인하며, 명시적인 `--test-local`일 때만 이미 제거를 끝낸 전용 네트워크 차단 로컬 DB를 검증한다. 원격 실행이나 자동 표 제거는 제공하지 않는다. 제거 전/후 앱·Edge 호환 배포와 원격 백업·복원 승인 및 증명은 별도 필수 조건이다.
