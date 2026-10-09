-- Attendance and prayer screens read group leadership from Phase 3 memberships,
-- while their legacy RLS policies only called is_leader(), which reads
-- group_members. Scope record writes to the row's group/week and reuse the
-- membership-aware submission authorization helper.

alter function public.can_manage_group_week_record_submission(uuid, uuid, uuid)
set search_path = '';

revoke execute on function public.can_manage_group_week_record_submission(
  uuid,
  uuid,
  uuid
) from public, anon;

grant execute on function public.can_manage_group_week_record_submission(
  uuid,
  uuid,
  uuid
) to authenticated, service_role;

drop policy if exists "Attendance manage" on public.attendance;

create policy "Attendance manage"
on public.attendance
as permissive
for all
to authenticated
using (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(attendance.group_id, attendance.recorded_group_id)
     and g.church_id = w.church_id
    where w.id = attendance.week_id
      and public.can_manage_group_week_record_submission(
        g.id,
        w.id,
        w.church_id
      )
  )
)
with check (
  exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(attendance.group_id, attendance.recorded_group_id)
     and g.church_id = w.church_id
    where w.id = attendance.week_id
      and public.can_manage_group_week_record_submission(
        g.id,
        w.id,
        w.church_id
      )
  )
);

drop policy if exists "Prayers self/admin manage" on public.prayer_entries;

create policy "Prayers self/admin manage"
on public.prayer_entries
as permissive
for all
to authenticated
using (
  prayer_entries.member_id = (select auth.uid())
  or exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(
        prayer_entries.group_id,
        prayer_entries.recorded_group_id
      )
     and g.church_id = w.church_id
    where w.id = prayer_entries.week_id
      and public.can_manage_group_week_record_submission(
        g.id,
        w.id,
        w.church_id
      )
  )
)
with check (
  prayer_entries.member_id = (select auth.uid())
  or exists (
    select 1
    from public.weeks w
    join public.groups g
      on g.id = coalesce(
        prayer_entries.group_id,
        prayer_entries.recorded_group_id
      )
     and g.church_id = w.church_id
    where w.id = prayer_entries.week_id
      and public.can_manage_group_week_record_submission(
        g.id,
        w.id,
        w.church_id
      )
  )
);
