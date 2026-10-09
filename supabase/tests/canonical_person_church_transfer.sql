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


INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('cc000000-0000-0000-0000-000000000004','transfer-master@example.invalid','{"full_name":"Synthetic transfer master"}'),
 ('cc000000-0000-0000-0000-000000000005','transfer-destination-admin@example.invalid','{"full_name":"Synthetic destination admin"}');
UPDATE public.profiles SET is_master=true WHERE id='cc000000-0000-0000-0000-000000000004';
UPDATE public.profiles SET church_id='aa000000-0000-0000-0000-000000000002',role='admin',admin_status='approved'
 WHERE id='cc000000-0000-0000-0000-000000000005';
UPDATE public.member_directory SET notes='Synthetic old-church-only note',family_name='Synthetic private family'
 WHERE profile_id='cc000000-0000-0000-0000-000000000003';
INSERT INTO public.weeks(id,church_id,week_date) VALUES
 ('ff100000-0000-0000-0000-000000000001','aa000000-0000-0000-0000-000000000001','2026-09-06');
INSERT INTO public.prayer_entries(id,week_id,group_id,person_id,directory_member_id,content,status)
 SELECT 'ff200000-0000-0000-0000-000000000001','ff100000-0000-0000-0000-000000000001',
 'dd000000-0000-0000-0000-000000000001',person_id,id,'Synthetic old church prayer','published'
 FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
INSERT INTO public.member_directory(church_id,department_id,full_name,group_name)
VALUES('aa000000-0000-0000-0000-000000000001','bb000000-0000-0000-0000-000000000001','Synthetic unlinked transfer','Synthetic group');
CREATE TEMP TABLE unlinked_transfer_target AS SELECT person_id FROM public.member_directory WHERE full_name='Synthetic unlinked transfer';
GRANT SELECT ON unlinked_transfer_target TO authenticated;
CREATE TEMP TABLE transfer_prayer_before AS SELECT * FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001';
CREATE TEMP TABLE transfer_membership_before AS SELECT * FROM public.memberships WHERE person_id=(SELECT person_id FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003');
CREATE TEMP TABLE transfer_target AS SELECT person_id FROM public.member_directory WHERE profile_id='cc000000-0000-0000-0000-000000000003';
GRANT SELECT ON transfer_target TO authenticated;
-- Canonical affiliations must work without the deprecated people church cache.
UPDATE public.people SET church_id=NULL WHERE id=(SELECT person_id FROM transfer_target);
UPDATE public.people SET church_id='aa000000-0000-0000-0000-000000000002'
 WHERE id=(SELECT person_id FROM unlinked_transfer_target);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.transfer_person_to_church((SELECT person_id FROM transfer_target),'aa000000-0000-0000-0000-000000000002','bb000000-0000-0000-0000-000000000002',NULL,'Synthetic denied transfer');
  RAISE EXCEPTION 'FAIL: ordinary user transfer accepted';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: ordinary user cannot transfer'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000004","role":"authenticated"}',true);
SELECT id IS NOT NULL AS transferred FROM public.transfer_person_to_church(
 (SELECT person_id FROM transfer_target),'aa000000-0000-0000-0000-000000000002','bb000000-0000-0000-0000-000000000002',NULL,'Synthetic requested church transfer');
SELECT id IS NOT NULL AS unlinked_transferred FROM public.transfer_person_to_church(
 (SELECT person_id FROM unlinked_transfer_target),'aa000000-0000-0000-0000-000000000002','bb000000-0000-0000-0000-000000000002',NULL,'Synthetic unlinked church transfer');
