# person 전환 실행 기록

2026-09-08 추가: 통합 RPC의 기존 수정·신규 생성에서 person 선행 저장을 DEV 검증했다. 신규 생성은 memberships도 먼저 준비한다. [신규 등록](CANONICAL_PERSON_CREATION.md). 조 이름의 별도 반복 저장과 익명 RPC 권한도 보완했다. [조 이름](GROUP_RENAME.md). 아래는 이전 단계 기록이며 전체 전환 완료를 뜻하지 않는다.

**백업 기반 재현 갱신:** 2026-09-08 새 로컬 복원본에서 현재 후보 33단계와 회귀 16개를 검증했다. 누락된 실행 권한 제한을 파일로 보존했다. [재현 보고서](PERSON_REPLAY.md). 아래 개별 적용 기록과 최종 쓰기 전환 미완료 상태는 유지한다.

## 일반 성도 저장의 현재 소속 판정 — 2026-09-08

성도 편집도 `people.church_id` 캐시를 소속 기준으로 사용해, 실제 소속이 정상인데 캐시가 NULL이거나 다른 교회이면 저장을 거부했다. 합성 재현 후 `resolve_person_write_church.sql`을 로컬과 DEV에 적용했다. 공통 내부 함수가 현재 memberships 기간·활성 명부·명시적 계정의 교회를 대조하고 충돌 시 거부한다. 명부 경계 검사와 person upsert가 이를 사용하며 검증된 소속으로 호환 캐시를 갱신한다. 관리 권한·본인 검증·인물 ID 변경 금지와 교회 이동 전용 절차는 유지한다.

- NULL/잘못된 캐시에서도 이름 수정 성공, person ID·소속 기간 보존.
- 다른 교회로 일반 저장 및 서로 충돌하는 현재 소속은 거부, 실패 후 person 값 보존.
- 내부 함수는 anon/authenticated/service_role의 직접 실행을 허용하지 않는다.
- 현재 상태용 로컬 회귀 15개 통과. 과거 원본 고아 명부 7건이 필요한 복구 시험은 현재 환경에 맞지 않아 제외했다. 첫 실행의 상대 include 오류는 로그에 남겼으며 통과로 집계하지 않는다.
- DEV 캐시 회귀 및 A→B→A 이동·이력 시험 통과, 캐시 시험 데이터 잔여 0건. 보안 진단 169개가 남아 있으며 전체 보안 완료를 뜻하지 않는다.

현재 소속 근거가 전혀 없는 옛 인물은 기존 캐시로 계속 보호한다. 새 쓰기가 명부에서 시작되는 구조, 호환 테이블·동기화 전체의 제거는 아직 미완료다. 후보 적용 순서에서 이 파일은 이전 `phase2_upsert_person`과 명부 보호 함수 정의를 대체하므로 후순위에 둔다. 최종 마이그레이션과 처음부터 재현하는 검증은 별도로 남아 있다.

증거: `evidence/person-write-cache-before-20260908.log`, `evidence/person-write-cache-after-20260908.log`, `evidence/person-write-cache-regressions-20260908.json`, `evidence/person-write-cache-restrict_unused_legacy_rpcs-20260908.log`, `evidence/person-write-cache-dev-20260908.json`.

## 조편성 저장의 날짜 없는 레거시 재시도 제거 — 2026-09-08

관리자 `memberWriteRpc.ts`가 날짜를 지정한 조편성 저장에 실패하면 날짜 인자를 빼고 구형 함수로 재시도했다. 넓은 오류 문자열 판정 때문에 권한 오류도 이 경로에 들어갔다. 합성 응답 시험에서 적용 주차를 잃은 재저장이 성공으로 처리되는 문제를 재현한 뒤 재시도를 제거했다. 실패는 기존 화면 오류 처리로 전달하며 정상 요청의 날짜·인물 연결·반환 명부 ID 계약은 유지한다.

DEV 함수 목록을 읽어 날짜를 받는 5인자 함수가 존재함을 확인했다. DB 변경은 하지 않았다. 관리자 전체 단위 시험과 타입 검사를 통과했다. 증거: `evidence/regrouping-no-fallback-before-20260908.log`, `evidence/regrouping-no-fallback-tests-20260908.log`, `evidence/regrouping-no-fallback-types-20260908.log`. 실제 관리자 저장 통합과 전체 쓰기 구조 전환은 별도로 남아 있다.

