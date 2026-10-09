\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.churches(id,name) VALUES ('ad910000-0000-0000-0000-000000000001','Synthetic period church');
INSERT INTO public.departments(id,church_id,name) VALUES ('ad920000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','Synthetic period department');
INSERT INTO public.groups(id,church_id,department_id,name) VALUES ('ad930000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001','Synthetic period group');
INSERT INTO public.people(id,church_id,display_name) VALUES ('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','Synthetic period person');
INSERT INTO public.memberships(person_id,church_id,department_id,group_id,role,status,starts_at,ends_at) VALUES
 ('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001','ad930000-0000-0000-0000-000000000001','leader','active',now()-interval '14 days',now()+interval '14 days'),
 ('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001','ad930000-0000-0000-0000-000000000001','member','active',now()+interval '14 days',null),
 ('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001',null,'member','active',now()-interval '14 days',now()+interval '14 days'),
 ('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001',null,'member','active',now()+interval '14 days',null);
DO $$ DECLARE target_group uuid; BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.person_department_directory_read WHERE person_id='ad940000-0000-0000-0000-000000000001' AND group_id IS NOT NULL AND membership_state='current' AND role='leader') OR NOT EXISTS(SELECT 1 FROM public.person_department_directory_read WHERE person_id='ad940000-0000-0000-0000-000000000001' AND group_id IS NOT NULL AND membership_state='scheduled' AND role='member') THEN
 RAISE EXCEPTION 'Consecutive role periods did not remain current/scheduled'; END IF;
 FOREACH target_group IN ARRAY ARRAY['ad930000-0000-0000-0000-000000000001'::uuid,null::uuid] LOOP
  BEGIN
   INSERT INTO public.memberships(person_id,church_id,department_id,group_id,role,status,starts_at,ends_at) VALUES('ad940000-0000-0000-0000-000000000001','ad910000-0000-0000-0000-000000000001','ad920000-0000-0000-0000-000000000001',target_group,'member','active',now(),now()+interval '1 day');
   RAISE EXCEPTION 'Overlapping active period was accepted';
  EXCEPTION WHEN exclusion_violation THEN NULL;
  END;
 END LOOP;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
