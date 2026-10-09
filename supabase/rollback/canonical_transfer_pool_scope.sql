BEGIN;
ALTER POLICY department_transfers_read_same_church ON public.department_transfers
USING (public.check_is_master() OR public.is_admin_approved(church_id));
ALTER POLICY department_transfer_members_read_same_church ON public.department_transfer_members
USING (EXISTS (SELECT 1 FROM public.department_transfers t WHERE t.id=transfer_id AND (public.check_is_master() OR public.is_admin_approved(t.church_id))));
ALTER POLICY people_department_transfer_read ON public.people
USING (public.check_is_master() OR EXISTS (
 SELECT 1 FROM public.department_transfer_members tm JOIN public.department_transfers t ON t.id=tm.transfer_id
 WHERE tm.person_id=people.id AND people.church_id=t.church_id AND (public.check_is_master() OR public.is_admin_approved(t.church_id))
));
DROP FUNCTION public.can_access_department_transfer_pool(uuid);
COMMIT;
