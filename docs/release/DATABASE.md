# 현행 DB 관계와 person 개선 설계

기준일: 2026-09-07. 아래 핵심 관계는 DEV 개선 상태를 반영한다. 최초 운영 스키마는 evidence/schema-inventory-2026-09-07.json에 별도로 보존하며, 현재 DEV 41개 public 테이블의 열·외래키·함수 사용처는 evidence/dev-schema-current.json과 DATABASE_MAP.html에서 확인한다. 운영에는 이 개선 SQL을 배포하지 않았다.

## 핵심 관계

2026-09-08 내부 파일 관리 보완: `private.iam_media_ownership`은 IAM Storage 객체와 관리 교회·업로더를 연결한다. public에 노출되는 성도 데이터가 아니며 클라이언트 읽기/쓰기 권한이 없다. 사람이 전출하거나 관리자 역할이 바뀌어도 공용 파일의 관리 범위를 별도로 유지하기 위한 기록이다. [권한과 실제 검증](IAM_MEDIA_SECURITY.md).

### 사람과 소속

```mermaid
erDiagram
    people["people"] {
        uuid id
        uuid church_id
    }
    memberProfiles["member_profiles"] {
        uuid id
        uuid person_id
    }
    memberships["memberships"] {
        uuid id
        uuid person_id
        uuid church_id
        text status
    }
    profiles["profiles"] {
        uuid id
        uuid church_id
        uuid person_id
    }
    churches["churches"] {
        uuid id
    }
    departments["departments"] {
        uuid id
        uuid church_id
    }
    groups["groups"] {
        uuid id
        uuid church_id
    }
    churches |o..o{ departments : "church_id"
    churches |o..o{ groups : "church_id"
    departments |o..o{ groups : "department_id"
    people ||..o{ memberProfiles : "person_id"
    churches ||..o{ memberProfiles : "기록 당시 교회"
    profiles |o..o{ memberProfiles : "profile_id"
    churches ||..o{ memberships : "church_id"
    departments |o..o{ memberships : "department_id"
    groups |o..o{ memberships : "group_id"
    people ||..o{ memberships : "person_id"
    churches |o..o{ people : "현재 교회 호환 캐시"
    profiles |o..o{ people : "primary_profile_id"
    churches |o..o{ profiles : "church_id"
    departments |o..o{ profiles : "department_id"
    profiles |o..o{ profiles : "spouse_id"
```

도식의 자식 쪽은 외래키 기준의 다수 관계로 표현했다. 유일 제약에 따른 더 좁은 관계는 상세 DDL 검증 후 반영한다.

### 기록

```mermaid
erDiagram
    attendance["attendance"] {
        uuid id
        text status
        uuid person_id
    }
    prayerEntries["prayer_entries"] {
        uuid id
        text status
        uuid person_id
    }
    weeks["weeks"] {
        uuid id
        uuid church_id
    }
    people["people"] {
        uuid id
        uuid church_id
    }
    memberships["memberships"] {
        uuid id
        uuid person_id
        uuid church_id
        text status
    }
    groups["groups"] {
        uuid id
        uuid church_id
    }
    groups |o..o{ attendance : "group_id"
    memberships |o..o{ attendance : "membership_id"
    people |o..o{ attendance : "person_id"
    groups |o..o{ attendance : "recorded_group_id"
    weeks |o..o{ attendance : "week_id"
    groups |o..o{ memberships : "group_id"
    people ||..o{ memberships : "person_id"
    groups |o..o{ prayerEntries : "group_id"
    memberships |o..o{ prayerEntries : "membership_id"
    people |o..o{ prayerEntries : "person_id"
    groups |o..o{ prayerEntries : "recorded_group_id"
    weeks |o..o{ prayerEntries : "week_id"
```

도식의 자식 쪽은 외래키 기준의 다수 관계로 표현했다. 유일 제약에 따른 더 좁은 관계는 상세 DDL 검증 후 반영한다.

### 시즌

