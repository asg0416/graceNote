-- Read-only authorization helpers are statement-stable. This permits the
-- directory view CTEs to inline and push membership/person filters down.
-- No grant, role, or row-visibility condition changes.
ALTER FUNCTION public.check_is_master() STABLE;
ALTER FUNCTION public.get_my_church_id() STABLE;
ALTER FUNCTION public.is_admin_approved(uuid) STABLE;

-- These identity checks do not depend on the candidate row. InitPlans avoid
-- repeating the same profile lookup across every joined membership.
ALTER POLICY "Depts admin manage" ON "public"."departments"
  USING ((can_manage_department(church_id, id) OR (SELECT public.check_is_master())))
  WITH CHECK ((can_manage_department(church_id, id) OR (SELECT public.check_is_master())));

ALTER POLICY "Groups admin manage" ON "public"."groups"
  USING ((can_manage_department(church_id, department_id) OR (SELECT public.check_is_master())))
  WITH CHECK ((can_manage_department(church_id, department_id) OR (SELECT public.check_is_master())));

ALTER POLICY "Groups church isolation" ON "public"."groups"
  USING (((church_id = (SELECT public.get_my_church_id())) OR ((EXISTS ( SELECT 1
   FROM profiles
  WHERE ((profiles.id = (SELECT auth.uid())) AND (profiles.is_onboarding_complete = false)))) AND (church_id = get_my_matched_church_id())) OR (SELECT public.check_is_master())));

ALTER POLICY "Own person membership history" ON "public"."memberships"
  USING ((person_id IN ( SELECT pr.person_id
   FROM profiles pr
  WHERE (pr.id = (SELECT auth.uid())))));

ALTER POLICY "Phase2 memberships admin select" ON "public"."memberships"
  USING (((SELECT public.check_is_master()) OR can_manage_department(church_id, department_id) OR (church_id = (SELECT public.get_my_church_id()))));

ALTER POLICY "People current affiliation or self" ON "public"."people"
  USING (((SELECT public.check_is_master()) OR (primary_profile_id = (SELECT auth.uid())) OR (EXISTS ( SELECT 1
   FROM profiles p
  WHERE ((p.id = (SELECT auth.uid())) AND (p.person_id = people.id)))) OR is_admin_approved(church_id) OR (EXISTS ( SELECT 1
   FROM memberships managed
  WHERE ((managed.person_id = people.id) AND (managed.church_id = people.church_id) AND can_manage_department(managed.church_id, managed.department_id)))) OR (EXISTS ( SELECT 1
   FROM memberships m
  WHERE ((m.person_id = people.id) AND (m.church_id = (SELECT public.get_my_church_id())) AND (m.status = 'active'::text) AND (m.starts_at <= now()) AND ((m.ends_at IS NULL) OR (m.ends_at > now())))))));

ALTER POLICY "people_department_transfer_read" ON "public"."people"
  USING (((SELECT public.check_is_master()) OR (EXISTS ( SELECT 1
   FROM (department_transfer_members tm
     JOIN department_transfers t ON ((t.id = tm.transfer_id)))
  WHERE ((tm.person_id = people.id) AND (people.church_id = t.church_id) AND can_access_department_transfer_pool(t.church_id))))));

ALTER POLICY "person_department_details_read" ON "public"."person_department_details"
  USING (((SELECT public.check_is_master()) OR (EXISTS ( SELECT 1
   FROM profiles viewer
  WHERE ((viewer.id = (SELECT auth.uid())) AND (viewer.person_id = person_department_details.person_id)))) OR (EXISTS ( SELECT 1
   FROM departments department
  WHERE ((department.id = person_department_details.department_id) AND can_manage_department(department.church_id, person_department_details.department_id)))) OR (EXISTS ( SELECT 1
   FROM ((profiles viewer
     JOIN memberships leader ON ((leader.person_id = viewer.person_id)))
     JOIN departments department ON (((department.id = person_department_details.department_id) AND (department.id = leader.department_id) AND (department.church_id = leader.church_id))))
  WHERE ((viewer.id = (SELECT auth.uid())) AND (leader.role = 'leader'::text) AND (leader.status = 'active'::text) AND (leader.starts_at <= now()) AND ((leader.ends_at IS NULL) OR (leader.ends_at > now())) AND (department.is_active IS NOT FALSE) AND ((department.ended_at IS NULL) OR (department.ended_at > now())))))));

ALTER POLICY "Profiles church select" ON "public"."profiles"
  USING (((church_id = (SELECT public.get_my_church_id())) OR (SELECT public.check_is_master())));

ALTER POLICY "Profiles self all" ON "public"."profiles"
  USING ((((SELECT auth.uid()) = id) OR (SELECT public.check_is_master())))
  WITH CHECK ((((SELECT auth.uid()) = id) OR (SELECT public.check_is_master())));
