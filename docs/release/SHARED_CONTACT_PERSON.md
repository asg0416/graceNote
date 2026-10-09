# 연락처 공유와 person 구분 검증

2026-09-08. DEV `eftdfxmdiefdduksdpwg`에 적용. 운영 미배포.

## 발견한 문제와 수정

관리자 실제 화면에서 같은 이름·연락처의 다른 사람 등록을 확인했으나 DB의 `check_phone_uniqueness`가 거절했다. 명부의 고유 제약도 이름·전화번호를 식별자로 사용했다.

- 명부 연락처는 공유 가능하다. 동일 person·교회·부서·조 중복은 person 기반 고유 제약으로 막는다. 계정의 인증 전화번호 고유 제약은 유지한다.
- 명시 person을 지정한 같은 소속 재사용은 이름·전화번호 변경과 무관하게 기존 명부를 수정한다. 이름·번호만으로 기존 person을 선택하지 않는다.
- OTP 인증만으로 동명이인 중 임의 person의 이력을 가져갈 수 있던 경로를 격리 DB에서 재현했다. `can_claim_verified_person`은 다른 일치 person이 있으면 거절한다. 비활성·다른 교회 후보도 검사한다.
- 본인의 이력 없는 임시 가입 person은 후보에서 제외한다. profile AFTER 트리거에서 임시 person 정리 전에도 정상 연결이 유지되도록 시험했다. 기존 이력이 있거나 다른 계정의 person이면 제외하지 않는다.
- `verify-sms`는 여러 person 또는 잘린 조회 결과를 한 사람의 여러 소속으로 반환하지 않는다. DEV 함수 버전 9에 반영했다. 기존 잘못된 임시 import map 경로 때문에 첫 배포가 실패했으며 명시 import map을 포함한 재시도는 성공했다.

## 검증 증거

로컬 24개 DB 회귀 통과: [결과](evidence/shared-contact-final-regressions-20260908.json). 명시 person 연락처 변경 후 소속 재사용 추가 검사: [결과](evidence/person-contact-explicit-edit-20260908.log). 신규 Edge 분기 3개 시험 및 Deno 검사 통과: [시험](evidence/person-contact-edge-tests-20260908.log), [검사](evidence/person-contact-edge-check-20260908.log).

DEV에서 합성 SQL 두 개를 실행 후 롤백했고 시험 교회 잔여는 0개다. 별도 실제 관리자 UI 시험 교회 `ab410000-0000-0000-0000-000000000001`에는 동일 이름·연락처 명부 2개/person 2개가 생성됐다. 이 UI 시험 데이터는 후속 수정·복구 검증용으로 아직 남아 있다. [DEV 재조회](evidence/shared-contact-dev-20260908.json).

독립 보안 조사 및 패치 검토를 수행했다. 후보 이름 비교의 표기 차이는 여전히 Edge의 정확 일치 조회와 DB 정규화 비교 사이에서 화면 안내 차이를 만들 수 있으나 최종 DB 연결은 차단된다. 동시 identity 변경과 claim 사이의 직렬화까지 검증한 것은 아니다. 전체 person 전환 완료 판정은 아니다.

## 재현 순서

person 재현 목록 41번 `unambiguous_verified_person_claim.sql`, 42번 `person_based_directory_assignment.sql`. 연락처 제약 완화 전 인증 보호 및 Edge 모호성 안내가 먼저 필요하다. 새 v5 복원본에서 42단계 전체 적용과 24개 회귀를 통과했다. [전체 적용](evidence/person-candidate-replay-20260908-v5.json), [최신 함수 포함 회귀](evidence/person-replay-v5-regressions-20260908.json). 최종 역방향 롤백 패키지는 남아 있다.
