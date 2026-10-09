-- Candidate test for weekly_joint_groups.sql.
-- Run only on an isolated local clone. The whole fixture is rolled back.
\set ON_ERROR_STOP on

begin;

grant usage on schema public, auth to authenticated;

insert into public.churches(id, name) values
  ('d1000000-0000-0000-0000-000000000001', '합조 테스트 교회 A'),
  ('d1000000-0000-0000-0000-000000000002', '합조 테스트 교회 B');

insert into public.departments(id, church_id, name) values
  ('d2000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '합조 테스트 부서 A'),
  ('d2000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000002', '합조 테스트 부서 B'),
  ('d2000000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000001', '합조 테스트 부서 C');

insert into public.groups(
  id, church_id, department_id, name, active_from, is_active
) values
  ('d3000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'A조', '2026-01-01', true),
  ('d3000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'B조', '2026-01-01', true),
  ('d3000000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000002', 'd2000000-0000-0000-0000-000000000002', '다른 교회 조', '2026-01-01', true),
  ('d3000000-0000-0000-0000-000000000004', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'C조', '2026-01-01', true),
  ('d3000000-0000-0000-0000-000000000005', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000003', 'D조', '2026-01-01', true);

insert into public.weeks(id, church_id, week_date, is_active) values
  ('d4000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', '2026-09-06', true),
  ('d4000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', '2026-09-13', true);

insert into public.people(id, church_id, display_name) values
  ('d5000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'A 조장'),
  ('d5000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'B 조장'),
  ('d5000000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000001', 'B 성도'),
  ('d5000000-0000-0000-0000-000000000004', 'd1000000-0000-0000-0000-000000000001', '일반 성도'),
  ('d5000000-0000-0000-0000-000000000005', 'd1000000-0000-0000-0000-000000000002', '다른 교회 성도'),
  ('d5000000-0000-0000-0000-000000000006', 'd1000000-0000-0000-0000-000000000001', 'C 조장'),
  ('d5000000-0000-0000-0000-000000000007', 'd1000000-0000-0000-0000-000000000001', 'D 조장'),
  ('d5000000-0000-0000-0000-000000000008', 'd1000000-0000-0000-0000-000000000001', 'A 일반 성도');

insert into auth.users(id, email, raw_user_meta_data) values
  ('d6000000-0000-0000-0000-000000000001', 'joint-a@example.invalid', '{"full_name":"A 조장"}'),
  ('d6000000-0000-0000-0000-000000000002', 'joint-b@example.invalid', '{"full_name":"B 조장"}'),
  ('d6000000-0000-0000-0000-000000000003', 'joint-member@example.invalid', '{"full_name":"일반 성도"}'),
  ('d6000000-0000-0000-0000-000000000004', 'joint-other-church@example.invalid', '{"full_name":"다른 교회 성도"}'),
  ('d6000000-0000-0000-0000-000000000005', 'joint-c-leader@example.invalid', '{"full_name":"C 조장"}'),
  ('d6000000-0000-0000-0000-000000000006', 'joint-d-leader@example.invalid', '{"full_name":"D 조장"}'),
  ('d6000000-0000-0000-0000-000000000007', 'joint-a-member@example.invalid', '{"full_name":"A 일반 성도"}');

update public.profiles
set full_name = case id
      when 'd6000000-0000-0000-0000-000000000001' then 'A 조장'
      when 'd6000000-0000-0000-0000-000000000002' then 'B 조장'
      when 'd6000000-0000-0000-0000-000000000003' then '일반 성도'
      when 'd6000000-0000-0000-0000-000000000004' then '다른 교회 성도'
      when 'd6000000-0000-0000-0000-000000000005' then 'C 조장'
      when 'd6000000-0000-0000-0000-000000000006' then 'D 조장'
      else 'A 일반 성도'
    end,
    person_id = case id
      when 'd6000000-0000-0000-0000-000000000001' then 'd5000000-0000-0000-0000-000000000001'::uuid
      when 'd6000000-0000-0000-0000-000000000002' then 'd5000000-0000-0000-0000-000000000002'::uuid
      when 'd6000000-0000-0000-0000-000000000003' then 'd5000000-0000-0000-0000-000000000004'::uuid
      when 'd6000000-0000-0000-0000-000000000004' then 'd5000000-0000-0000-0000-000000000005'::uuid
      when 'd6000000-0000-0000-0000-000000000005' then 'd5000000-0000-0000-0000-000000000006'::uuid
      when 'd6000000-0000-0000-0000-000000000006' then 'd5000000-0000-0000-0000-000000000007'::uuid
      else 'd5000000-0000-0000-0000-000000000008'::uuid
    end,
    church_id = case
      when id = 'd6000000-0000-0000-0000-000000000004' then 'd1000000-0000-0000-0000-000000000002'::uuid
      else 'd1000000-0000-0000-0000-000000000001'::uuid
    end,
    department_id = case
      when id = 'd6000000-0000-0000-0000-000000000004' then 'd2000000-0000-0000-0000-000000000002'::uuid
      when id = 'd6000000-0000-0000-0000-000000000006' then 'd2000000-0000-0000-0000-000000000003'::uuid
      else 'd2000000-0000-0000-0000-000000000001'::uuid
    end,
    is_onboarding_complete = true
where id in (
  'd6000000-0000-0000-0000-000000000001',
  'd6000000-0000-0000-0000-000000000002',
  'd6000000-0000-0000-0000-000000000003',
  'd6000000-0000-0000-0000-000000000004',
  'd6000000-0000-0000-0000-000000000005',
  'd6000000-0000-0000-0000-000000000006',
  'd6000000-0000-0000-0000-000000000007'
);

insert into public.member_directory(
  id, church_id, department_id, full_name, group_name, role_in_group,
  profile_id, person_id, is_active
) values
  ('d7000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'B 조장', 'B조', 'leader', 'd6000000-0000-0000-0000-000000000002', 'd5000000-0000-0000-0000-000000000002', true),
  ('d7000000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'B 성도', 'B조', 'member', null, 'd5000000-0000-0000-0000-000000000003', true),
  ('d7000000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'C 조장', 'C조', 'leader', 'd6000000-0000-0000-0000-000000000005', 'd5000000-0000-0000-0000-000000000006', true),
  ('d7000000-0000-0000-0000-000000000004', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000003', 'D 조장', 'D조', 'leader', 'd6000000-0000-0000-0000-000000000006', 'd5000000-0000-0000-0000-000000000007', true),
  ('d7000000-0000-0000-0000-000000000005', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'A 일반 성도', 'A조', 'member', 'd6000000-0000-0000-0000-000000000007', 'd5000000-0000-0000-0000-000000000008', true);

-- The member_directory fixture trigger creates B memberships. Keep the
-- canonical A membership explicit and rename the generated B rows so payload
-- assertions can use stable IDs without racing that trigger.
insert into public.memberships(
  id, person_id, church_id, department_id, group_id, role, status,
  starts_at, ends_at, legacy_member_directory_id
) values
  ('d8000000-0000-0000-0000-000000000001', 'd5000000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'd2000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000001', 'leader', 'active', '2026-01-01', null, null);

update public.memberships
set id = 'd8000000-0000-0000-0000-000000000002',
    person_id = 'd5000000-0000-0000-0000-000000000002',
    church_id = 'd1000000-0000-0000-0000-000000000001',
    department_id = 'd2000000-0000-0000-0000-000000000001',
    group_id = 'd3000000-0000-0000-0000-000000000002',
    role = 'leader',
    status = 'active',
    starts_at = '2026-01-01',
    ends_at = null
where legacy_member_directory_id = 'd7000000-0000-0000-0000-000000000001';

update public.memberships
set id = 'd8000000-0000-0000-0000-000000000003',
    person_id = 'd5000000-0000-0000-0000-000000000003',
    church_id = 'd1000000-0000-0000-0000-000000000001',
    department_id = 'd2000000-0000-0000-0000-000000000001',
    group_id = 'd3000000-0000-0000-0000-000000000002',
    role = 'member',
    status = 'active',
    starts_at = '2026-01-01',
    ends_at = null
where legacy_member_directory_id = 'd7000000-0000-0000-0000-000000000002';

update public.memberships
set id = 'd8000000-0000-0000-0000-000000000004',
    person_id = 'd5000000-0000-0000-0000-000000000006',
    church_id = 'd1000000-0000-0000-0000-000000000001',
    department_id = 'd2000000-0000-0000-0000-000000000001',
    group_id = 'd3000000-0000-0000-0000-000000000004',
    role = 'leader',
    status = 'active',
    starts_at = '2026-09-07T00:00:00+09:00',
    ends_at = null
where legacy_member_directory_id = 'd7000000-0000-0000-0000-000000000003';

update public.memberships
set id = 'd8000000-0000-0000-0000-000000000005',
    person_id = 'd5000000-0000-0000-0000-000000000007',
    church_id = 'd1000000-0000-0000-0000-000000000001',
    department_id = 'd2000000-0000-0000-0000-000000000003',
    group_id = 'd3000000-0000-0000-0000-000000000005',
    role = 'leader',
    status = 'active',
    starts_at = '2026-01-01',
    ends_at = null
where legacy_member_directory_id = 'd7000000-0000-0000-0000-000000000004';

update public.memberships
set id = 'd8000000-0000-0000-0000-000000000006',
    person_id = 'd5000000-0000-0000-0000-000000000008',
    church_id = 'd1000000-0000-0000-0000-000000000001',
    department_id = 'd2000000-0000-0000-0000-000000000001',
    group_id = 'd3000000-0000-0000-0000-000000000001',
    role = 'member',
    status = 'active',
    starts_at = '2026-01-01',
    ends_at = null
where legacy_member_directory_id = 'd7000000-0000-0000-0000-000000000005';

-- Seed published entries before creating the joint row so the same-department
-- leader branch is tested independently of joint access.
insert into public.prayer_entries(
  week_id, group_id, member_id, directory_member_id, content, status,
  person_id, membership_id, recorded_group_id, recorded_department_id
) values
  ('d4000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000002', 'd6000000-0000-0000-0000-000000000002', 'd7000000-0000-0000-0000-000000000001', 'B조 공개 기도', 'published', 'd5000000-0000-0000-0000-000000000002', 'd8000000-0000-0000-0000-000000000002', 'd3000000-0000-0000-0000-000000000002', 'd2000000-0000-0000-0000-000000000001'),
  ('d4000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000004', 'd6000000-0000-0000-0000-000000000005', 'd7000000-0000-0000-0000-000000000003', 'C조 공개 기도', 'published', 'd5000000-0000-0000-0000-000000000006', 'd8000000-0000-0000-0000-000000000004', 'd3000000-0000-0000-0000-000000000004', 'd2000000-0000-0000-0000-000000000001'),
  ('d4000000-0000-0000-0000-000000000001', 'd3000000-0000-0000-0000-000000000005', 'd6000000-0000-0000-0000-000000000006', 'd7000000-0000-0000-0000-000000000004', 'D조 공개 기도', 'published', 'd5000000-0000-0000-0000-000000000007', 'd8000000-0000-0000-0000-000000000005', 'd3000000-0000-0000-0000-000000000005', 'd2000000-0000-0000-0000-000000000003');

set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000001"}', true);

-- Published prayer visibility follows the canonical church/department policy:
-- a leader may read every published entry in the same department, including
-- a leader whose membership starts on that week's Monday; a regular member
-- is limited to the member's current group.
do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id = 'd3000000-0000-0000-0000-000000000002';
  if v_count <> 1 then
    raise exception 'FAIL: same-department leader cannot see B published prayer (got %)', v_count;
  end if;

  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id = 'd3000000-0000-0000-0000-000000000004';
  if v_count <> 1 then
    raise exception 'FAIL: Monday-start C leader cannot see C published prayer (got %)', v_count;
  end if;

  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id = 'd3000000-0000-0000-0000-000000000005';
  if v_count <> 0 then
    raise exception 'FAIL: same-church different-department prayer leaked to A leader';
  end if;
end $$;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000007"}', true);
do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id in (
      'd3000000-0000-0000-0000-000000000002',
      'd3000000-0000-0000-0000-000000000004',
      'd3000000-0000-0000-0000-000000000005'
    );
  if v_count <> 0 then
    raise exception 'FAIL: regular A member can see published prayer from another group';
  end if;
end $$;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000006"}', true);
do $$
declare
  v_count integer;
begin
  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id = 'd3000000-0000-0000-0000-000000000002';
  if v_count <> 0 then
    raise exception 'FAIL: different-department D leader can see B published prayer';
  end if;

  select count(*) into v_count
  from public.prayer_entries
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and group_id = 'd3000000-0000-0000-0000-000000000005';
  if v_count <> 1 then
    raise exception 'FAIL: D leader cannot see own department published prayer (got %)', v_count;
  end if;
end $$;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000001"}', true);

do $$
declare
  v_joint_id uuid;
  v_count integer;
  v_can_act boolean;
  v_attendance_group uuid;
  v_attendance_recorded_group uuid;
  v_attendance_person uuid;
  v_attendance_membership uuid;
  v_prayer_group uuid;
  v_prayer_recorded_group uuid;
  v_prayer_membership uuid;
  v_rejected boolean;
begin
  select id into v_joint_id
  from public.create_weekly_joint_group(
    'd1000000-0000-0000-0000-000000000001',
    'd2000000-0000-0000-0000-000000000001',
    'd4000000-0000-0000-0000-000000000001',
    'd3000000-0000-0000-0000-000000000001',
    'd3000000-0000-0000-0000-000000000002'
  );
  if v_joint_id is null then raise exception 'FAIL: A leader could not create joint row'; end if;

  select count(*) into v_count
  from public.get_weekly_joint_group_roster(v_joint_id);
  if v_count <> 2 then raise exception 'FAIL: expected B week roster of 2, got %', v_count; end if;

  if exists (
    select 1 from public.get_weekly_joint_group_roster(v_joint_id)
    where group_id <> 'd3000000-0000-0000-0000-000000000002'
  ) then
    raise exception 'FAIL: joint roster returned a non-B group';
  end if;

  select public.can_act_for_weekly_joint_source(
    'd3000000-0000-0000-0000-000000000002',
    'd4000000-0000-0000-0000-000000000002',
    'd1000000-0000-0000-0000-000000000001'
  ) into v_can_act;
  if v_can_act then raise exception 'FAIL: A authority expanded into another week'; end if;

  perform public.save_weekly_joint_group_records(
    v_joint_id,
    jsonb_build_array(
      jsonb_build_object(
        'directory_member_id', 'd7000000-0000-0000-0000-000000000001',
        'person_id', 'd5000000-0000-0000-0000-000000000002',
        'membership_id', 'd8000000-0000-0000-0000-000000000002',
        'status', 'present'
      ),
      jsonb_build_object(
        'directory_member_id', 'd7000000-0000-0000-0000-000000000002',
        'person_id', 'd5000000-0000-0000-0000-000000000003',
        'membership_id', 'd8000000-0000-0000-0000-000000000003',
        'status', 'absent'
      )
    ),
    jsonb_build_array(
      jsonb_build_object(
        'directory_member_id', 'd7000000-0000-0000-0000-000000000002',
        'person_id', 'd5000000-0000-0000-0000-000000000003',
        'membership_id', 'd8000000-0000-0000-0000-000000000003',
        'content', 'B조를 위해 기도합니다.',
        'status', 'published'
      )
    )
  );

  select a.group_id, a.recorded_group_id, a.person_id, a.membership_id
    into v_attendance_group, v_attendance_recorded_group,
         v_attendance_person, v_attendance_membership
  from public.attendance a
  where a.weekly_joint_group_id = v_joint_id
  limit 1;
  if v_attendance_group is distinct from 'd3000000-0000-0000-0000-000000000002'
      or v_attendance_recorded_group is distinct from 'd3000000-0000-0000-0000-000000000002'
      or v_attendance_person is null
      or v_attendance_membership is null then
    raise exception 'FAIL: attendance ownership did not remain on B';
  end if;

  select p.group_id, p.recorded_group_id, p.membership_id
    into v_prayer_group, v_prayer_recorded_group, v_prayer_membership
  from public.prayer_entries p
  where p.weekly_joint_group_id = v_joint_id
  limit 1;
  if v_prayer_group is distinct from 'd3000000-0000-0000-0000-000000000002'
      or v_prayer_recorded_group is distinct from 'd3000000-0000-0000-0000-000000000002'
      or v_prayer_membership is null then
    raise exception 'FAIL: prayer ownership did not remain on B';
  end if;

  select count(*) into v_count
  from public.group_week_record_submissions s
  where s.week_id = 'd4000000-0000-0000-0000-000000000001'
    and s.group_id = 'd3000000-0000-0000-0000-000000000002';
  if v_count <> 1 then raise exception 'FAIL: B submission marker missing'; end if;

  -- A retains read/edit access after the marker is written.
  select count(*) into v_count
  from public.attendance a
  where a.weekly_joint_group_id = v_joint_id;
  if v_count <> 2 then raise exception 'FAIL: A lost post-submit attendance read'; end if;
  update public.attendance
     set status = 'late'
   where weekly_joint_group_id = v_joint_id
     and directory_member_id = 'd7000000-0000-0000-0000-000000000001';

  -- A cannot rewrite a B row into A ownership.
  v_rejected := false;
  begin
    update public.attendance
       set group_id = 'd3000000-0000-0000-0000-000000000001',
           recorded_group_id = 'd3000000-0000-0000-0000-000000000001'
     where weekly_joint_group_id = v_joint_id
       and directory_member_id = 'd7000000-0000-0000-0000-000000000001';
  exception when others then
    v_rejected := true;
  end;
  if not v_rejected then raise exception 'FAIL: A ownership rewrite was accepted'; end if;
end $$;

-- B can still inspect and edit the same rows through the ordinary leader path.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000002"}', true);
do $$
declare
  v_count integer;
  v_joint_id uuid;
begin
  select id into v_joint_id
  from public.weekly_joint_groups
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and source_group_id = 'd3000000-0000-0000-0000-000000000002';
  select count(*) into v_count from public.attendance where weekly_joint_group_id = v_joint_id;
  if v_count <> 2 then raise exception 'FAIL: B lost post-submit attendance read'; end if;
  update public.prayer_entries
     set content = 'B 조장이 확인한 기도 제목입니다.'
   where weekly_joint_group_id = v_joint_id;
end $$;

-- A different church cannot see or use the agreement.
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"d6000000-0000-0000-0000-000000000004"}', true);
do $$
declare
  v_count integer;
  v_joint_id uuid;
begin
  select id into v_joint_id
  from public.weekly_joint_groups
  where week_id = 'd4000000-0000-0000-0000-000000000001'
    and source_group_id = 'd3000000-0000-0000-0000-000000000002';
  if v_joint_id is not null then raise exception 'FAIL: cross-church agreement is visible'; end if;
  select count(*) into v_count from public.attendance
  where weekly_joint_group_id in (
    select id from public.weekly_joint_groups
    where source_group_id = 'd3000000-0000-0000-0000-000000000002'
  );
  if v_count <> 0 then raise exception 'FAIL: cross-church record is visible'; end if;
end $$;

reset role;
rollback;
