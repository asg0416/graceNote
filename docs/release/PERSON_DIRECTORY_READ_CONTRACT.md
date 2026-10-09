# 정규 명부 읽기 계약 후보

이 문서는 `member_directory`를 즉시 삭제하거나 같은 이름의 view로 덮어쓰지 않고, canonical 사람·소속 자료를 앱과 관리자 화면에 공급하기 위한 1차 읽기 계약이다. 이번 단계는 설계와 후보 SQL만 포함하며 DB에 적용하지 않는다.

후보 파일은 [person_department_directory_read.sql](/Users/sujin/Documents/code_work/GraceNote/supabase/candidates/person_department_directory_read.sql)이다. `person_department_details.sql`과 최종 canonical RLS가 먼저 준비되어야 한다.

## 호출 계약

클라이언트는 다음 RPC만 명부 projection의 새 읽기 경로로 사용한다.

```text
get_person_department_directory(
  p_church_id,
  p_department_id = null,
  p_group_id = null,
  p_person_id = null,
  p_state = null,
  p_include_ended = true
)
```

`p_church_id`는 필수 범위다. `p_state`는 `current`, `dormant`, `ended`, `scheduled` 중 하나로 제한해 호출한다. `p_include_ended = false`는 `ended`만 제외하며, 과거 소속을 읽어야 하는 화면은 기본값 또는 `true`를 사용한다. 상태 필터와 범위 필터는 결과를 좁힐 뿐이며, `security_invoker` view와 underlying 테이블 RLS가 최종 접근 권한을 결정한다.

RPC와 view의 반환 열은 다음 의미를 갖는다.

| 반환 열 | 정본 | 기존 MD 대응 | 사용 규칙 |
| --- | --- | --- | --- |
| `membership_id` | `memberships.id` | 없음 | canonical 소속·기록 scope에 사용한다. |
| `legacy_member_directory_id` | `memberships.legacy_member_directory_id` | `member_directory.id` | nullable 호환 참조다. `membership_id`로 별칭을 만들거나 기록 key로 사용하지 않는다. |
| `person_id` | `people.id` | `member_directory.person_id` | 사람의 영속 ID다. 이름·전화번호로 재식별하지 않는다. |
| `church_id` | `memberships.church_id` | `member_directory.church_id` | 소속 당시 교회 범위다. `people.church_id` cache를 사용하지 않는다. |
| `department_id`, `department_name` | `memberships.department_id`, `departments.name` | `member_directory.department_id` | 부서 이름은 표시용이며 식별에는 ID를 사용한다. |
| `group_id`, `group_name` | `memberships.group_id`, `groups.name` | `member_directory.group_name` | 한 사람의 여러 조를 합치지 않는다. 조가 없는 소속은 `group_id/group_name = null`이다. |
| `profile_id`, `is_linked` | `people.primary_profile_id`, 파생 bool | `member_directory.profile_id`, `is_linked` | 계정 연결은 사람의 canonical profile link에서 파생한다. |
| `display_name`, `full_name` | `people.display_name` | `full_name` | 두 열은 표시 호환용 동일 값이다. |
| `phone`, `normalized_phone` | `people.normalized_phone` | `phone` | 사람 기본 전화번호다. 원본 MD 행의 전화번호를 다시 선택하지 않는다. |
| `role`, `role_in_group` | `memberships.role` | `role_in_group` | 두 열은 호환용 동일 값이다. |
| `status` | `memberships.status` | 간접적으로 `is_active` | 원시 소속 상태를 보존한다. |
| `membership_state` | 기간·상태·부서·조의 파생 분류 | `is_active` 보완 | `current`, `dormant`, `ended`, `scheduled`다. |
| `is_current`, `is_dormant`, `is_ended`, `is_scheduled` | `membership_state` 파생 | 없음 | 화면 필터용이다. 서로 배타적이다. |
| `is_active` | `memberships.status`와 시작·종료 기간 | `is_active` | status가 active이고 현재 기간이면 true다. 조/부서가 종료되어 `dormant`여도 소속 기간 자체가 유효하면 true일 수 있다. |
| `starts_at`, `joined_at` | `memberships.starts_at` | `joined_at` | 두 열은 호환용 동일 값이다. |
| `ends_at`, `left_at` | `memberships.ends_at` | `left_at` | 두 열은 호환용 동일 값이다. 종료 이력을 지우지 않는다. |
| `created_at`, `updated_at` | `memberships.created_at`, `memberships.updated_at` | MD `created_at`의 새 의미 | 소속 row의 생성·수정 시각이다. |
| `detail_created_at` | `person_department_details.created_at` | 없음 | 부서별 상세 row 생성 시각이다. |
| `family_name`, `spouse_name`, `children_info`, `notes` | `person_department_details` | 같은 이름의 MD 열 | person+department 범위의 상세다. 다른 부서의 값을 복사하지 않는다. |
| `birth_date`, `wedding_anniversary`, `avatar_url` | `people` | 같은 이름의 MD 열 | 사람 기본정보다. 소속 기간별 값으로 해석하지 않는다. |

