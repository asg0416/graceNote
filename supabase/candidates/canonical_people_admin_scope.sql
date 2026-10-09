BEGIN;
ALTER POLICY "People current affiliation or self" ON public.people USING (
 public.check_is_master()
 OR primary_profile_id = auth.uid()
 OR EXISTS (SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.person_id=people.id)
 OR public.is_admin_approved(people.church_id)
 OR EXISTS (
   SELECT 1 FROM public.memberships managed
   WHERE managed.person_id=people.id AND managed.church_id=people.church_id
    AND public.can_manage_department(managed.church_id,managed.department_id)
 )
 OR EXISTS (
  SELECT 1 FROM public.memberships m
  WHERE m.person_id=people.id AND m.church_id=public.get_my_church_id()
   AND m.status='active' AND m.starts_at<=now()
   AND (m.ends_at IS NULL OR m.ends_at>now())
 )
);
COMMIT;
