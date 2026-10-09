\set ON_ERROR_STOP on
BEGIN;
INSERT INTO churches(id,name) VALUES('db100000-0000-0000-0000-000000000001','Synthetic period church');
INSERT INTO departments(id,church_id,name) VALUES('db200000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','Synthetic period department');
INSERT INTO groups(id,church_id,department_id,name,active_from,is_active) VALUES
 ('db300000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','db200000-0000-0000-0000-000000000001','Synthetic ending group','2026-01-01',true);
INSERT INTO people(id,church_id,display_name) VALUES
 ('db500000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','Synthetic current member'),
 ('db500000-0000-0000-0000-000000000002','db100000-0000-0000-0000-000000000001','Synthetic future member');
INSERT INTO memberships(person_id,church_id,department_id,group_id,role,status,starts_at,ends_at) VALUES
 ('db500000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','db200000-0000-0000-0000-000000000001','db300000-0000-0000-0000-000000000001','member','active',now()-interval '30 days',now()+interval '90 days'),
 ('db500000-0000-0000-0000-000000000002','db100000-0000-0000-0000-000000000001','db200000-0000-0000-0000-000000000001','db300000-0000-0000-0000-000000000001','member','active',now()+interval '30 days',now()+interval '90 days');
UPDATE groups SET is_active=false WHERE id='db300000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM memberships WHERE person_id='db500000-0000-0000-0000-000000000001' AND status='ended' AND ends_at=now()) THEN
  RAISE EXCEPTION 'Current membership retained a future planned end after group closure'; END IF;
 IF NOT EXISTS(SELECT 1 FROM memberships WHERE person_id='db500000-0000-0000-0000-000000000002' AND status='inactive' AND ends_at=starts_at) THEN
  RAISE EXCEPTION 'Cancelled future membership has an invalid or extended period'; END IF;
 RAISE NOTICE 'PASS: group closure ends current periods now and cancels future periods safely';
END $$;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO memberships(person_id,church_id,department_id,role,status,starts_at,ends_at) VALUES
 ('db500000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','db200000-0000-0000-0000-000000000001','member','active',now()-interval '30 days',now()+interval '90 days');
SELECT public.set_person_department_active_status('db500000-0000-0000-0000-000000000001','db100000-0000-0000-0000-000000000001','db200000-0000-0000-0000-000000000001',false);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM memberships WHERE person_id='db500000-0000-0000-0000-000000000001' AND group_id IS NULL AND (status<>'inactive' OR ends_at<>now())) THEN
  RAISE EXCEPTION 'Department archive retained future planned end'; END IF;
 RAISE NOTICE 'PASS: department archive uses the actual closure boundary';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