반환 결과에는 의도적으로 bare `id` 열을 두지 않는다. 기존 모델의 `id` 한 필드에 두 ID를 넣으면 membership row와 legacy MD row가 섞여 기록·수정 대상을 잘못 잡을 수 있다. 기존 화면 모델을 바꿀 때는 `membershipId`와 `legacyMemberDirectoryId`를 분리한다.

## 상태와 이력

view는 `memberships`를 기준으로 하며 canonical membership 하나당 정확히 한 행을 만든다.

- `scheduled`: status가 `active`이고 `starts_at > now()`인 미래 소속이다. 미래 시작 시각만으로 `inactive`/`ended` 소속을 scheduled로 바꾸지 않는다.
- `ended`: `ends_at <= now()`이거나 `status = 'ended'`인 종료 이력이다. `inactive` 상태라도 종료 시각이 지났으면 ended다.
- `dormant`: 현재 기간이 남아 있지만 status가 active가 아니거나, 부서가 비활성·종료됐거나, 조가 비활성·시작 전·종료된 경우다. 부서/조가 없는 canonical 소속도 숨기지 않고 이 상태로 보존한다.
- `current`: active status와 현재 기간이며 부서와 연결된 조의 운영 기간도 현재인 소속이다.

조 운영 날짜는 기존 서비스 규칙과 맞춰 `(now() AT TIME ZONE 'Asia/Seoul')::date`로 비교한다. 소속 기간은 `timestamptz`로 비교한다. 종료된 부서·조 때문에 사람의 graduation history를 현재 명부에서 제거하지 않는다.

동일 person이 여러 부서·조·기간에 있으면 결과 행이 여러 개다. `DISTINCT ON (person_id)`나 “가장 최근 active 한 행” 선택을 추가하지 않는다. 관리자 이력, 졸업 이력, 조 이동 전후의 기록은 각각의 `membership_id`로 남는다.

`legacy_member_directory_id`가 null인 canonical 소속도 정상 반환한다. 반대로 MD에만 있고 canonical membership이 없는 행은 이 view가 추정해서 만들지 않는다. cutover 전 audit에서 별도로 해소하고, 그때까지 기존 MD fallback을 유지한다.

## 보안 경계

view는 `WITH (security_invoker = true)`이고 RPC는 `SECURITY INVOKER`다. 따라서 함수 소유자 권한으로 사람·부서·소속을 우회하지 않으며, `people`, `memberships`, `departments`, `groups`, `person_department_details` 각각의 RLS 결과가 그대로 적용된다. view와 함수에는 authenticated/service_role 읽기·실행만 부여하고 anon 및 쓰기 권한은 부여하지 않는다.

특히 `person_department_details`가 본인·master·승인 관리자·해당 부서 조장에게만 보이도록 정책된 경우, 상세 열만 null이 되는 것이 아니라 underlying RLS 설계에 따라 해당 join 결과가 제한될 수 있다. 최종 RLS review에서 “행을 보되 private 상세는 null”이 필요한지 정책을 확정하고, 이 view가 권한을 넓히는 방식으로 보완하지 않는다.

## 호출부 교체 mapping

읽기 전환은 아래 순서로 한다. 쓰기 RPC와 기존 record/snapshot FK는 별도 cutover에서 바꾸며 이번 계약이 이를 자동 전환하지 않는다.

