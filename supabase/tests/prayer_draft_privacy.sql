-- Synthetic fixtures only, rolled back. Run after API and column cutover.
\set ON_ERROR_STOP on
BEGIN;
GRANT USAGE ON SCHEMA public,auth TO authenticated;
INSERT INTO churches(id,name) VALUES('da100000-0000-0000-0000-000000000001','Synthetic draft church');
INSERT INTO departments(id,church_id,name) VALUES('da200000-0000-0000-0000-000000000001','da100000-0000-0000-0000-000000000001','Synthetic draft department');
INSERT INTO groups(id,church_id,department_id,name,active_from,is_active) VALUES
 ('da300000-0000-0000-0000-000000000001','da100000-0000-0000-0000-000000000001','da200000-0000-0000-0000-000000000001','Synthetic draft group','2026-01-01',true);
INSERT INTO weeks(id,church_id,week_date,is_active) VALUES
 ('da400000-0000-0000-0000-000000000001','da100000-0000-0000-0000-000000000001','2026-09-06',true);
INSERT INTO people(id,church_id,display_name) VALUES
 ('da500000-0000-0000-0000-000000000001','da100000-0000-0000-0000-000000000001','Synthetic draft leader'),
 ('da500000-0000-0000-0000-000000000002','da100000-0000-0000-0000-000000000001','Synthetic draft reader'),
 ('da500000-0000-0000-0000-000000000003','da100000-0000-0000-0000-000000000001','Synthetic prayer subject');
INSERT INTO auth.users(id,email) VALUES
 ('da600000-0000-0000-0000-000000000001','draft-leader@example.invalid'),
 ('da600000-0000-0000-0000-000000000002','draft-reader@example.invalid');
UPDATE profiles SET person_id=CASE WHEN id='da600000-0000-0000-0000-000000000001' THEN 'da500000-0000-0000-0000-000000000001'::uuid ELSE 'da500000-0000-0000-0000-000000000002'::uuid END,
 church_id='da100000-0000-0000-0000-000000000001',department_id='da200000-0000-0000-0000-000000000001'
 WHERE id IN ('da600000-0000-0000-0000-000000000001','da600000-0000-0000-0000-000000000002');
INSERT INTO memberships(person_id,church_id,department_id,group_id,role,status,starts_at)
 SELECT p.id,'da100000-0000-0000-0000-000000000001','da200000-0000-0000-0000-000000000001','da300000-0000-0000-0000-000000000001',
 CASE WHEN p.id='da500000-0000-0000-0000-000000000001' THEN 'leader' ELSE 'member' END,'active','2026-01-01'
 FROM people p WHERE p.id IN ('da500000-0000-0000-0000-000000000001','da500000-0000-0000-0000-000000000002','da500000-0000-0000-0000-000000000003');
INSERT INTO prayer_entries(id,week_id,group_id,person_id,membership_id,recorded_group_id,recorded_department_id,content,status)
 SELECT 'da700000-0000-0000-0000-000000000001','da400000-0000-0000-0000-000000000001',group_id,person_id,id,group_id,department_id,'Synthetic published content','published'
 FROM memberships WHERE person_id='da500000-0000-0000-0000-000000000003';
UPDATE prayer_entries SET draft_content='Synthetic pending content',draft_updated_at=now() WHERE id='da700000-0000-0000-0000-000000000001';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"da600000-0000-0000-0000-000000000002"}',true);
DO $$ BEGIN
 IF NOT EXISTS(SELECT id FROM prayer_entries WHERE id='da700000-0000-0000-0000-000000000001' AND content='Synthetic published content') THEN RAISE EXCEPTION 'Published prayer became inaccessible'; END IF;
 BEGIN
  PERFORM draft_content FROM prayer_entries WHERE id='da700000-0000-0000-0000-000000000001';
  RAISE EXCEPTION 'Draft column leaked';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF EXISTS(SELECT 1 FROM get_prayer_pending_drafts(ARRAY['da700000-0000-0000-0000-000000000001']::uuid[])) THEN RAISE EXCEPTION 'Reader received editor draft'; END IF;
 RAISE NOTICE 'PASS: member reads publication and cannot read draft directly or through RPC';
END $$;
SELECT set_config('request.jwt.claims','{"role":"authenticated","sub":"da600000-0000-0000-0000-000000000001"}',true);
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM get_prayer_pending_drafts(ARRAY['da700000-0000-0000-0000-000000000001']::uuid[]) WHERE draft_content='Synthetic pending content') THEN RAISE EXCEPTION 'Editor lost pending draft'; END IF;
END $$;
UPDATE prayer_entries SET draft_content='Synthetic saved again',draft_updated_at=now() WHERE id='da700000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM get_prayer_pending_drafts(ARRAY['da700000-0000-0000-0000-000000000001']::uuid[]) WHERE draft_content='Synthetic saved again') THEN RAISE EXCEPTION 'Autosave lost draft'; END IF;
END $$;
UPDATE prayer_entries SET content='Synthetic published content',status='published' WHERE id='da700000-0000-0000-0000-000000000001';
INSERT INTO prayer_entries(week_id,group_id,person_id,membership_id,recorded_group_id,recorded_department_id,content,status)
 SELECT week_id,group_id,person_id,membership_id,recorded_group_id,recorded_department_id,'Synthetic published content','published'
 FROM prayer_entries WHERE id='da700000-0000-0000-0000-000000000001'
 ON CONFLICT(week_id,person_id,recorded_group_id) DO UPDATE SET content=excluded.content,status=excluded.status;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM get_prayer_pending_drafts(ARRAY['da700000-0000-0000-0000-000000000001']::uuid[]) WHERE draft_content IS NOT NULL OR draft_updated_at IS NOT NULL) THEN RAISE EXCEPTION 'Same-content publication did not atomically clear draft'; END IF;
 RAISE NOTICE 'PASS: editor autosave persists; explicit publication clears draft atomically';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
