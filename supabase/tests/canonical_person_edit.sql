-- Synthetic, rollback-only verification of person-first edits and atomic failure.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES('ae820000-0000-0000-0000-000000000001','Synthetic canonical church');
INSERT INTO public.departments(id,church_id,name) VALUES('ae830000-0000-0000-0000-000000000001','ae820000-0000-0000-0000-000000000001','Synthetic canonical department');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
CREATE FUNCTION pg_temp.assert_person_before_projection() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id=NEW.person_id AND display_name=NEW.full_name) THEN
  RAISE EXCEPTION 'FAIL: directory changed before canonical person';
 END IF;
 IF NEW.full_name='Synthetic canonical updated rejected' THEN
  RAISE EXCEPTION USING ERRCODE='23514',MESSAGE='Synthetic projection rejection';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER zz_test_person_before_projection BEFORE UPDATE ON public.member_directory
FOR EACH ROW WHEN (NEW.full_name LIKE 'Synthetic canonical updated%')
EXECUTE FUNCTION pg_temp.assert_person_before_projection();
DO $$ DECLARE saved public.member_directory; original_person uuid; original_periods jsonb; failure_message text; BEGIN
 SELECT * INTO saved FROM public.upsert_member_person_membership(
  p_church_id=>'ae820000-0000-0000-0000-000000000001',p_department_id=>'ae830000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic canonical initial');
 original_person:=saved.person_id;
 SELECT jsonb_agg(to_jsonb(m) ORDER BY m.id) INTO original_periods FROM public.memberships m WHERE person_id=original_person;
 SELECT * INTO saved FROM public.upsert_member_person_membership(p_member_directory_id=>saved.id,p_full_name=>'Synthetic canonical updated accepted');
 IF saved.person_id<>original_person OR saved.full_name<>'Synthetic canonical updated accepted' THEN RAISE EXCEPTION 'FAIL: saved identity mismatch'; END IF;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_member_directory_id=>saved.id,p_full_name=>'Synthetic canonical updated rejected');
  RAISE EXCEPTION 'FAIL: projection rejection was swallowed';
 EXCEPTION WHEN check_violation THEN
  GET STACKED DIAGNOSTICS failure_message = MESSAGE_TEXT;
  IF failure_message <> 'Synthetic projection rejection' THEN
   RAISE EXCEPTION 'FAIL: unexpected check violation: %', failure_message;
  END IF;
 END;
 IF (SELECT display_name FROM public.people WHERE id=original_person)<>'Synthetic canonical updated accepted'
  OR (SELECT full_name FROM public.member_directory WHERE id=saved.id)<>'Synthetic canonical updated accepted' THEN
  RAISE EXCEPTION 'FAIL: rejected projection left a partial person edit'; END IF;
 IF original_periods IS DISTINCT FROM (SELECT jsonb_agg(to_jsonb(m) ORDER BY m.id) FROM public.memberships m WHERE person_id=original_person) THEN
  RAISE EXCEPTION 'FAIL: identity edit changed affiliation history'; END IF;
 RAISE NOTICE 'PASS: person first, projection failure atomic, identity and periods preserved';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
