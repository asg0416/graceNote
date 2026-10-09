-- Synthetic, rollback-only verification of person-first edits and atomic failure.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES('ae820000-0000-0000-0000-000000000001','Synthetic canonical church');
INSERT INTO public.departments(id,church_id,name) VALUES('ae830000-0000-0000-0000-000000000001','ae820000-0000-0000-0000-000000000001','Synthetic canonical department');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES('ae840000-0000-0000-0000-000000000001','closed-affiliation-link@example.invalid','{"full_name":"Synthetic closed member"}');
DO $$ DECLARE saved public.member_directory; period_id uuid; original_start timestamptz:=now()-interval '30 days'; original_end timestamptz:=now()-interval '1 day'; BEGIN
 SELECT * INTO saved FROM public.upsert_member_person_membership(
  p_church_id=>'ae820000-0000-0000-0000-000000000001',p_department_id=>'ae830000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic closed member');
 SELECT id INTO STRICT period_id FROM public.memberships WHERE person_id=saved.person_id AND status='active';
 UPDATE public.memberships SET status='ended',starts_at=original_start,ends_at=original_end WHERE id=period_id;
 BEGIN
  UPDATE public.member_directory SET role_in_group='leader' WHERE id=saved.id;
  RAISE EXCEPTION 'Closed role edit reopened affiliation';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 UPDATE public.profiles SET church_id=saved.church_id,person_id=saved.person_id WHERE id='ae840000-0000-0000-0000-000000000001';
 UPDATE public.member_directory SET profile_id='ae840000-0000-0000-0000-000000000001',is_linked=true WHERE id=saved.id;
 IF NOT EXISTS(SELECT 1 FROM memberships WHERE id=period_id AND status='ended' AND starts_at=original_start AND ends_at=original_end) OR (SELECT count(*) FROM memberships WHERE person_id=saved.person_id)<>1 THEN
  RAISE EXCEPTION 'Account linkage reopened a closed affiliation'; END IF;
 RAISE NOTICE 'PASS: closed role edits rejected; account linkage retains closed history without reactivation';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
