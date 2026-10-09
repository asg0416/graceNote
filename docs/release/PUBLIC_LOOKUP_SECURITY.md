# 가입용 공개 목록의 쓰기 권한 차단

2026-09-08. **DEV 수정·합성 검증 완료 / 운영 미적용**.

가입·관리자 승격 화면은 `public_church_list`와 `public_department_list`에서 교회/부서 ID와 이름을 조회한다. 두 뷰는 postgres 소유의 단순 조회 뷰인데 초기 스키마의 GRANT ALL 때문에 익명·로그인 사용자에게 쓰기까지 허용됐다. 격리 복원본의 합성 교회 이름을 익명 역할로 변경하는 시험이 실제로 성공해 취약점을 확인했다. 시험 트랜잭션은 롤백했다.

`public_lookup_readonly.sql`은 두 뷰에 한해 PUBLIC·anon·authenticated의 테이블 권한 및 컬럼별 쓰기 권한을 회수하고 SELECT만 부여한다. 원본 교회·부서 테이블의 관리자 쓰기 권한과 RLS는 변경하지 않는다. 가입 전 조회에 필요한 제한된 공개 투영은 유지한다. [Supabase 권한 관리](https://supabase.com/docs/guides/database/postgres/roles).

단순히 security_invoker로 변경하면 익명 기반 테이블 RLS로 인해 가입 목록이 사라질 수 있어 이번 수정에 포함하지 않았다. 따라서 Supabase 진단의 definer view 2건은 남아 있다. 총 진단 167건(오류 분류 2·경고 160·정보 5)을 모두 해결했다고 주장하지 않는다. 공개 열을 늘리거나 뷰를 재생성할 때 공개 범위와 SELECT 전용 권한을 다시 검사해야 한다.

## 검증 결과

- 수정 전 합성 익명 UPDATE 성공을 실패 시험으로 재현.
- 수정 후 로컬·DEV에서 익명/로그인 조회, 활성 부서 필터 유지.
- 익명 UPDATE/INSERT, 로그인 DELETE 거부. 두 역할의 모든 유효 쓰기 권한과 컬럼 쓰기 권한 부재 검사 통과.
- DEV 합성 교회 잔여 0. 읽기 권한 true, INSERT/UPDATE/DELETE false 재조회.
- 독립 읽기 전용 조사 및 후보 리뷰에서 기존 호출자는 SELECT만 사용하고 정상 관리자는 원본 테이블을 사용하는 것을 확인. 리뷰 자체는 실행 검증을 대신하지 않으며 실행은 본 작업에서 별도 완료했다.

[수정 전](evidence/public-lookup-before-20260908.log), [수정 후 로컬](evidence/public-lookup-after-20260908.log), [DEV 검증](evidence/public-lookup-dev-20260908.json).

최신 재현 목록의 38단계에 포함했다. 이후 새 v4 백업 복원본에서 38단계 전체 적용·회귀 21개를 통과했다. 조회 계약을 변경하지 않아 클라이언트 수정은 필요하지 않다. 취약한 익명 쓰기를 되살리는 자동 롤백은 제공하지 않으며 최종 배포·복원 절차에서도 이 제한을 유지한다.
