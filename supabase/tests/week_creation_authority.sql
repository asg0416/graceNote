\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public,auth TO anon,authenticated,service_role;
INSERT INTO public.churches(id,name) VALUES
 ('af100000-0000-0000-0000-000000000001','Synthetic week A'),
 ('af100000-0000-0000-0000-000000000002','Synthetic week B');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('af200000-0000-0000-0000-000000000001','week-member@example.invalid','{"full_name":"Synthetic week member"}');
UPDATE public.profiles SET church_id='af100000-0000-0000-0000-000000000001'
 WHERE id='af200000-0000-0000-0000-000000000001';
SET LOCAL ROLE anon;
DO $$ BEGIN
 BEGIN
  PERFORM public.ensure_week_exists('af100000-0000-0000-0000-000000000001','2026-09-06');
  RAISE EXCEPTION 'FAIL: anonymous week creation allowed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: anonymous week creation denied'; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"af200000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE first_id uuid; second_id uuid; BEGIN
 first_id := public.ensure_week_exists('af100000-0000-0000-0000-000000000001','2026-09-06');
 second_id := public.ensure_week_exists('af100000-0000-0000-0000-000000000001','2026-09-06');
 IF first_id IS NULL OR first_id IS DISTINCT FROM second_id THEN RAISE EXCEPTION 'FAIL: week creation not idempotent'; END IF;
 BEGIN
  PERFORM public.ensure_week_exists('af100000-0000-0000-0000-000000000002','2026-09-06');
  RAISE EXCEPTION 'FAIL: cross-church week creation allowed';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: cross-church week creation denied'; END;
 RAISE NOTICE 'PASS: ordinary member creates own church week idempotently';
END $$;
RESET ROLE;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.weeks WHERE church_id='af100000-0000-0000-0000-000000000002') THEN
  RAISE EXCEPTION 'FAIL: rejected call left a week'; END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