```mermaid
erDiagram
    regroupingSeasons["regrouping_seasons"] {
        uuid id
        uuid church_id
        text status
    }
    regroupingPlanGroups["regrouping_plan_groups"] {
        uuid id
    }
    regroupingPlanAssignments["regrouping_plan_assignments"] {
        uuid id
        uuid person_id
    }
    memberships["memberships"] {
        uuid id
        uuid person_id
        uuid church_id
        text status
    }
    people["people"] {
        uuid id
        uuid church_id
    }
    groups["groups"] {
        uuid id
        uuid church_id
    }
    groups |o..o{ memberships : "group_id"
    people ||..o{ memberships : "person_id"
    people ||..o{ regroupingPlanAssignments : "person_id"
    regroupingPlanGroups |o..o{ regroupingPlanAssignments : "plan_group_id"
    groups |o..o{ regroupingPlanAssignments : "previous_source_group_id"
    regroupingSeasons ||..o{ regroupingPlanAssignments : "season_id"
    memberships |o..o{ regroupingPlanAssignments : "source_membership_id"
    people |o..o{ regroupingPlanGroups : "leader_person_id"
    regroupingSeasons ||..o{ regroupingPlanGroups : "season_id"
    groups |o..o{ regroupingPlanGroups : "source_group_id"
```

도식의 자식 쪽은 외래키 기준의 다수 관계로 표현했다. 유일 제약에 따른 더 좁은 관계는 상세 DDL 검증 후 반영한다.

## 전체 외래키 목록