| 영역 | 현재 경로 | 전환 방법 |
| --- | --- | --- |
| Flutter 명부·출석·기도 repository | `lib/core/repositories/grace_note_repository.dart`의 `member_directory` select/fallback | `p_church_id`와 화면의 부서·조·person 조건으로 RPC를 호출한다. 결과에서 `membership_id`를 canonical field로, `legacy_member_directory_id`를 legacy 표시/복구용으로만 저장한다. 기존 `directory_member_id` record는 별도 legacy key로 읽고 새 계약의 두 ID를 섞지 않는다. |
| Flutter providers | `lib/core/providers/data_providers.dart`의 MD stream | stream을 RPC 기반 family로 바꾸고 주차 roster는 현재 선택 주차의 membership period helper를 함께 적용한다. RPC 전체 history를 매 주 렌더링하지 않는다. |
| Flutter 관리자 상세 | `lib/features/admin/presentation/screens/admin_member_detail_screen.dart` | route parameter가 legacy MD ID인지 canonical membership/person인지 명시적으로 구분한다. RPC의 `p_person_id`로 history를 읽고, 표시용 legacy ID가 필요하면 결과의 별도 열을 사용한다. bare `id`로 재조회하지 않는다. |
| Admin members list/detail | `admin-web/src/app/members/page.tsx`, `admin-web/src/app/members/[id]/page.tsx` | member row 타입을 `membership_id`와 `legacy_member_directory_id`로 분리하고 RPC 결과를 list/detail 공통 source로 삼는다. writes는 `memberWriteRpc.ts`의 별도 전환 완료 전까지 기존 canonical write RPC를 유지한다. |
| Admin archive | `admin-web/src/app/archive/page.tsx` | `p_state='ended'` 또는 `p_include_ended=true` 결과를 archive model로 변환한다. archive row의 key는 membership_id이며, legacy MD ID가 없어도 사람·기간 이력을 표시한다. |
| Admin attendance/regrouping | `admin-web/src/app/attendance/page.tsx`, `admin-web/src/app/regrouping/page.tsx` | 주차 roster와 plan assignment는 `membership_id`, `person_id`, `group_id`, `department_id`를 사용한다. `source_member_directory_id`가 필요한 과거 assignment에는 `legacy_member_directory_id`를 별도 필드로 매핑하고 membership_id를 넣지 않는다. |
| Admin modals | `admin-web/src/components/MemberModal.tsx`, `SmartBatchModal.tsx` | 검색·중복 확인 결과를 RPC로 바꾸되, 선택 결과에 person/membership/legacy ID를 모두 명시한다. 이름·전화번호만으로 canonical 소속을 선택하지 않는다. |
| SMS/onboarding/scheduler | `supabase/functions/verify-sms/index.ts`, `supabase/functions/notify-scheduler` | canonical person과 membership을 기준으로 조회한다. MD 전용 family/contact match는 read contract가 대체하지 않으므로 별도 onboarding 정책과 write 전환 후 제거한다. |

기록 조회·저장(`attendance`, `prayer_entries`), 주차 snapshot, regrouping assignment, transfer의 FK에는 기록 당시의 `person_id`, `membership_id`, `recorded_group_id`, `recorded_department_id`를 그대로 보존한다. `legacy_member_directory_id`는 해당 레코드의 canonical membership을 찾는 보조 매핑으로만 사용할 수 있다.

## cutover 순서

1. canonical people/memberships와 `person_department_details`의 RLS 및 누락 membership audit을 끝낸다.
2. 후보 view/RPC를 별도 이름으로 적용하고, Flutter와 admin의 읽기 호출을 한 영역씩 바꾼다.
3. 기존 MD ID와 canonical membership ID가 섞이지 않는지 person·다중조·종료/복구·교회 격리 회귀를 확인한다.
4. live FK 소비자와 legacy RPC가 남아 있지 않은지 확인한 뒤에만 `member_directory` fallback과 테이블 퇴역을 별도 후보로 진행한다.

이 단계에서 `member_directory`를 view로 교체하거나 drop하지 않는다. 기존 MD 행 ID를 새 membership ID로 변환해 반환하는 호환 alias도 추가하지 않는다.
