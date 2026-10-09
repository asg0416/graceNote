-- Synthetic, rollback-only verification of person-first edits and atomic failure.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES('ae820000-0000-0000-0000-000000000001','Synthetic canonical church');
INSERT INTO public.departments(id,church_id,name) VALUES('ae830000-0000-0000-0000-000000000001','ae820000-0000-0000-0000-000000000001','Synthetic canonical department');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ DECLARE saved public.member_directory; period_id uuid; future_start timestamptz := now()+interval '30 days'; future_end timestamptz := now()+interval '90 days'; BEGIN
 SELECT * INTO saved FROM public.upsert_member_person_membership(
  p_church_id=>'ae820000-0000-0000-0000-000000000001',p_department_id=>'ae830000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic scheduled member');
 SELECT id INTO STRICT period_id FROM public.memberships WHERE person_id=saved.person_id AND status='active';
 UPDATE public.memberships SET starts_at=future_start,ends_at=future_end WHERE id=period_id;
 UPDATE public.member_directory SET role_in_group='leader' WHERE id=saved.id;
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE id=period_id AND starts_at=future_start AND ends_at=future_end AND status='active' AND role='leader') THEN
  RAISE EXCEPTION 'Scheduled role edit changed the membership period or identity'; END IF;
 IF (SELECT count(*) FROM public.memberships WHERE person_id=saved.person_id)<>1 THEN
  RAISE EXCEPTION 'Scheduled role edit created an immediate extra membership'; END IF;
 RAISE NOTICE 'PASS: scheduled role edits preserve future period and identity';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
