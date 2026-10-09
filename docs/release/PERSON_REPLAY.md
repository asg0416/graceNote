# person 변경의 백업 기반 재현 검증

**추가 검증:** 공통 구조 항목 1,016개와 원본 public 테이블 38개를 대조했다. 33개 테이블 값 동일, 나머지 5개의 변경은 원본 명시적 연결 규칙으로 확인했다. [스키마·데이터 검증 범위](PERSON_REPLAY_DATA.md). 아래 최초 검증 이후 결과이며 최종 배포 판정은 아니다.

2026-09-08. 운영 서버에 접속하지 않고 기존에 보관한 백업을 별도 로컬 DB에 복원해, 수정 목록의 재현 가능성을 검증했다. 최종 운영 배포 마이그레이션 완료를 뜻하지 않는다.

## 결과

- 보관 백업의 public/Auth/Storage를 새 컨테이너에 복원했다. 두 번째 검증본에서는 원래 객체 소유자를 보존하고 후보를 postgres 역할로 적용했다.
- 외부 네트워크 없음, 공개 포트 없음, cron 예약 작업 실행 off. 원본 백업 파일은 읽기 전용으로 연결했다.
- 첫 30개 후보 적용과 회귀 16개는 통과했지만, 개발 DB와의 대조에서 실행 권한 제한·AI 요청 제한의 재현 누락을 찾았다.
- 누락 보완 후 **새 복원본에서 33단계 처음부터 적용 + 회귀 16개 통과**.
- 인물 138명·소속 277행 수 유지, 존재하지 않는 명부를 가리키는 조원 연결 7→0건. 이 개수 비교만으로 전체 데이터 행 동일성을 주장하지 않는다.
- DEV의 public/private 함수 126개와 재현본 120개를 비교했다. 본문 해시·definer 설정·search_path·anon/authenticated 실행 권한이 119개 함수에서 일치한다. 예상 밖 차이 0개다.
- 의도한 차이: 탈퇴 처리기 6개는 이 재현에서 제외. 로컬 알림 no-op 함수는 DEV보다 직접 실행 권한을 더 제한했다. 실제 알림 발송은 없다.

## 발견한 재현 누락과 수정

`restore_write_rpc_execution_boundaries.sql`에 조편성·명부 이동·성도 저장·주차 일괄 생성 등의 검토된 실행 권한을 명시했다. 인증 사용자용 진입 함수는 유지하고, 검사를 거치지 않는 내부 함수와 일괄 함수는 직접 실행을 제한한다. 개발 DB에 이미 적용된 제한을 재현 파일에 보존한 것이며 이번에 개발 DB 권한을 새로 변경하지 않았다.

기존 `20260907062037_guard_ai_request_quota.sql`도 목록에 포함했다. `dev-fixtures/disable-local-event-delivery.sql`은 **로컬 재현 전용이며 운영 마이그레이션에 넣지 않는다.** 탈퇴 활성화 단계는 별도 작업으로 이 목록에 넣지 않았다. 이후 사용자 승인으로 DEV와 기존 작업 복원본에 활성화했으며 아래 초기 재현 결과와 구분한다.

## 파일과 실행

- `supabase/candidates/person-replay-manifest.json`: 현재 40단계 순서·파일 해시·범위.
- `scripts/replay-person-candidates.py`: 정해진 로컬 컨테이너, 네트워크/포트와 입력 해시를 확인한 뒤 순서대로 실행. 실패 시 다음 단계 중단.
- 현재 검증본: `groo-person-replay-20260908-v2`. 첫 번째 `groo-person-replay-20260908`은 검증 후 중지했다. 기존 작업 DB `groo-restore-check-20260907`은 유지했다.
- 원문 백업·복원 로그·데이터가 포함될 수 있는 SQL 로그는 git 제외 `.local-backups/`에만 둔다.

이 실행기는 새 Supabase 프로젝트를 만들거나 운영/DEV 서버에 배포하는 도구가 아니다. 복원 완료가 전제이며 기존 작업 DB나 다른 컨테이너 이름은 허용하지 않는다. 같은 컨테이너에서 재실행한 결과를 ‘새 백업에서 처음부터 재현’으로 혼동하지 않는다.

## 증거

- `evidence/person-candidate-replay-20260908.json`: 최신 33단계 결과.
- `evidence/person-replay-v2-regressions-20260908.json`: 회귀 16개.
- `evidence/person-replay-v2-verification-20260908.json`: 입력 해시와 함수 비교 범위.
- `evidence/person-replay-function-diff-20260908.json`: 처음 발견한 누락.
- `evidence/person-replay-v2-function-catalog-20260908.json`: 최종 재현 함수 목록.
- `evidence/person-replay-v2-counts-20260908.json`: 기본 개수와 예약 작업 차단.

## 아직 남은 범위

