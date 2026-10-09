\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES
 ('ab100000-0000-0000-0000-000000000001','Synthetic period A'),
 ('ab100000-0000-0000-0000-000000000002','Synthetic period B');
INSERT INTO public.people(id,church_id,display_name) VALUES
 ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','Synthetic person');
INSERT INTO public.memberships(person_id,church_id,status,starts_at,ends_at) VALUES
 ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','ended','2026-01-01Z','2026-02-01Z'),
 ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000001','ended','2026-01-15Z','2026-02-01Z'),
 ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000002','active','2026-02-01Z',NULL);
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ BEGIN
 RAISE NOTICE 'PASS: overlapping departments within one church and adjacent church transfer periods';
 BEGIN
  INSERT INTO public.memberships(person_id,church_id,status,starts_at,ends_at) VALUES
   ('ab200000-0000-0000-0000-000000000001','ab100000-0000-0000-0000-000000000002','ended','2026-01-20Z','2026-01-25Z');
  RAISE EXCEPTION 'FAIL: overlapping church periods accepted';
 EXCEPTION WHEN exclusion_violation THEN RAISE NOTICE 'PASS: overlapping churches rejected'; END;
END $$;
ROLLBACK;
