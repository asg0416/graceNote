\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.churches(id,name) VALUES ('a9910000-0000-0000-0000-000000000001','Synthetic scheduled end');
INSERT INTO public.departments(id,church_id,name) VALUES ('a9920000-0000-0000-0000-000000000001','a9910000-0000-0000-0000-000000000001','Synthetic department');
INSERT INTO public.groups(id,church_id,department_id,name) VALUES ('a9930000-0000-0000-0000-000000000001','a9910000-0000-0000-0000-000000000001','a9920000-0000-0000-0000-000000000001','Synthetic group');
INSERT INTO public.people(id,church_id,display_name) VALUES ('a9940000-0000-0000-0000-000000000001','a9910000-0000-0000-0000-000000000001','Synthetic person');
INSERT INTO public.memberships(id,person_id,church_id,department_id,group_id,role,status,starts_at) VALUES ('a9950000-0000-0000-0000-000000000001','a9940000-0000-0000-0000-000000000001','a9910000-0000-0000-0000-000000000001','a9920000-0000-0000-0000-000000000001','a9930000-0000-0000-0000-000000000001','member','active',now()-interval '14 days');
UPDATE public.groups SET is_active=true,ended_at=now()+interval '14 days' WHERE id='a9930000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.groups WHERE id='a9930000-0000-0000-0000-000000000001' AND is_active AND ended_at=now()+interval '14 days') THEN RAISE EXCEPTION 'Scheduled group end was cleared'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.person_department_directory_read WHERE membership_id='a9950000-0000-0000-0000-000000000001' AND membership_state='current') THEN RAISE EXCEPTION 'Future group end hid current member'; END IF;
END $$;
UPDATE public.groups SET is_active=false,ended_at=now() WHERE id='a9930000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.memberships WHERE id='a9950000-0000-0000-0000-000000000001' AND status='ended' AND ends_at=now()) THEN RAISE EXCEPTION 'Immediate end failed'; END IF;
END $$;
UPDATE public.groups SET is_active=true WHERE id='a9930000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.groups WHERE id='a9930000-0000-0000-0000-000000000001' AND is_active AND ended_at IS NULL) THEN RAISE EXCEPTION 'Explicit reactivation failed'; END IF;
 IF EXISTS(SELECT 1 FROM public.memberships WHERE id='a9950000-0000-0000-0000-000000000001' AND status='active') THEN RAISE EXCEPTION 'Group reactivation reopened history'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
