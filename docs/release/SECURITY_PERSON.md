# person 권한 수정 검증 기록

기준일: 2026-09-07. **이번에 재현한 person 쓰기·자기 권한 승격·OTP 접근 문제는 개발 환경에서 수정 및 검증했다.** 운영에는 적용하지 않았다. 전체 서비스 보안 감사와 출시 검증 완료를 의미하지 않는다.

변경 SQL은 `supabase/candidates/verified_phone_identity.sql`, `supabase/candidates/protect_person_write_boundaries.sql`에 보관한다. 개발 DB에는 두 파일 순서대로 적용했다. 최종 배포 마이그레이션 정리는 전체 검증 후 수행한다.

## 재현한 문제

`phase2_upsert_person`은 익명 실행 권한과 SECURITY DEFINER 권한을 함께 가지고 있었다. 합성 person을 익명으로 생성하고 같은 ID의 교회를 다른 교회로 덮어쓸 수 있음을 실제 SQL로 확인했다. 모든 테스트 데이터는 롤백했다. [수정 전 증거](evidence/person-boundary-before.log)

`upsert_member_person_membership`은 인증 여부와 기존·목적 명부의 관리 범위 검사가 없었다. 내부 함수를 직접 호출하지 않아도 관리 범위 밖 person을 전달할 수 있었다.

## 현재 후보

`supabase/candidates/protect_person_write_boundaries.sql`은 내부 함수의 PUBLIC·anon·authenticated 실행 권한을 회수하고 외부 RPC에서 기존 명부와 목적 조를 모두 검사한다. 부서·교회 일치, person의 기존 교회, 연결된 다른 계정 여부를 검사한다. person의 교회 값을 일반 upsert로 변경하지 않는다.

독립 검토로 발견한 두 문제를 보완했다.

- 신규 명부에 타 조 person ID 또는 profile ID를 지정하는 우회에 person 관리 범위 검사를 추가했다.
- 기존 명부 person과 가입 계정 person이 다르다는 이유만으로 관리자 계정 연결을 거부하던 조건을 제거했다. 명부의 기존 person 연결 보호는 유지한다.

수정은 일반 저장 API의 인자·반환 구조를 유지한다. 이름·전화 자동 매칭이나 교회 이동·person 병합 전체를 완성한 것은 아니다.

## 실행한 검증

로컬 PostgreSQL 17 복제 DB에서 `supabase/tests/person_write_boundaries.sql`을 실행했다. 합성 교회·계정·조·명부만 만들고 마지막에 ROLLBACK한다. 중간 오류는 즉시 실패 처리한다.

| 검증 | 결과 |
| --- | --- |
| 함수 정의 적용·문법 | 통과 |
| 익명 내부 함수 호출 | 차단 |
| 인증 사용자 내부 함수 호출 | 차단 |
| 일반 교인의 명부 저장 | 차단 |
| 조장의 담당 조원 등록·수정 | 통과 |
| 조장의 관리 범위 밖 이동 | 차단 |
| 새 명부에 다른 person 지정 | 차단 |
| 같은 공격의 profile ID 변형 | 차단 |
| 관리자 미배정 명부 생성 | 통과 |
| 관리자 기존 가입 계정 연결 | 통과 |
| 다른 교회 부서 지정·관리자 타 교회 저장 | 차단 |
| 기존 person 교회 덮어쓰기 | 차단 |

[수정 후 실행 결과](evidence/person-boundary-after.log). Flutter 테스트 31개, 관리자 테스트 92개와 TypeScript 검사도 통과했다. 이 테스트들이 모든 RLS 우회를 증명하지는 않는다.

## 추가 우회와 가입 호환성 보완

첫 후보에서는 자기 프로필의 `is_master` 승격과 직접 명부 INSERT 우회가 실제로 남았다. [재현 결과](evidence/person-alternate-before.log). 이를 닫기 위해 profiles의 권한 필드, group_members의 역할 변경, member_directory의 person 연결을 BEFORE 트리거에서 검사한다. RPC는 검사 전에 person을 먼저 변경하지 않도록 정리했다.

강화된 검사만 적용하면 기존 SMS 인증 후 가입 완료도 거부되는 호환성 문제가 확인됐다. [중간 후보 검사](evidence/person-onboarding-compatibility.log). 기존 인증 함수가 성공 증거를 DB에 남기지 않았기 때문이다. 다음을 함께 보완했다.

- OTP는 요청한 로그인 계정에 연결하고 일반 사용자의 테이블 읽기·쓰기를 회수한다.
- 인증 성공 시 서버 전용 영역에 10분 유효한 전화 소유 확인을 기록한다. 검증된 전화·이름·기존 person이 일치할 때만 미연결 person을 연결할 수 있다.
- 인증번호는 행 잠금 아래 한 번만 소비하며 오입력 5회와 만료를 검사한다.
- 가입 요청의 임의 메타데이터에 포함된 전화번호는 인증된 값으로 저장하지 않는다.
- 고정 인증번호 우회와 인증번호 로그 출력을 제거했다. 개발 문자 발송은 계속 HTTP 503으로 차단한다.
- 서버 인증 함수의 기존 `@ts-nocheck`를 제거하고 타입 검사를 통과했다.

[전화 인증·가입 회귀](evidence/verified-phone-onboarding.log): 다른 계정의 코드 사용, 사용자 OTP 조회·위조, 직접 검증 RPC, 만료·오입력·재사용 차단을 확인했다. 정상 인증 후 기존 가입 저장과 사전 지정된 조장 역할 연결은 통과했다.

## 개발 API 검증

합성 계정과 코드만 사용했다. 외부 문자·메일을 보내지 않았다. `verify-sms`와 발송 차단이 포함된 `send-sms`를 개발 프로젝트에만 배포했다. [HTTP 결과](evidence/dev-person-http-test.json)

| 요청 | 결과 |
| --- | --- |
| 자기 최고 관리자 승격 | 403 |
| 인증번호 테이블 조회 | 403 |
| 내부 person RPC 직접 호출 | 403 |
| 비로그인 SMS 검증 | 401 |
| 개발 SMS 발송 | 503, 차단 유지 |
| 올바른 합성 인증번호 검증 | 200 |
| 같은 번호 재사용 | 400 |
| 인증 후 가입 완료·사전 지정 조장 연결 | 성공 |

## 수행 명령과 한계

로컬에서는 두 SQL 파일 적용 후 `psql -v ON_ERROR_STOP=1`로 `supabase/tests/person_write_boundaries.sql`, `supabase/tests/verified_phone_onboarding.sql`을 실행했다. 모두 롤백으로 종료했다. `deno check` 두 인증 함수, Flutter 테스트 31개, 관리자 테스트 92개, TypeScript 검사, Flutter 웹 및 관리자 웹 빌드가 통과했다.

원래 익명 person 쓰기·교회 덮어쓰기는 로컬에서 재현했으며 수정 후 차단됐다. 개발 HTTP에서도 내부 RPC 접근 차단을 확인했다. 관리자·조장 명부 저장, 기존 계정 연결, 일반 프로필 수정, 검증된 가입·조장 연결이 유지됨을 각각 테스트했다.

실제 SMS 공급자의 발송, Android 실기기, 전체 소셜 로그인, 교회 이동·중복 person 병합·탈퇴는 이 검증에 포함되지 않았다. Supabase 진단에는 별도 기존 항목이 남아 있으며, 특히 다른 SECURITY DEFINER 함수들의 호출자 검사를 후속 점검한다. SQL과 인증 함수는 하나의 배포 묶음으로 관리해야 한다.