테이블·열·제약·RLS·트리거·객체 소유권/역할 전체의 개발 DB 대조, 원본 데이터의 항목별 최종 비교, 실제 Storage 파일/API와 Auth·Edge·공급자 설정 재현, 최종 통합 마이그레이션 생성·롤백 시험은 남아 있다. 이 단계에서 Storage 메타데이터 복원은 했으나 실제 파일 서비스나 인증 서버를 실행한 것은 아니다.

person 쓰기를 명부 선행 동기화에서 통합하는 작업도 아직 남아 있다. 이번 결과는 현재까지의 후보가 백업에서 재현되는지를 검증한 것이며 person 전환 완료 또는 배포 가능 판정이 아니다.

## 후속 재현 상태 — 2026-09-08

현재 목록은 기존 인물 편집(34), 신규 인물·소속 선행 저장(35), 원자적 조 이름 변경(36), 본인 person 기도 이력(37)을 포함한다. `groo-person-replay-20260908-v3`에서는 새 백업 복원 후 34단계를 처음부터 적용했고, 이후 35·36·37을 차례로 적용했다. **37단계 전체를 새 복원본에서 처음부터 실행한 것은 아직 아니다.**

34단계 상태의 회귀 17개, 36단계 상태의 회귀 19개, 37단계 본인 이력 개별 시험이 통과했다. 35단계 이후 원본 public 데이터의 예상 밖 변경 0개와 Auth/Storage 31개 테이블 일치를 확인했다. 각 결과의 시점을 최종 37단계 통합 검증으로 확대 해석하지 않는다.

- [34단계 새 복원 재현](evidence/person-candidate-replay-20260908-v3.json)
- [36단계 회귀](evidence/group-rename-regressions-20260908.json)
- [본인 이력 추가 검증](OWN_PERSON_HISTORY.md)

38단계에는 가입용 공개 목록 쓰기 차단을 추가해 기존 v3 복원본과 DEV 합성 시험을 통과했다. [권한 보완](PUBLIC_LOOKUP_SECURITY.md).

## 최신 새 복원 검증 — 38단계 전체 통과

2026-09-08 `groo-person-replay-20260908-v4`에 보관 원본 백업을 새로 복원하고 38단계를 처음부터 적용했다. 외부 네트워크·공개 포트 없음, cron 실행 차단, 백업 읽기 전용 연결을 유지했다. **38개 적용과 회귀 21개가 모두 통과했다.** v3 누적 적용과 구분하는 별도 증거다.

public 원본 38개 테이블에서 기존 ID 추가·삭제 없이 명시적 연결 정리로 설명되는 변경만 확인했고 예상 밖 변경은 0개다. Auth/Storage 31개 테이블 값은 모두 일치했다. 신규 교회 문맥 472행도 원본 연결과 일치했다. 파일 서비스·실제 인증 서버·공급자 설정을 실행한 검증은 아니며, 별도 승인한 탈퇴 처리기는 이 person 재현 목록에 포함하지 않았다.

- [38단계 적용](evidence/person-candidate-replay-20260908-v4.json)
- [회귀 21개](evidence/person-replay-v4-regressions-20260908.json)
- [public 데이터](evidence/person-replay-source-data-comparison-20260908-v4.json)
- [Auth/Storage 메타데이터](evidence/person-replay-auth-storage-data-20260908-v4.json)

최종 배포 마이그레이션·역할/설정/파일 통합 복원·전체 롤백·남은 레거시 쓰기 통합은 여전히 미완료다.

39·40단계는 canonical 비활성화와 lifecycle 권한 보완이다. 이후 41·42단계 연락처/person 구분 보호까지 추가했다.

## 최신 42단계 새 복원 — 2026-09-08

네트워크·포트·cron을 차단한 새 v5 복원본에서 보관 백업의 public/Auth/Storage를 복원하고 42단계를 전부 적용했다. 최신 24개 DB 회귀 통과, 원본 public 38개 테이블 중 예상 밖 변경 0개, Auth/Storage 메타데이터 31개 일치.

- [42단계 전체 적용](evidence/person-candidate-replay-20260908-v5.json)
- [24개 회귀](evidence/person-replay-v5-regressions-20260908.json)
- [public 대조](evidence/person-replay-source-data-comparison-20260908-v5.json)
- [Auth/Storage 대조](evidence/person-replay-auth-storage-data-20260908-v5.json)

첫 시도는 이미지의 임시 초기화 DB가 응답하자 복원을 시작해 초기화 마이그레이션과 충돌했다. 이번에 만든 실패한 v5만 다시 생성하고 초기화 완료 표식을 확인한 후 복원해 성공했다. 이전 검증본과 보관 백업은 유지했다. Storage 문의 사진 삭제 정책은 소유 역할이 필요한 별도 후보이며 이 person 재현 목록의 일부로 표시하지 않는다.