RESET ROLE;
DO $$ BEGIN
 IF EXISTS ((SELECT * FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001' EXCEPT SELECT * FROM transfer_prayer_before)
 UNION ALL (SELECT * FROM transfer_prayer_before EXCEPT SELECT * FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001')) THEN
  RAISE EXCEPTION 'FAIL: historical prayer changed'; END IF;
 IF EXISTS(SELECT 1 FROM transfer_membership_before b LEFT JOIN public.memberships m ON m.id=b.id
   WHERE m.id IS NULL OR m.person_id<>b.person_id OR m.starts_at<>b.starts_at OR m.group_id IS DISTINCT FROM b.group_id OR m.ends_at IS NULL) THEN
  RAISE EXCEPTION 'FAIL: historical membership lost or rewritten'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=(SELECT person_id FROM transfer_target)
   AND church_id='aa000000-0000-0000-0000-000000000002' AND is_active=true AND notes IS NULL AND family_name IS NULL) THEN
  RAISE EXCEPTION 'FAIL: destination detail missing or old private context copied'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.profiles WHERE id='cc000000-0000-0000-0000-000000000003'
   AND person_id=(SELECT person_id FROM transfer_target) AND church_id='aa000000-0000-0000-0000-000000000002' AND notes IS NULL) THEN
  RAISE EXCEPTION 'FAIL: account identity or destination incorrect'; END IF;
 RAISE NOTICE 'PASS: stable person, source history, clean destination and account preserved';
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000005","role":"authenticated"}',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL: destination admin sees old prayer'; END IF;
 IF EXISTS(SELECT 1 FROM public.member_directory WHERE person_id=(SELECT person_id FROM transfer_target) AND church_id='aa000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL: destination admin sees old details'; END IF;
 RAISE NOTICE 'PASS: destination admin cannot see source prayer or details';
 BEGIN
  PERFORM public.upsert_member_person_membership(
   p_person_id=>(SELECT person_id FROM unlinked_transfer_target),
   p_church_id=>'aa000000-0000-0000-0000-000000000002',
   p_department_id=>'bb000000-0000-0000-0000-000000000002',
   p_full_name=>'Synthetic unlinked transfer',p_profile_id=>auth.uid());
  RAISE EXCEPTION 'FAIL: destination admin claimed cross-church person';
 EXCEPTION WHEN insufficient_privilege OR check_violation THEN RAISE NOTICE 'PASS: administrator cannot claim previous-church history by linking an account'; END;

END $$;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'FAIL: person lost own prayer history after transfer'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE person_id=(SELECT person_id FROM transfer_target)
   AND church_id='aa000000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL: person lost own affiliation history'; END IF;
 RAISE NOTICE 'PASS: transferred person retains own history';
END $$;
RESET ROLE;
CREATE TEMP TABLE closed_directory_before_return AS
 SELECT * FROM public.member_directory WHERE person_id=(SELECT person_id FROM transfer_target)
 AND church_id='aa000000-0000-0000-0000-000000000001';
CREATE TEMP TABLE closed_source_before_return AS
 SELECT * FROM public.memberships WHERE person_id=(SELECT person_id FROM transfer_target)
 AND church_id='aa000000-0000-0000-0000-000000000001';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cc000000-0000-0000-0000-000000000004","role":"authenticated"}',true);
SELECT id IS NOT NULL AS returned FROM public.transfer_person_to_church(
 (SELECT person_id FROM transfer_target),'aa000000-0000-0000-0000-000000000001',
 'bb000000-0000-0000-0000-000000000001','dd000000-0000-0000-0000-000000000001','Synthetic requested return to church A');
RESET ROLE;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM closed_source_before_return b LEFT JOIN public.memberships m ON m.id=b.id
  WHERE m.id IS NULL OR m.person_id IS DISTINCT FROM b.person_id OR m.starts_at IS DISTINCT FROM b.starts_at
    OR m.ends_at IS DISTINCT FROM b.ends_at OR m.status IS DISTINCT FROM b.status
    OR m.group_id IS DISTINCT FROM b.group_id) THEN
  RAISE EXCEPTION 'FAIL: returning to a previous church reopened or rewrote closed membership'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.memberships m WHERE m.person_id=(SELECT person_id FROM transfer_target)
  AND m.church_id='aa000000-0000-0000-0000-000000000001' AND m.ends_at IS NULL
  AND NOT EXISTS(SELECT 1 FROM closed_source_before_return b WHERE b.id=m.id)) THEN
  RAISE EXCEPTION 'FAIL: return did not create a new church affiliation period'; END IF;
 IF EXISTS ((SELECT * FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001' EXCEPT SELECT * FROM transfer_prayer_before)
 UNION ALL (SELECT * FROM transfer_prayer_before EXCEPT SELECT * FROM public.prayer_entries WHERE id='ff200000-0000-0000-0000-000000000001')) THEN
  RAISE EXCEPTION 'FAIL: return changed historical prayer'; END IF;
 IF (SELECT count(*) FROM private.person_church_transfer_events WHERE person_id=(SELECT person_id FROM transfer_target))<>2 THEN
  RAISE EXCEPTION 'FAIL: return transfer audit missing'; END IF;
 IF EXISTS(SELECT 1 FROM closed_directory_before_return b LEFT JOIN public.member_directory d ON d.id=b.id
  WHERE d.id IS NULL OR d.profile_id IS DISTINCT FROM b.profile_id OR d.is_active IS DISTINCT FROM b.is_active
   OR d.notes IS DISTINCT FROM b.notes OR d.family_name IS DISTINCT FROM b.family_name) THEN
  RAISE EXCEPTION 'FAIL: return relinked or overwrote ended church directory'; END IF;
 RAISE NOTICE 'PASS: return creates a distinct period while preserving closed affiliations and prayer';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
