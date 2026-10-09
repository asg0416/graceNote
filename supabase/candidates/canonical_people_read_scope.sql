-- Canonical visibility without a member_directory policy dependency.
-- Administrators may manage dormant/scheduled people in their current church,
-- but an old church does not gain access to a transferred person's current data.
BEGIN;
ALTER POLICY "People current affiliation or self" ON public.people USING (
 public.check_is_master()
 OR primary_profile_id = auth.uid()
 OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.person_id=people.id)
 OR public.is_admin_approved(people.church_id)
 OR EXISTS (
  SELECT 1 FROM public.memberships m
  WHERE m.person_id=people.id AND m.church_id=public.get_my_church_id()
   AND m.status='active' AND m.starts_at<=now()
   AND (m.ends_at IS NULL OR m.ends_at>now())
 )
);
ALTER POLICY people_department_transfer_read ON public.people USING (
 public.check_is_master() OR EXISTS (
 SELECT 1 FROM public.department_transfer_members tm JOIN public.department_transfers t ON t.id=tm.transfer_id
 WHERE tm.person_id=people.id AND people.church_id=t.church_id AND (public.check_is_master() OR public.is_admin_approved(t.church_id))
 )
);
COMMIT;
