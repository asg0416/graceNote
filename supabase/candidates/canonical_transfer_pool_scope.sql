-- Approved department staff may find same-church graduates for intake.
-- This grants no prayer access and retains current-church person isolation.
BEGIN;
CREATE OR REPLACE FUNCTION public.can_access_department_transfer_pool(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $function$
 SELECT coalesce(public.can_manage_department(p_church_id, NULL), false)
 OR EXISTS (
   SELECT 1 FROM public.account_admin_scopes s
   WHERE s.account_id=auth.uid() AND s.church_id=p_church_id
     AND s.status='active' AND s.starts_at<=now() AND (s.ends_at IS NULL OR s.ends_at>now())
     AND public.can_manage_department(p_church_id,s.department_id)
 );
$function$;
REVOKE ALL ON FUNCTION public.can_access_department_transfer_pool(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_access_department_transfer_pool(uuid) TO authenticated,service_role;
ALTER POLICY department_transfers_read_same_church ON public.department_transfers
USING (public.can_access_department_transfer_pool(church_id));
ALTER POLICY department_transfer_members_read_same_church ON public.department_transfer_members
USING (EXISTS (SELECT 1 FROM public.department_transfers t WHERE t.id=transfer_id AND public.can_access_department_transfer_pool(t.church_id)));
ALTER POLICY people_department_transfer_read ON public.people
USING (public.check_is_master() OR EXISTS (
 SELECT 1 FROM public.department_transfer_members tm JOIN public.department_transfers t ON t.id=tm.transfer_id
 WHERE tm.person_id=people.id AND people.church_id=t.church_id AND public.can_access_department_transfer_pool(t.church_id)
));
COMMIT;
