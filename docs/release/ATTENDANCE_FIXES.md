# 출석 명단 권한과 시즌 동기화 수정

기준일: 2026-09-07. 아래 변경은 로컬 복제 DB와 GraceNote-dev에서 검증·적용했다. 운영에 적용하지 않았다. 최종 마이그레이션 정리와 전체 서비스 회귀 검증은 진행 중이다.

## 관리자 전용 명단 수정 권한

출석 스냅샷 관련 6개 함수가 `SECURITY DEFINER` 내부의 `current_user`를 검사했다. 실제 함수 소유자가 `postgres`이므로 호출자 권한과 무관하게 관리자용 분기를 통과할 수 있었다. 프로필이 없는 사용자의 교회 비교 결과가 NULL이 될 때 거부되지 않는 조건도 함께 보완했다.

수정은 실제 호출 역할·JWT와 교회 권한을 확인한다. 익명 실행 권한을 제거하고, 승인된 해당 교회 관리자·최고 관리자·서비스 역할의 기존 수정 경로를 유지한다. 같은 교회 일반 교인과 조장의 명단 생성·조회용 `ensure_attendance_roster_snapshot` 호출은 유지한다. 조장이 앱에서 하는 일반 출석 기록 저장은 별도 테이블 경로이므로 이 관리자 전용 스냅샷 수정 권한과 구분한다.

- 후보 SQL: `supabase/candidates/attendance_snapshot_authority.sql`
- 로컬 시험: `supabase/tests/attendance_snapshot_authority.sql`
- 검증: 익명, 프로필 없음, 같은 교회 교인, 조장, 타 교회 관리자, 승인 관리자, 최고 관리자, 서비스 역할의 6개 RPC 권한 행렬. 현재 적용 시즌의 중첩 처리와 직접 DB 유지보수 경로 포함.
- 개발 HTTP: 익명 조회 거부(401), 조장 명단 조회 성공, 조장 관리자 전용 수정 거부(403), 승인 관리자 수정 성공.

증거: [수정 전 재현](evidence/attendance-authority-before.log), [로컬 회귀](evidence/attendance-authority-after.log), [개발 HTTP](evidence/dev-attendance-http-test.json).

스냅샷 잠금 상태에서의 수정 정책은 이 수정으로 해결했다고 판정하지 않는다. 별도 검토가 필요하다.

## 주중에 시작한 조의 신규 교인 누락

시즌과 출석 명단은 일요일을 기준으로 계산하지만, 신규 교인 동기화 함수는 조의 실제 시작 날짜를 그 일요일과 직접 비교했다. 월요일에 시작한 조는 현재 주차의 시즌 계획에 있어도 새 교인이 자동 추가되지 않았다.

조 시작일을 기존 `phase3_week_start`로 환산해 시즌과 동일한 단위로 비교하도록 수정했다. 다음 주에 시작하는 조는 계속 제외하며, 과거 시즌 배정은 일괄 변경하지 않는다. 사용자가 이미 보유하던 7월 마이그레이션 원문은 수정하지 않고 새 후보 SQL로 보완했다.

- 후보 SQL: `supabase/candidates/current_season_midweek_member.sql`
- 로컬 시험: `supabase/tests/current_season_midweek_member.sql`
- 검증: 주중 조에 신규 등록 시 배정 1개 생성, 반복 수정 시 중복 없음, 다음 주 조는 현재 시즌 자동 배정에서 제외.
- 개발 HTTP에서도 새 시험 교인이 정확히 한 번 배정됨을 확인했다. 기존에 누락된 합성 시험 명단만 해당 시험 시즌의 기존 동기화 RPC로 복구했다. 운영에서 누락된 전체 명단을 복구했다는 의미는 아니다.

증거: [수정 전 재현](evidence/current-season-midweek-before.log), [수정 후 회귀](evidence/current-season-midweek-after.log).

## Android 실기기에서 확인한 소속 기간 판정

명단 3명이 표시된 뒤에도 출석 체크 화면이 열리지 않는 현상을 실기기에서 확인했다. `UserMembership.isActiveOnWeek`가 선택한 일요일부터 1일만 검사해 월요일 시작 소속을 비활성으로 판단했다. 이 검사는 기록 저장 전에도 사용돼 저장을 막을 수 있었다.

한국 시간의 일요일부터 다음 일요일 직전까지 7일을 기준으로 판정하도록 수정했다. 날짜만 있는 값은 한국 날짜로, 시간대가 있는 값은 해당 절대 시각으로 처리한다. 소속 종료일의 기존 포함 경계는 유지한다. 통계 조회의 조·소속 기간 판정에도 같은 오류가 있어 공통 `service_week.dart` 계산을 적용했다. 월요일 시작, 다음 일요일 경계, 직전 토요일 종료를 검증하는 테스트 3개를 추가했으며 전체 Flutter 테스트 34개가 통과했다.

Galaxy S24+(Android 16)에서 출석 3명, 기도 초안 저장·최종 등록, 완전 종료 후 재실행 보존, 통계 3명·1회 표시, 앱 전환 복귀, 로그아웃·재로그인을 확인했다. 개발 DB 별도 조회로 출석 3건 및 공개 상태의 시험 기도 1건을 대조했다. [Android 결과](evidence/android-device-test.json), [서버 대조](evidence/android-server-readback.json).