| 테이블 | 제약 | 관계 및 삭제 동작 |
| --- | --- | --- |
| ai_request_logs | ai_request_logs_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE SET NULL` |
| ai_request_logs | ai_request_logs_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| ai_request_logs | ai_request_logs_user_id_fkey | `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| attendance | attendance_directory_member_id_fkey | `FOREIGN KEY (directory_member_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| attendance | attendance_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| attendance | attendance_group_member_id_fkey | `FOREIGN KEY (group_member_id) REFERENCES group_members(id) ON DELETE SET NULL` |
| attendance | attendance_membership_id_fkey | `FOREIGN KEY (membership_id) REFERENCES memberships(id) ON DELETE SET NULL` |
| attendance | attendance_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE SET NULL` |
| attendance | attendance_recorded_department_id_fkey | `FOREIGN KEY (recorded_department_id) REFERENCES departments(id) ON DELETE SET NULL` |
| attendance | attendance_recorded_group_id_fkey | `FOREIGN KEY (recorded_group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| attendance | attendance_week_id_fkey | `FOREIGN KEY (week_id) REFERENCES weeks(id) ON DELETE CASCADE` |
| attendance_roster_snapshot_events | attendance_roster_snapshot_events_created_by_fkey | `FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE SET NULL` |
| attendance_roster_snapshot_events | attendance_roster_snapshot_events_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE SET NULL` |
| attendance_roster_snapshot_events | attendance_roster_snapshot_events_snapshot_id_fkey | `FOREIGN KEY (snapshot_id) REFERENCES attendance_roster_snapshots(id) ON DELETE CASCADE` |
| attendance_roster_snapshot_members | attendance_roster_snapshot_memb_legacy_member_directory_id_fkey | `FOREIGN KEY (legacy_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| attendance_roster_snapshot_members | attendance_roster_snapshot_members_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| attendance_roster_snapshot_members | attendance_roster_snapshot_members_membership_id_fkey | `FOREIGN KEY (membership_id) REFERENCES memberships(id) ON DELETE SET NULL` |
| attendance_roster_snapshot_members | attendance_roster_snapshot_members_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE RESTRICT` |
| attendance_roster_snapshot_members | attendance_roster_snapshot_members_snapshot_id_fkey | `FOREIGN KEY (snapshot_id) REFERENCES attendance_roster_snapshots(id) ON DELETE CASCADE` |
| attendance_roster_snapshots | attendance_roster_snapshots_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT` |
| attendance_roster_snapshots | attendance_roster_snapshots_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE RESTRICT` |
| attendance_roster_snapshots | attendance_roster_snapshots_generated_by_fkey | `FOREIGN KEY (generated_by) REFERENCES auth.users(id) ON DELETE SET NULL` |
| attendance_roster_snapshots | attendance_roster_snapshots_updated_by_fkey | `FOREIGN KEY (updated_by) REFERENCES auth.users(id) ON DELETE SET NULL` |
| attendance_roster_snapshots | attendance_roster_snapshots_week_id_fkey | `FOREIGN KEY (week_id) REFERENCES weeks(id) ON DELETE RESTRICT` |
| departments | departments_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| families | families_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| families | families_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| group_members | group_members_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE` |
| group_members | group_members_profile_id_fkey | `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| group_week_record_submissions | group_week_record_submissions_attendance_submitted_by_fkey | `FOREIGN KEY (attendance_submitted_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| group_week_record_submissions | group_week_record_submissions_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| group_week_record_submissions | group_week_record_submissions_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| group_week_record_submissions | group_week_record_submissions_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE CASCADE` |
| group_week_record_submissions | group_week_record_submissions_prayer_submitted_by_fkey | `FOREIGN KEY (prayer_submitted_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| group_week_record_submissions | group_week_record_submissions_week_id_fkey | `FOREIGN KEY (week_id) REFERENCES weeks(id) ON DELETE CASCADE` |
| groups | groups_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| groups | groups_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| iam_survey_responses | iam_survey_responses_message_id_fkey | `FOREIGN KEY (message_id) REFERENCES in_app_messages(id) ON DELETE CASCADE` |
| iam_survey_responses | iam_survey_responses_user_id_fkey | `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| in_app_messages | in_app_messages_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| in_app_messages | in_app_messages_created_by_fkey | `FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| in_app_messages | in_app_messages_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL` |
| inquiries | inquiries_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| inquiries | inquiries_user_id_fkey | `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| inquiry_responses | inquiry_responses_admin_id_fkey | `FOREIGN KEY (admin_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| inquiry_responses | inquiry_responses_inquiry_id_fkey | `FOREIGN KEY (inquiry_id) REFERENCES inquiries(id) ON DELETE CASCADE` |
| member_directory | member_directory_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| member_directory | member_directory_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| member_directory | member_directory_profile_id_fkey | `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| member_profiles | member_profiles_member_directory_id_fkey | `FOREIGN KEY (member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| member_profiles | member_profiles_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE` |
| member_profiles | member_profiles_profile_id_fkey | `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| memberships | memberships_archived_by_event_id_fkey | `FOREIGN KEY (archived_by_event_id) REFERENCES person_department_lifecycle_events(id) ON DELETE SET NULL` |
| memberships | memberships_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| memberships | memberships_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL` |
| memberships | memberships_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| memberships | memberships_legacy_group_member_id_fkey | `FOREIGN KEY (legacy_group_member_id) REFERENCES group_members(id) ON DELETE SET NULL` |
| memberships | memberships_legacy_member_directory_id_fkey | `FOREIGN KEY (legacy_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| memberships | memberships_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE` |
| memberships | memberships_restored_by_event_id_fkey | `FOREIGN KEY (restored_by_event_id) REFERENCES person_department_lifecycle_events(id) ON DELETE SET NULL` |
| newsletters | newsletters_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| newsletters | newsletters_week_id_fkey | `FOREIGN KEY (week_id) REFERENCES weeks(id) ON DELETE CASCADE` |
| no_meeting_days | no_meeting_days_created_by_fkey | `FOREIGN KEY (created_by) REFERENCES profiles(id)` |
| no_meeting_days | no_meeting_days_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| notice_reads | notice_reads_notice_id_fkey | `FOREIGN KEY (notice_id) REFERENCES notices(id) ON DELETE CASCADE` |
| notice_reads | notice_reads_user_id_fkey | `FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| notices | notices_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| notices | notices_created_by_fkey | `FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| notices | notices_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| people | people_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| people | people_primary_profile_id_fkey | `FOREIGN KEY (primary_profile_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| person_department_lifecycle_events | person_department_lifecycle_events_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| person_department_lifecycle_events | person_department_lifecycle_events_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| person_department_lifecycle_events | person_department_lifecycle_events_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE` |
| person_department_lifecycle_events | person_department_lifecycle_events_restored_from_event_id_fkey | `FOREIGN KEY (restored_from_event_id) REFERENCES person_department_lifecycle_events(id) ON DELETE SET NULL` |
| person_identifiers | person_identifiers_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE` |
| prayer_ai_backups | prayer_ai_backups_prayer_entry_id_fkey | `FOREIGN KEY (prayer_entry_id) REFERENCES prayer_entries(id) ON DELETE CASCADE` |
| prayer_entries | prayer_entries_author_id_fkey | `FOREIGN KEY (author_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_directory_member_id_fkey | `FOREIGN KEY (directory_member_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_group_id_fkey | `FOREIGN KEY (group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_member_id_fkey | `FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_membership_id_fkey | `FOREIGN KEY (membership_id) REFERENCES memberships(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_recorded_department_id_fkey | `FOREIGN KEY (recorded_department_id) REFERENCES departments(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_recorded_group_id_fkey | `FOREIGN KEY (recorded_group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| prayer_entries | prayer_entries_week_id_fkey | `FOREIGN KEY (week_id) REFERENCES weeks(id) ON DELETE CASCADE` |
| prayer_interactions | prayer_interactions_prayer_id_fkey | `FOREIGN KEY (prayer_id) REFERENCES prayer_entries(id) ON DELETE CASCADE` |
| prayer_interactions | prayer_interactions_profile_id_fkey | `FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE CASCADE` |
| profiles | profiles_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| profiles | profiles_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL` |
| profiles | profiles_family_id_fkey | `FOREIGN KEY (family_id) REFERENCES families(id) ON DELETE SET NULL` |
| profiles | profiles_id_fkey | `FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE` |
| profiles | profiles_spouse_id_fkey | `FOREIGN KEY (spouse_id) REFERENCES profiles(id) ON DELETE SET NULL` |
| regrouping_plan_assignments | regrouping_plan_assignments_person_id_fkey | `FOREIGN KEY (person_id) REFERENCES people(id) ON DELETE CASCADE` |
| regrouping_plan_assignments | regrouping_plan_assignments_plan_group_id_fkey | `FOREIGN KEY (plan_group_id) REFERENCES regrouping_plan_groups(id) ON DELETE CASCADE` |
| regrouping_plan_assignments | regrouping_plan_assignments_previous_source_group_id_fkey | `FOREIGN KEY (previous_source_group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| regrouping_plan_assignments | regrouping_plan_assignments_season_id_fkey | `FOREIGN KEY (season_id) REFERENCES regrouping_seasons(id) ON DELETE CASCADE` |
| regrouping_plan_assignments | regrouping_plan_assignments_source_member_directory_id_fkey | `FOREIGN KEY (source_member_directory_id) REFERENCES member_directory(id) ON DELETE SET NULL` |
| regrouping_plan_assignments | regrouping_plan_assignments_source_membership_id_fkey | `FOREIGN KEY (source_membership_id) REFERENCES memberships(id) ON DELETE SET NULL` |
| regrouping_plan_groups | regrouping_plan_groups_leader_person_id_fkey | `FOREIGN KEY (leader_person_id) REFERENCES people(id) ON DELETE SET NULL` |
| regrouping_plan_groups | regrouping_plan_groups_season_id_fkey | `FOREIGN KEY (season_id) REFERENCES regrouping_seasons(id) ON DELETE CASCADE` |
| regrouping_plan_groups | regrouping_plan_groups_source_group_id_fkey | `FOREIGN KEY (source_group_id) REFERENCES groups(id) ON DELETE SET NULL` |
| regrouping_seasons | regrouping_seasons_applied_by_fkey | `FOREIGN KEY (applied_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| regrouping_seasons | regrouping_seasons_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |
| regrouping_seasons | regrouping_seasons_created_by_fkey | `FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL` |
| regrouping_seasons | regrouping_seasons_department_id_fkey | `FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE CASCADE` |
| weeks | weeks_church_id_fkey | `FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE CASCADE` |

## 목표 구조와 이행 조건

- 사람의 동일성은 교회별 명부 행과 분리한다. 현재 people.church_id는 권한과 매칭에서 사용하므로 제거 또는 단순 변경만 해서는 안 된다.
- 현재 교회 소속과 교회 소속 이력을 별도 모델로 표현하고 기간 중복을 DB에서 막는다. 교회 이동 때 기존 attendance/prayer_entries의 기록 당시 교회 범위가 바뀌지 않아야 한다.
- 신규 교회가 이전 교회의 기도 원문·관리 메모를 읽지 못하도록 행 자체의 기록 교회 및 권한 검증이 필요하다.
- 교회 독립 person 식별정보 전체를 교회 관리자에게 공개하지 않는다. 현재 교회용 프로필과 당사자 본인 이력 조회를 구분한다.
- 기존 legacy FK는 person FK가 존재한다는 이유만으로 제거하지 않는다. 조회·저장·알림·복구 소비자를 모두 점검하고 한 경로씩 전환한다.
- 현재 person이 없는 출석/기도는 집계상 0건이지만 membership/기록 당시 교회·부서 정합성과 삭제 이력까지 완료한 것은 아니다.
- 이 문서는 설계 방향이다. 새 테이블·제약·마이그레이션을 아직 생성하거나 적용하지 않았다.



## 사람·계정·명부를 구분해서 읽는 방법

- `people.id`: 교회를 옮겨도 유지되는 사람 식별자. 현재 교회 캐시가 사람의 소유권이나 이력 공개 범위를 결정하지 않는다.
- `profiles.id`: 로그인 계정. `profiles.person_id`와 연결된 명부의 `person_id`는 항상 같아야 한다. 명부 여러 행이 같은 person을 참조하는 것은 같은 교회 안의 여러 부서/조 소속일 수 있다.
- `memberships`: 시작·종료가 있는 소속 이력. 같은 시점에 다른 교회 두 곳에 소속되지 않도록 DB 제약이 있다.
- `member_profiles`/`person_identifiers`: 기록된 교회의 상세 정보·출처 연결. 새 교회 관리자에게 이전 교회의 민감 상세 정보를 자동 공개하지 않는다.
- `member_directory`/`group_members`: 기존 화면과 RPC가 아직 사용하는 호환 명부·조원 구조. 현재 쓰기 의존성을 해소하기 전에는 테이블을 삭제하지 않는다.

## 정책·계정 삭제 관계

`service_policy_versions`의 현재 버전을 `user_policy_consents.policy_version`이 참조한다. 동의 이력과 탈퇴 요청은 인증 계정의 UUID로 연결된다. 가입 필수 동의는 서버에서 검증하며 민감정보 처리 범위의 전체 강제는 추가 검토 중이다.

`account_deletion_requests`는 요청·권한 이관 확인·처리·완료·취소 상태를 구분한다. 클라이언트는 직접 상태를 변경할 수 없다. 본인 접수와 취소 RPC만 제공하며 실제 삭제 처리기 구현은 진행 중이다. 요청 테이블이 존재한다는 사실만으로 계정 삭제 완료 기능이 제공되는 것은 아니다.

지도의 기능별 분류와 설명은 가독성을 위한 문서이며 Supabase 스키마를 물리적으로 나누었다는 뜻은 아니다. 모든 표를 한 화면에 배치하는 Supabase 시각화 대신 DATABASE_MAP.html에서 기능별로 검색하고 관련 관계만 읽을 수 있다. 최종 정리 후 실제 메타데이터로 다시 생성한다.
