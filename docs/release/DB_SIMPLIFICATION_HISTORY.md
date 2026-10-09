# DB 단순화 과거 단계 기록

아래 내용은 실제 DEV 제거 이전의 기록이며 현재 상태가 아닙니다. 최신 상태는 DB_SIMPLIFICATION.md와 IDENTITY_MIRROR_RETIREMENT.md를 따릅니다.

## 다음 제거 대상

### 9월 8일 추가 진행 — 완료 범위 구분

- 관리자 명부·조편성·보관함·상세와 앱 상세/기도 표시/저장 전 연결 조회가 `member_directory.person_id`를 직접 읽도록 중복 표 참조를 줄였다. 관리자 상세의 남은 목록 조회도 동일 명부로 전환했다.
- 조원 조회에서 이름으로 계정을 추측하거나 복제 표로 사람을 덮어쓰던 경로를 제거했다. 일치하는 person의 계정이 정확히 하나일 때만 연결한다. 종료 시즌·종료 소속·비활성 명부·계정 비공개 상황을 포함한 집중 시험 14개 통과. 독립 검토에서 구체적 잔존 우회는 발견하지 않았고, 지적된 과거 명단 시험 공백을 보강했다.
- `person_identifiers` 330행은 원본 명부/계정 정보의 복제임을 점검했다. 개발 DB의 끊어진 person/교회 외래키는 0건이다. 사용자 승인 후 비공개 로컬 백업과 복원 SQL을 보관했다.
- **이 표는 아직 개발 DB에서 제거하지 않았다.** 격리 로컬 DB에서는 제거와 후속 29개 회귀가 통과했지만, 최신 개발 시험용 교회가 로컬에 없어 330행 전체 복원은 검증되지 않았다. 개발 DB에서 제거→복원→전체 롤백 후 최종 제거하는 요청은 자동 승인 검토가 별도 원격 변경 승인을 요구해 차단했다. 승인 질문을 제시하고 다른 작업을 계속하고 있다.
- 후보: `supabase/candidates/retire_person_identifier_mirror.sql`. 기존 42단계 이후 적용하는 후속 후보이며 최종 배포 묶음은 아직 만들지 않았다. 운영에는 적용하지 않는다.
- 앱·관리자의 `member_profiles`/`person_identifiers` 직접 조회는 현재 0곳이다. Edge 알림 두 함수에는 `member_profiles` 조회 3곳이 남아 있다.
- DB 부서 비활성/복구 2개와 시즌 적용/출석 생성/기록 사람 해석 4개 함수도 정본 조회로 바꿨다. `canonical_department_lifecycle_reads.sql`, `canonical_season_attendance_reads.sql`은 로컬 적용 상태다. [29개 회귀](evidence/canonical-season-regressions-20260908.json)와 `canonical_season_without_member_mirror.sql`의 실제 시즌 적용 시험이 통과했다. 부서 복구 시험도 중복 회원 행을 먼저 제거해 검증했다. **DEV 미적용**이며 member_profiles 표 자체는 아직 남아 있다.

### 로컬에서 두 중복 표 실제 제거 후 검증

`retire_member_profile_mirror.sql`까지 적용한 격리 로컬 DB에는 `member_profiles`와 `person_identifiers`가 모두 없다. 복제 쓰기·삭제 동기화도 제거했고, [31개 SQL 회귀](evidence/member-mirror-retirement-regressions-20260908.json)가 통과했다. 기존 42단계 테스트는 당시 구조 재현용으로 남기고 최종 구조 시험을 별도 구성했다.

- [원본 값 대조](evidence/person-replay-source-data-comparison-20260908-v5-retired-mirrors.json): 원본 38개 public 표 중 제거한 2개를 명시적으로 구분했다. 나머지 표에서 기존에 검증한 사람 연결 보정 외 예상하지 못한 변경은 0건이다.
- [계정·파일 대조](evidence/person-replay-auth-storage-data-20260908-v5.json): 보관 원본의 Auth/Storage 31개 표가 일치한다.
- [옛 회원 표 중복성](evidence/member-mirror-original-redundancy-20260908.json): 원본 161행의 이름·전화·사진·가족명에서 정본에 없는 비어 있지 않은 값은 0건이다. 현재 DEV의 별도 집계는 171행, 원래 명부/계정이 없는 3행, 정본에 없는 해당 4종 값은 모두 0건이다. **현재 DEV 원문 백업·복원 검증을 대신하는 증거는 아니다.**
- 서버 알림 코드도 `memberships → profiles`로 바꿨다. 교회·부서·person 일치 및 현재 소속/조 기간을 확인하며 조회 오류에서 레거시 수신자로 되돌아가지 않는다. [19개 시험](evidence/canonical-notification-account-tests-20260908.log)과 [타입 검사](evidence/canonical-notification-types-20260908.log) 통과. 알림 함수는 아직 DEV에 재배포하지 않았다. 실제 발송 시험은 하지 않는다.
- 현재 앱·관리자·Edge 실행 코드의 두 중복 표 조회는 0곳이다. 남은 SQL 이력 파일은 그대로 실제 실행 의존성으로 세지 않는다.

**현재 서버 상태는 로컬 상태와 다르다.** DEV의 두 표는 아직 존재하며 운영은 이번 정리의 접근·적용 대상이 아니다. 개발 서버 복원 검증과 실제 제거, 최종 후보 묶음 재현·화면 회귀가 남아 있다.

검증: [계정 연결·과거 명단](evidence/roster-canonical-account-integration-20260908.log), [로컬 식별자 제거 후 29개 회귀](evidence/identifier-mirror-retirement-regressions-20260908.json), [관리자 타입 검사](evidence/canonical-person-read-types-20260908.log). 전체 저장소 시험은 새 변경에 맞춰 추가 실행 중이다.

`member_profiles`, `person_identifiers`, `member_directory`, `group_members`의 중복 역할을 줄여야 한다. 현재 상세 화면·명단·조편성·알림의 읽기와 DB 내부 동기화에 실제 사용처가 있으므로 아직 표를 제거하지 않았다. 공통 저장 검사부터 의존성을 없앴으며, 이어서 읽기 경로와 쓰기 동기화를 교체한다. 표 이름을 숨기거나 설명만 바꾼 것을 구조 제거로 세지 않는다.

완료는 **불필요한 실제 표·열·함수·동기화 제거 + 정상 기능 회귀 + 과거 이력 보존 + 복원 가능한 최종 적용 SQL**이 갖춰졌을 때 판정한다. 최신 코드의 실제 관리자/앱 저장 화면 검증과 최종 묶음 재현은 아직 남아 있다.