2026-09-07 22:35 KST. **개발 DB와 로컬 dev에서 검증했다. 전체 레거시 전환은 진행 중이다.** 운영 반영·push는 하지 않았다.

## 이번에 끝낸 단계

| 문제 | 변경 | 검증 |
| --- | --- | --- |
| 삭제된 명부를 가리키는 조원 7건 | 이미 종료된 memberships를 기준으로 옛 명부 연결 해제, 활성 잔여 2건 비활성화 | 전체 people·memberships 행을 변경 전후 대조해 동일함을 확인. 원본 연결은 비공개 백업에 보관 |
| 레거시 재수정이 인물/종료 시각을 덮어쓸 수 있음 | 종료된 소속을 다시 인물 추론에 넣지 않고, 이미 기록된 종료 시각 보존 | 반복 수정 및 실제 명부 삭제 시험 통과 |
| 존재하지 않는 person을 가리키는 계정 1건 | 교회·명부·조 연결이 없는 플랫폼 최고관리자 계정의 person 연결만 NULL 처리 | 계정·권한 유지. 이름/전화로 병합하거나 새 person을 만들지 않음 |
| person 연결 외래키 누락 | profiles·member_directory에 지연 검사 외래키 추가 | 기존 AFTER 동기화가 완료된 시점에 검사. 정상 가입·수정 통과, 잘못된 연결 차단 |
| 명부 삭제 후 고아 조원 연결 재발 | group_members → member_directory 외래키 및 삭제 시 안전한 연결 해제 | person/소속 시작 시각 보존, 종료 처리, 새 고아 연결 없음 |
| 한 시점 복수 교회 방지 없음 | memberships의 person·교회·기간에 배제 제약 추가 | 같은 교회 복수 소속/인접한 이동 기간 허용, 다른 교회의 겹치는 기간 거부 |
| 앱·관리자 기도 이력이 옛 명부 ID에 의존 | person ID와 기록 주차의 교회로 직접 조회 | 명부가 사라진 기록도 person 기준 조회 가능. 실제 개발 API에서 발행 기록 1건씩 조회 |
| 이름·전화 기반 명부 확장 | 앱 기도 이력·관리자 상세의 자동 추정 제거 | person 미설정 시 해당 명부 하나로만 제한. 조회 실패 시 더 넓은 조회로 우회하지 않음 |

