-- Department-scoped graduation and intake regression.
-- Run only against an isolated local clone. The candidate is installed before
-- the fixture transaction; all fixture data and assertions are rolled back.
\set ON_ERROR_STOP on
\ir ../candidates/department_transfers.sql

begin;

insert into public.churches(id, name) values
  ('d1000000-0000-0000-0000-000000000001', 'Synthetic graduation church'),
  ('d1000000-0000-0000-0000-000000000002', 'Synthetic other church');

insert into public.departments(id, church_id, name) values
  ('d1100000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'Synthetic source department'),
  ('d1100000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'Synthetic destination department'),
  ('d1100000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000002', 'Synthetic other church department');

insert into public.groups(id, church_id, department_id, name) values
  ('d1200000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'd1100000-0000-0000-0000-000000000001', 'Synthetic source group'),
  ('d1200000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'd1100000-0000-0000-0000-000000000002', 'Synthetic destination group'),
  ('d1200000-0000-0000-0000-000000000003', 'd1000000-0000-0000-0000-000000000002', 'd1100000-0000-0000-0000-000000000003', 'Synthetic other group');

insert into auth.users(id, email, raw_user_meta_data) values
  ('d1300000-0000-0000-0000-000000000001', 'graduation-admin@example.invalid', '{"full_name":"Synthetic graduation admin"}'),
  ('d1300000-0000-0000-0000-000000000002', 'graduation-member@example.invalid', '{"full_name":"Synthetic graduation member"}');

update public.profiles
set church_id = 'd1000000-0000-0000-0000-000000000001',
    role = 'admin',
    admin_status = 'approved',
    is_onboarding_complete = true
where id = 'd1300000-0000-0000-0000-000000000001';
-- Existing full administrator fixtures need an explicit scope after cutover.
DO $$ BEGIN
 IF to_regclass('public.account_admin_scopes') IS NOT NULL THEN
  INSERT INTO public.account_admin_scopes(account_id,church_id,department_id,scope_role)
  VALUES ('d1300000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d1100000-0000-0000-0000-000000000001','department_pastor'),
  ('d1300000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','d1100000-0000-0000-0000-000000000002','department_officer');
 END IF;
END $$;


update public.profiles
set church_id = 'd1000000-0000-0000-0000-000000000001',
    is_onboarding_complete = true
where id = 'd1300000-0000-0000-0000-000000000002';

insert into public.people(id, church_id, display_name, normalized_phone) values
  ('d1400000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'Synthetic graduate one', '01011112222'),
  ('d1400000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'Synthetic graduate two', '01033334444');

insert into public.memberships(
  person_id, church_id, department_id, group_id, role, status, starts_at
) values
  ('d1400000-0000-0000-0000-000000000001', 'd1000000-0000-0000-0000-000000000001', 'd1100000-0000-0000-0000-000000000001', 'd1200000-0000-0000-0000-000000000001', 'member', 'active', '2026-01-01T00:00:00+09:00'),
  ('d1400000-0000-0000-0000-000000000002', 'd1000000-0000-0000-0000-000000000001', 'd1100000-0000-0000-0000-000000000001', 'd1200000-0000-0000-0000-000000000001', 'member', 'active', '2026-01-01T00:00:00+09:00');

create temporary table graduation_people_before as
select id, church_id, display_name, normalized_phone
from public.people
where id in (
  'd1400000-0000-0000-0000-000000000001',
  'd1400000-0000-0000-0000-000000000002'
);

create temporary table graduation_memberships_before as
select id, person_id, church_id, department_id, group_id, starts_at, ends_at, status
from public.memberships
where person_id in (
  'd1400000-0000-0000-0000-000000000001',
  'd1400000-0000-0000-0000-000000000002'
);

grant select on graduation_people_before, graduation_memberships_before to authenticated;

set local role anon;
do $$ begin
  begin
    perform public.graduate_department_members(
      'd1000000-0000-0000-0000-000000000001',
      'd1100000-0000-0000-0000-000000000001',
      2026,
      null
    );
    raise exception 'FAIL: anonymous graduation was accepted';
  exception when insufficient_privilege then
    raise notice 'PASS: anonymous graduation is denied';
  end;
end $$;
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
do $$ begin
  begin
    perform public.graduate_department_members(
      'd1000000-0000-0000-0000-000000000001',
      'd1100000-0000-0000-0000-000000000001',
      2026,
      null
    );
    raise exception 'FAIL: ordinary member graduation was accepted';
  exception when insufficient_privilege then
    raise notice 'PASS: ordinary member graduation is denied';
  end;
end $$;

select set_config('request.jwt.claims', '{"sub":"d1300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select * from public.graduate_department_members(
  'd1000000-0000-0000-0000-000000000001',
  'd1100000-0000-0000-0000-000000000001',
  2026,
  null
);

-- Physical preservation checks run with the test owner, independently of the
-- current-affiliation people policy that intentionally hides graduated rows.
reset role;

do $$ declare v_transfer_id uuid; v_count integer; begin
  select t.id, count(tm.id)::integer
  into v_transfer_id, v_count
  from public.department_transfers t
  left join public.department_transfer_members tm on tm.transfer_id = t.id
  where t.church_id = 'd1000000-0000-0000-0000-000000000001'
    and t.source_department_id = 'd1100000-0000-0000-0000-000000000001'
    and t.graduation_year = 2026
  group by t.id;
  if v_transfer_id is null or v_count <> 2 then raise exception 'FAIL: graduation batch grouping'; end if;
  if exists (
    select 1
    from public.memberships m
    where m.person_id in (
      'd1400000-0000-0000-0000-000000000001',
      'd1400000-0000-0000-0000-000000000002'
    )
      and m.church_id = 'd1000000-0000-0000-0000-000000000001'
      and m.department_id = 'd1100000-0000-0000-0000-000000000001'
      and m.status = 'active'
  ) then raise exception 'FAIL: source department still active'; end if;
  if exists (
    select 1
    from public.person_department_lifecycle_events e
    where e.person_id in (
      'd1400000-0000-0000-0000-000000000001',
      'd1400000-0000-0000-0000-000000000002'
    )
      and e.action = 'archive'
      and (e.metadata ->> 'department_transfer_id')::uuid <> v_transfer_id
  ) then raise exception 'FAIL: lifecycle event was not linked to transfer'; end if;
  if exists (
    (select * from graduation_people_before except select id, church_id, display_name, normalized_phone from public.people where id in ('d1400000-0000-0000-0000-000000000001','d1400000-0000-0000-0000-000000000002'))
    union all
    (select id, church_id, display_name, normalized_phone from public.people where id in ('d1400000-0000-0000-0000-000000000001','d1400000-0000-0000-0000-000000000002') except select * from graduation_people_before)
  ) then raise exception 'FAIL: graduation changed person identity'; end if;
  if exists (
    select 1
    from graduation_memberships_before b
    left join public.memberships m on m.id = b.id
    where m.id is null or m.person_id is distinct from b.person_id
      or m.church_id is distinct from b.church_id
      or m.department_id is distinct from b.department_id
      or m.group_id is distinct from b.group_id
      or m.starts_at is distinct from b.starts_at
      or m.status <> 'inactive'
      or m.ends_at is null
  ) then raise exception 'FAIL: historical source membership was rewritten'; end if;
end $$;

-- An approved administrator must still be able to render the pending names
-- after the source membership has ended.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
do $$ begin
  if (select count(*) from public.department_transfer_members) <> 0
     or (select count(*) from public.people where id in (
       'd1400000-0000-0000-0000-000000000001',
       'd1400000-0000-0000-0000-000000000002'
     )) <> 0 then
    raise exception 'FAIL: ordinary member can read graduation batch';
  end if;
end $$;

select set_config('request.jwt.claims', '{"sub":"d1300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
do $$ begin
  if (select count(*) from public.people p
      join public.department_transfer_members tm on tm.person_id = p.id
      where tm.transfer_id = (select id from public.department_transfers
                              where church_id = 'd1000000-0000-0000-0000-000000000001'
                                and source_department_id = 'd1100000-0000-0000-0000-000000000001'
                                and graduation_year = 2026)) <> 2 then
    raise exception 'FAIL: approved administrator cannot read pending people';
  end if;
end $$;

-- Retrying the same grouped graduation is idempotent and cannot add a second
-- transfer-member row for the same person.
select * from public.graduate_department_members(
  'd1000000-0000-0000-0000-000000000001',
  'd1100000-0000-0000-0000-000000000001',
  2026,
  array[
    'd1400000-0000-0000-0000-000000000001'::uuid,
    'd1400000-0000-0000-0000-000000000002'::uuid
  ]
);

create temporary table graduation_transfer as
select id from public.department_transfers
where church_id = 'd1000000-0000-0000-0000-000000000001'
  and source_department_id = 'd1100000-0000-0000-0000-000000000001'
  and graduation_year = 2026;

-- Source scope alone must not authorize intake into another department.
reset role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.revoke_account_admin_scope(id) from public.account_admin_scopes
where account_id='d1300000-0000-0000-0000-000000000001'
and department_id='d1100000-0000-0000-0000-000000000002' and status='active';
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"d1300000-0000-0000-0000-000000000001","role":"authenticated"}',true);
do $$ begin
 begin
  perform public.accept_department_transfer_members((select id from graduation_transfer),
   '[{"person_id":"d1400000-0000-0000-0000-000000000001","destination_department_id":"d1100000-0000-0000-0000-000000000002","destination_group_id":null}]'::jsonb,
   '2027-01-01T00:00:00+09:00');
  raise exception 'FAIL: source scope authorized destination intake';
 exception when insufficient_privilege then
  raise notice 'PASS: destination scope is independently required';
 end;
end $$;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select public.grant_account_admin_scope('d1300000-0000-0000-0000-000000000001','d1000000-0000-0000-0000-000000000001','department_officer','d1100000-0000-0000-0000-000000000002');
select set_config('request.jwt.claims','{"sub":"d1300000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select * from public.accept_department_transfer_members(
  (select id from graduation_transfer),
  '[{"person_id":"d1400000-0000-0000-0000-000000000001","destination_department_id":"d1100000-0000-0000-0000-000000000002","destination_group_id":"d1200000-0000-0000-0000-000000000002"}]'::jsonb,
  '2027-01-01T00:00:00+09:00'
);

do $$ begin
  if (select status from public.department_transfers where id = (select id from graduation_transfer)) <> 'partial' then
    raise exception 'FAIL: partial handoff state';
  end if;
  if not exists (
    select 1 from public.memberships m
    where m.person_id = 'd1400000-0000-0000-0000-000000000001'
      and m.church_id = 'd1000000-0000-0000-0000-000000000001'
      and m.department_id = 'd1100000-0000-0000-0000-000000000002'
      and m.group_id = 'd1200000-0000-0000-0000-000000000002'
      and m.status = 'active'
      and m.starts_at = '2027-01-01T00:00:00+09:00'
  ) then raise exception 'FAIL: same-person destination membership missing'; end if;
end $$;

do $$ begin
  begin
    perform public.accept_department_transfer_members(
      (select id from graduation_transfer),
      '[{"person_id":"d1400000-0000-0000-0000-000000000001","destination_department_id":"d1100000-0000-0000-0000-000000000002","destination_group_id":"d1200000-0000-0000-0000-000000000002"}]'::jsonb,
      '2027-01-01T00:00:00+09:00'
    );
    raise exception 'FAIL: duplicate acceptance was accepted';
  exception when unique_violation then
    raise notice 'PASS: duplicate acceptance is rejected';
  end;
end $$;

do $$ begin
  begin
    perform public.accept_department_transfer_members(
      (select id from graduation_transfer),
      '[{"person_id":"d1400000-0000-0000-0000-000000000002","destination_department_id":"d1100000-0000-0000-0000-000000000003","destination_group_id":"d1200000-0000-0000-0000-000000000003"}]'::jsonb,
      '2027-01-01T00:00:00+09:00'
    );
    raise exception 'FAIL: cross-church destination was accepted';
  exception when check_violation or insufficient_privilege then
    raise notice 'PASS: cross-church destination is rejected';
  end;
end $$;

select * from public.accept_department_transfer_members(
  (select id from graduation_transfer),
  '[{"person_id":"d1400000-0000-0000-0000-000000000002","destination_department_id":"d1100000-0000-0000-0000-000000000002","destination_group_id":null}]'::jsonb,
  '2027-01-01T00:00:00+09:00'
);

do $$ begin
  if (select status from public.department_transfers where id = (select id from graduation_transfer)) <> 'completed' then
    raise exception 'FAIL: completed handoff state';
  end if;
  if (select count(*) from public.department_transfer_members where transfer_id = (select id from graduation_transfer) and status = 'accepted') <> 2 then
    raise exception 'FAIL: all accepted members were not recorded';
  end if;
  if not exists (
    select 1 from public.memberships m
    where m.person_id = 'd1400000-0000-0000-0000-000000000002'
      and m.church_id = 'd1000000-0000-0000-0000-000000000001'
      and m.department_id = 'd1100000-0000-0000-0000-000000000002'
      and m.group_id is null
      and m.status = 'active'
  ) then raise exception 'FAIL: unassigned destination membership missing'; end if;
  if (select count(*) from public.people where id in ('d1400000-0000-0000-0000-000000000001','d1400000-0000-0000-0000-000000000002')) <> 2 then
    raise exception 'FAIL: acceptance created or removed person rows';
  end if;
end $$;

-- The destination membership is a projection of the durable handoff record.
-- Deleting that projection must not undo the accepted state or its timestamp.
reset role;
do $$
declare
  v_membership_id uuid;
  v_accepted_at timestamptz;
  v_destination_department_id uuid;
begin
  select tm.destination_membership_id,
         tm.accepted_at,
         tm.destination_department_id
  into v_membership_id, v_accepted_at, v_destination_department_id
  from public.department_transfer_members tm
  where tm.transfer_id = (select id from graduation_transfer)
    and tm.person_id = 'd1400000-0000-0000-0000-000000000002';

  if v_membership_id is null then
    raise exception 'FAIL: destination membership was not recorded for deletion test';
  end if;

  delete from public.memberships where id = v_membership_id;

  if not exists (
    select 1
    from public.department_transfer_members tm
    where tm.transfer_id = (select id from graduation_transfer)
      and tm.person_id = 'd1400000-0000-0000-0000-000000000002'
      and tm.status = 'accepted'
      and tm.accepted_at = v_accepted_at
      and tm.destination_department_id = v_destination_department_id
      and tm.destination_membership_id is null
  ) then
    raise exception 'FAIL: accepted handoff was lost when destination membership was deleted';
  end if;
end $$;

reset role;
rollback;
