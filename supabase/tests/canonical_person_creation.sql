-- Run only against an isolated local clone. All fixtures are synthetic and rolled back.
\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;
INSERT INTO public.churches(id, name) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'Synthetic church A'),
 ('aa000000-0000-0000-0000-000000000002', 'Synthetic church B');
INSERT INTO public.departments(id, church_id, name) VALUES
 ('bb000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic department A'),
 ('bb000000-0000-0000-0000-000000000002', 'aa000000-0000-0000-0000-000000000002', 'Synthetic department B');
INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
 ('cc000000-0000-0000-0000-000000000001', 'boundary-admin@example.invalid', '{"full_name":"Synthetic admin"}'),
 ('cc000000-0000-0000-0000-000000000002', 'boundary-leader@example.invalid', '{"full_name":"Synthetic leader"}'),
 ('cc000000-0000-0000-0000-000000000003', 'boundary-member@example.invalid', '{"full_name":"Synthetic member"}');
UPDATE public.profiles SET church_id = 'aa000000-0000-0000-0000-000000000001',
 department_id = 'bb000000-0000-0000-0000-000000000001', is_onboarding_complete = true
 WHERE id IN ('cc000000-0000-0000-0000-000000000001', 'cc000000-0000-0000-0000-000000000002', 'cc000000-0000-0000-0000-000000000003');
UPDATE public.profiles SET role = 'admin', admin_status = 'approved'
 WHERE id = 'cc000000-0000-0000-0000-000000000001';
INSERT INTO public.groups(id, church_id, department_id, name) VALUES
 ('dd000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic group');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic leader', 'Synthetic group', 'cc000000-0000-0000-0000-000000000002', 'leader');
INSERT INTO public.member_directory(church_id, department_id, full_name, group_name, profile_id, role_in_group) VALUES
 ('aa000000-0000-0000-0000-000000000001', 'bb000000-0000-0000-0000-000000000001', 'Synthetic member', 'Synthetic group', 'cc000000-0000-0000-0000-000000000003', 'member');
INSERT INTO public.people(id, church_id, display_name) VALUES
 ('ee000000-0000-0000-0000-000000000001', 'aa000000-0000-0000-0000-000000000001', 'Synthetic outside person');

-- A distinct account with no membership in the leader's management scope.
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES ('cc000000-0000-0000-0000-000000000004','boundary-outside-account@example.invalid','{"full_name":"Synthetic outside account"}');
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000001' WHERE id='cc000000-0000-0000-0000-000000000004';


CREATE FUNCTION pg_temp.assert_canonical_before_new_directory() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id=NEW.person_id AND display_name=NEW.full_name)
 OR NOT EXISTS(SELECT 1 FROM public.memberships WHERE person_id=NEW.person_id AND legacy_member_directory_id=NEW.id AND church_id=NEW.church_id) THEN
  RAISE EXCEPTION 'FAIL: new directory preceded canonical person or affiliation';
 END IF;
 IF NEW.full_name='Synthetic canonical create rejected' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Synthetic canonical creation rejection';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER zz_assert_canonical_creation BEFORE INSERT ON public.member_directory
FOR EACH ROW WHEN (NEW.full_name LIKE 'Synthetic canonical create%')
EXECUTE FUNCTION pg_temp.assert_canonical_before_new_directory();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ DECLARE saved public.member_directory; message text; BEGIN
 saved:=public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic canonical create accepted',p_group_name=>'Synthetic group');
 IF saved.id IS NULL OR saved.person_id IS NULL THEN RAISE EXCEPTION 'FAIL: leader creation missing'; END IF;
 IF (SELECT count(*) FROM public.memberships
     WHERE legacy_member_directory_id=saved.id
       AND person_id=saved.person_id
       AND church_id=saved.church_id
       AND department_id=saved.department_id
       AND group_id='dd000000-0000-0000-0000-000000000001'
       AND status='active')<>1 THEN
  RAISE EXCEPTION 'FAIL: canonical affiliation duplicated or missing'; END IF;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic canonical create rejected',p_group_name=>'Synthetic group');
  RAISE EXCEPTION 'FAIL: creation rejection swallowed';
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS message=MESSAGE_TEXT;
  IF message<>'Synthetic canonical creation rejection' THEN RAISE EXCEPTION 'FAIL: unexpected rejection %',message; END IF;
 END;
 saved:=public.upsert_member_person_membership(p_church_id=>'aa000000-0000-0000-0000-000000000001',p_department_id=>'bb000000-0000-0000-0000-000000000001',p_full_name=>'Synthetic canonical create inactive',p_group_name=>'Synthetic group',p_is_active=>false);
 IF saved.is_active OR NOT EXISTS(SELECT 1 FROM public.memberships WHERE legacy_member_directory_id=saved.id AND status='inactive' AND ends_at IS NOT NULL) THEN
  RAISE EXCEPTION 'FAIL: inactive creation lost status or end time'; END IF;
 BEGIN
  INSERT INTO public.memberships(person_id,church_id,department_id,legacy_member_directory_id)
  VALUES('ee000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001',gen_random_uuid());
  RAISE EXCEPTION 'FAIL: client forged pending canonical affiliation';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: client cannot forge pending affiliation'; END;
 RAISE NOTICE 'PASS: leader creates person and affiliation before directory';
END $$;
RESET ROLE;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.people WHERE display_name='Synthetic canonical create rejected') THEN
  RAISE EXCEPTION 'FAIL: failed creation left person'; END IF;
 IF EXISTS(SELECT 1 FROM public.memberships m LEFT JOIN public.member_directory d ON d.id=m.legacy_member_directory_id WHERE m.legacy_member_directory_id IS NOT NULL AND d.id IS NULL) THEN
  RAISE EXCEPTION 'FAIL: failed creation left pending affiliation'; END IF;
 BEGIN
  INSERT INTO public.memberships(person_id,church_id,legacy_member_directory_id)
  VALUES('ee000000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001',gen_random_uuid());
  SET CONSTRAINTS memberships_legacy_member_directory_id_fkey IMMEDIATE;
  RAISE EXCEPTION 'FAIL: deferred foreign key allowed an orphan';
 EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'PASS: deferred foreign key still rejects orphans'; END;
 RAISE NOTICE 'PASS: failed creation leaves no canonical residue';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
