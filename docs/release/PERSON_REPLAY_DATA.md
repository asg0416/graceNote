# 복원본 스키마·원본 데이터 대조

**추가 대조 완료:** Auth/Storage 31개 테이블 값 일치, 새 교회 구분 472행 원본 근거 일치, 정책 설정 일치를 확인했다. [Auth·Storage 및 새 값 검증](AUTH_STORAGE_REPLAY.md). 실제 API와 파일 서비스 검증은 별도다.

2026-09-08. DEV는 메타데이터만 읽고, 보관 백업과 별도 로컬 재현본을 비교했다. 운영 접속·DEV 쓰기·발송은 하지 않았다.

## 스키마 결과

DEV 항목 1,038개와 로컬 재현본 항목 1,016개를 비교했다. 공통 **1,016개 항목 일치**, 차이 22개는 재현에서 제외한 탈퇴 1단계 내부 테이블 두 개와 그 열·제약·인덱스뿐이다. 승인 대기 중인 활성화 단계를 적용한 것은 아니다.

비교 범위는 public/private 관계의 종류·소유자·RLS/강제 RLS·옵션·복제 식별자·뷰 정의 해시·anon/authenticated SELECT/INSERT/UPDATE/DELETE, 컬럼 타입·NULL·기본값/생성식·identity, 제약·인덱스 정의/유효성, enum 순서다. public/private/auth/storage의 비내장 트리거와 RLS 정책 정의도 포함한다.

처음에는 함수·테이블 이름의 스키마 생략 방식 때문에 64개 차이가 나왔다. 동일한 빈 search_path와 역할 이름 정렬로 정규화한 결과 실제 차이는 위 22개였다. 표시 차이를 구조 오류로 고치지 않았다.

역할 멤버십·컬럼 단위 권한·시퀀스·확장·cron/서비스 설정 전체를 비교한 것은 아니다. 함수 대조는 별도 `PERSON_REPLAY.md`의 범위를 따른다.

## 데이터 결과

원본 백업의 public **38개 테이블**, 기존 컬럼의 COPY 값을 행 순서와 무관하게 대조했다. 33개 테이블은 완전히 동일하다. 기도·출석·소속 이력도 이 범위에 포함한다. 모든 비교 테이블의 행 수를 유지했으며, ID가 있는 테이블은 ID 추가·삭제가 없다.

| 변경 테이블 | 차이 | 원본 근거 |
| --- | --- | --- |
| group_members | 명부 연결 7개 NULL, 그중 활성 값 2개 false | 원본에 실제 명부 행이 없는 연결 정리 |
| profiles | person 연결 11개 | 명시적 명부/계정/people 연결로 10개 보완, 아무 소속·연결이 없는 최고관리자의 존재하지 않는 person 연결 1개 해제 |
| member_profiles | person 연결 10개·수정 시각 10개 | 위 원본 계정 연결과 같은 person으로 일치 |
| person_identifiers | person 연결 20개 | source_table=profiles인 원본 계정 식별자의 명시적 연결과 일치 |
| people | 수정 시각 10개 | 위 연결 보완 대상 인물, 다른 원본 컬럼 값은 그대로 |

검증기는 이름·전화번호로 연결을 추정하지 않는다. 원본의 profile_id, people.primary_profile_id, person_id, 교회 일치에서 기대 연결을 계산한 뒤 실제 변경 값을 대조했다. **검증한 원본 규칙 밖 변경 0개**였다. 기록에는 실제 개인정보·원본 행 값을 쓰지 않고 테이블/컬럼별 변경 개수만 남긴다.

신규 컬럼과 신규 테이블의 데이터, Auth 사용자/세션 원본, Storage 메타데이터/실제 파일은 이번 비교 범위가 아니다. 전체 데이터 보존 검증 완료 또는 최종 배포 가능 판정으로 확대하지 않는다.

## 재사용 도구와 증거

- `scripts/person-replay-catalog.sql`: 읽기 전용 카탈로그 수집, search_path 고정.
- `scripts/compare-person-replay-data.py`: 전용 네트워크 차단 로컬 컨테이너만 허용, 원본 값은 결과에서 제외.
- `evidence/person-replay-schema-data-verification-20260908.json`: 요약과 범위.
- `evidence/person-replay-dev-schema-canonical-20260908.json`, `person-replay-local-schema-canonical-20260908.json`, `person-replay-schema-canonical-diff-20260908.json`: 실제 비교 항목.
- `evidence/person-replay-source-data-comparison-20260908.json`: 원본 데이터 변경 판정.