기간 제약은 `[시작, 종료)`로 판정한다. status가 active이면서 종료 시각이 있는 112건은 기간이 정해진 소속일 수 있으므로 일괄 오류로 처리하지 않았다. PostgreSQL의 [기간과 배제 제약](https://www.postgresql.org/docs/current/rangetypes.html#RANGETYPES-CONSTRAINT) 및 [btree_gist](https://www.postgresql.org/docs/current/btree-gist.html)에 따라 동시 저장에서도 DB가 충돌을 검사한다. 교회 이동 서비스 전체의 구현 완료를 뜻하지 않는다.

## 증거

- [개발 DB 최종 집계](evidence/person-transition-verification.json): person 142명·소속 280건 보존, 잘못된 person/명부 연결 0건, 검증된 제약 4개.
- [앱·관리자 실제 API](evidence/person-transition-history-http.json): 합성 계정, 각각 HTTP 200·발행 기록 1건·person/교회 범위 일치.
- [Flutter 36개](evidence/person-transition-flutter-tests.log), [관리자 95개](evidence/person-transition-admin-tests.log), [관리자 타입 검사](evidence/person-transition-admin-types.log), [관리자 빌드](evidence/person-transition-admin-build.log).
- SQL 회귀: [person 쓰기·삭제](evidence/person-transition-person_write_boundaries.log), [전화 인증·가입](evidence/person-transition-verified_phone_onboarding.log), [출석 권한](evidence/person-transition-attendance_snapshot_authority.log), [주중 편성](evidence/person-transition-current_season_midweek_member.log), [person 연결](evidence/person-transition-person_reference_integrity.log), [한 교회 기간](evidence/person-transition-single_church_period.log).
- 최초 7건 해제 시험은 수정 전 복원본에서 실행했다. `preserve_legacy_membership_history.sql` 시험은 그 원본 7건을 전제로 한다. 수정 후 DB에서 그 시험을 그대로 재실행하면 원본 전제 확인에서 중단된다.
- 보안 진단은 기존과 같은 244개 항목이다. 이번 변경으로 전체 보안 점검을 완료 처리하지 않는다.

## 재현 순서

기존 개발 복원·보안 후보를 적용한 환경에서 다음 후보를 순서대로 적용한다. 운영에 실행하지 않는다.

1. `supabase/candidates/preserve_legacy_membership_history.sql`
2. `supabase/candidates/detach_ended_legacy_directory_links.sql` — 먼저 해당 행 비공개 백업, 이미 종료된 이력만 해제, 행 대조 실패 시 롤백.
3. `supabase/candidates/validate_person_references.sql` — 대상 최고관리자 프로필 비공개 백업 후 실행.
4. `supabase/candidates/enforce_single_church_period.sql`
5. `supabase/candidates/validate_legacy_directory_reference.sql`

SQL 후보는 반복 적용 가능한 형태이지만, 최종 배포 마이그레이션은 아직 확정하지 않았다. 기존 migration 이력을 삭제하거나 다시 실행하지 않는다.

## 교회 독립 구조와 이동 단계 추가 검증

개발 DB에 다음 후보를 위 순서 이후 적용했다.

1. `protect_profile_person_identity.sql`: 일반 계정의 인물 ID 변경 보호.
2. `scope_person_context_by_church.sql`: 상세 정보·식별자에 기록 당시 교회를 보존하고 접근 정책 분리.
3. `protect_cross_church_account_claim.sql`: 새 교회 관리자가 임의 계정을 옛 인물에 연결해 이력을 열람하지 못하도록 검증.
4. `scope_legacy_person_linkage.sql`: 기존 동기화의 교회 범위 제한.
5. `decouple_person_church_identity.sql`: people.church_id 필수 조건 제거, 교회 삭제가 인물을 연쇄 삭제하지 않도록 변경. 현재 교회 값으로 과거 정보 권한을 판단하지 않음. 중복 트리거와 미사용 함수 제거.
6. `transfer_person_church.sql`: 최고관리자·서버 전용 이동, 시작/종료 이력 보존, 새 소속과 최소 정보 연결, 비공개 감사 기록. 관리자 권한/미래 편성/충돌 계정은 선행 정리 요구.
7. `retire_legacy_identity_inference.sql`: 전화번호 추론을 person·인증 근거 연결로 대체, ID 의미가 잘못된 미사용 함수·중복 문의 처리 제거, 변경 가능한 함수 search_path 0개.

관리자 상세 화면에서 최고관리자만 교회 이동을 시작할 수 있다. 교회·부서·조·사유와 본인 요청 확인이 필요하다. 브라우저에서 목록 선택, 선택 변경 시 재확인, 취소를 확인했다. 실제 기존 사람을 이동하지 않고 SQL 합성 데이터와 롤백으로 이동을 시험했다.

검증 근거: `evidence/church-transition-*.log`, `evidence/legacy-retirement-*.log`. SQL 8개 시나리오(권한·인증 가입·출석·주중 편성·외래키·한 교회 기간·기록 문맥·교회 이동) 통과. 실제 개발 DB에서도 교회 이동 및 인증 가입 시험을 롤백해 통과했다. 관리자 101개 테스트와 타입 검사 통과. 오늘 등록한 사람의 현재 소속 표시도 실제 현재 시각/한국 날짜 경계 기준으로 수정했다.

## 남은 전환과 다음 작업

1. **쓰기 방향 통일**: 공통 RPC 내부에 명부를 먼저 쓰고 person으로 동기화하는 경로가 남았다. 사용 중인 테이블을 바로 삭제하지 않는다.
2. **교회 이동 추가 회귀**: 반복 이동, 미래 편성 정리, 관리자 권한 이관, 교회 폐쇄/삭제와 이력 보존의 정책·구현을 검증한다.
3. **최종 레거시 정리**: 남은 조회·RPC 의존성과 구버전 앱 계약을 목록화하고, 호환 유지와 제거 대상을 명시한다. 최종 마이그레이션은 아직 생성하지 않았다.
4. **최종 인계**: 새 환경 재현·복원·Android/웹 회귀·ERD/DB 지도 갱신. 최신 코드는 휴대폰 설치본에 아직 반영되지 않았다.

교회 독립 person과 검증된 이동 절차는 개발에 구현했지만 **전체 레거시 통합과 출시 준비가 완료된 상태는 아니다.** [요구사항 보고서](REQUIREMENTS_REPORT.md)의 R04/R05를 계속 추적한다.

## 계정 연결 완결성 보완 — 2026-09-07

`profiles.person_id`와 연결된 `member_directory.person_id`가 다른 경우가 있었다. DEV 실제 데이터는 person이 비어 있는 계정 10개/연결 명부 11행이었다. `people.primary_profile_id`와 명부의 명시적 `profile_id`, 단일 person, 같은 교회가 모두 일치하는 경우에만 역방향 링크를 채웠다. 이름·전화번호로 소유권을 추정하지 않았다.

- 후보 순서: `backfill_explicit_profile_person_links.sql` → `atomic_member_account_link.sql`.
- 백필 전후 기도·출석·소속·명부 전체 행의 차집합이 비어 있어야 커밋된다. DEV 적용 후 불일치 0건.
- 기존 관리자 강제 연동은 성공 응답 뒤 계정의 기존 person이 남는 분리 현상을 합성 계정에서 재현했다. `link_member_account`로 대체하고 연결 대상 계정 확인을 요구한다.
- 이력이 없는 가입 초기 person만 기존 명부 person으로 정리한다. 계정에 소속·기도·출석·시즌·교회 이동 등의 이력이 있으면 자동 합치기를 거부한다. 이전 교회 이력은 소유 확인 없이 연결하지 않는다.
- 신규 교회 프로필은 전화번호가 없어도 person을 발급한다. 직접 명부 수정은 다른 person 계정 연결을 즉시 거부하고, 트랜잭션 종료 시 계정·명부의 ID 일치를 다시 검사한다.
- 기존 권한 시험의 ‘관리 범위 밖 계정’이 사실 같은 조원이던 fixture를 별도 무소속 계정으로 수정했다. 성공 응답만 확인하던 연결 시험을 ID 일치와 부적절한 병합 거부로 보완했다. 회귀 14개 통과, DEV 합성 연결 롤백 시험 통과.

증거: `evidence/profile-person-backfill.log`, `evidence/empty-account-link-before.log`, `evidence/link-atomic_member_account_link.log`, `evidence/link-*.log`. 이 단계가 레거시 전환 전체 완료를 의미하지는 않는다. 서버/문서 마이그레이션 최종화, 직접 가입의 기존 person 변경 경계, 전체 SQL 객체 분류와 재생 검증을 계속한다.

## person 전용 출석 조회 보완 — 2026-09-08

앱 주간 조 기록과 부서 주간 출석 상세가 `directory_member_id`를 필수 문자열로 변환하여, 명부 연결 없이 person으로 보존된 출석을 읽으면 예외가 발생하는 경로 두 곳을 수정했다. 추가 명부 조회에 실제 존재하는 명부 ID만 사용하며 원본 person ID와 출석 상태, 행 자체는 유지한다. 명부가 없다는 이유로 기록을 제외하거나 이름·전화번호로 다른 인물에 연결하지 않는다.

`test/core/repositories/person_attendance_history_test.dart`는 명부 없는 person 출석과 기존 명부 출석을 함께 반환하는 API 응답으로 조 기록과 부서 상세를 검사한다. 기존 명부 교인 이름, person ID, 참석 1명/전체 2명 및 null 명부 조회 부재를 확인했다. Flutter 전체 44개 시험 통과: `evidence/person-attendance-flutter-tests-20260908.log`. 이 검증은 저장소 조회 코드의 회귀이며 실제 기기 시각 검증이나 DB 쓰기 방향 통합 완료를 뜻하지 않는다.

## 이전 교회 복귀 시 종료 이력 보존 — 2026-09-08

A→B→A 이동 시험에서 종료된 A교회 소속이 다시 작성되는 결함을 재현했다. 일반 명부 upsert가 이전 명부를 재사용하는 경로와 계정 동기화가 비활성 명부까지 다시 연결·수정하는 경로가 있었다.

- `transfer_person_church.sql`: 교회 이동은 person을 유지하면서 새 명부 연결과 새 소속 기간을 생성한다. 이전 명부를 upsert로 재사용하지 않는다. 최고관리자 권한·사유·동시 잠금·미래 편성·계정 충돌 검사는 유지한다.
- `scope_profile_sync_to_current_directories.sql`: 계정 연결·프로필 정보 자동 동기화를 활성 명부로 제한한다. 종료 명부의 연결·메모·가족 정보를 복귀나 프로필 변경이 덮지 않도록 한다.
- 복귀 시험은 종료 소속 ID/시작/종료/상태/조, 기존 기도 원문, 종료 명부 연결/활성/메모/가족 정보, 새 소속 기간, 이동 감사 2건을 검사한다. 첫 재현은 실패했고 두 경로 수정 후 통과했다.
- 격리 DB 기존 회귀 14개 통과. DEV 기존 함수 정의를 별도 비공개 백업한 뒤 세 함수만 교체했고, 같은 합성 이동 시험을 실행·롤백했다. 잔존 합성 교회 0개, 내부 트리거 함수의 일반 사용자 직접 실행 권한 없음 확인. 운영에는 적용하지 않았다.

증거: `evidence/church-return-before-20260908.log`, `evidence/church-return-after-20260908.log`, `evidence/church-return-regressions-20260908.json`, `evidence/church-return-dev-20260908.json`. 후보 재현 시 교회 이동 후보와 이 동기화 제한 후보를 모두 적용한다. 관리자 이관·미래 편성 정리·동시 이동·최종 마이그레이션/복원 검증은 아직 남아 있다.

## 교회 이동의 레거시 교회 캐시 의존 제거 — 2026-09-08

`people.church_id`는 nullable 호환 캐시로 문서화했지만 이동 함수가 출발 교회의 기준으로 읽고 있었다. 캐시가 NULL인 합성 계정에서 원래 소속 종료가 누락되는 실패를 재현했다. `transfer_person_church.sql`은 현재 소속 기간과 활성 명부·명시적 계정의 교회가 일치하는지 확인하고 출발 교회를 결정한다. 여러 교회로 충돌하면 임의 선택하지 않고 거부한다. 이름·전화번호는 판정에 쓰지 않는다.

기존 명부 보호 장치는 여전히 호환 캐시를 읽으므로, 그 장치를 해제하지 않고 검증된 실제 출발 교회로 같은 트랜잭션에서 캐시를 맞춘 뒤 이동한다. 따라서 이번 변경은 이동의 판정 기준을 고친 것이며, 모든 코드에서 `people.church_id`를 제거한 상태는 아니다.

캐시 NULL(계정 연결 인물), 잘못된 다른 교회 값(계정 없는 인물), 이후 A→B→A 복귀·종료 이력·메모 보존을 로컬/DEV에서 검증하고 합성 데이터는 롤백했다. person 쓰기 권한·한 교회 기간·교회 상세 격리 3개 관련 회귀도 통과했다. DEV 기존 함수는 별도 비공개 백업 후 교체했으며 운영 적용 없음. 증거: `evidence/church-cache-before-20260908.log`, `evidence/church-cache-after-20260908.log`, `evidence/church-cache-dev-20260908.json`.

## 소속 종료 후속 전환

조장이 비활성화한 기존 인물은 레거시 동기화에서 신원을 다시 추론하지 않고 canonical 소속 상태와 종료일만 정리한다. 명부/조원 연결이 없거나 다른 신원 필드가 바뀌면 기존 검증 경로를 유지한다. 보관·복구 RPC의 익명 실행과 관리 권한도 보완했다. [상세 증거와 미완료 범위](PERSON_LIFECYCLE.md).
