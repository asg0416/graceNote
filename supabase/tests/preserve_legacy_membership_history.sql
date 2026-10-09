-- Regression against the existing isolated clone; all writes roll back.
\set ON_ERROR_STOP on
BEGIN;
\ir ../candidates/preserve_legacy_membership_history.sql
CREATE TEMP TABLE prior_memberships AS SELECT * FROM public.memberships;
CREATE TEMP TABLE prior_people AS SELECT * FROM public.people;
CREATE TEMP TABLE orphan_groups AS
 SELECT gm.* FROM public.group_members gm
 WHERE gm.member_directory_id IS NOT NULL
 AND NOT EXISTS (SELECT 1 FROM public.member_directory md WHERE md.id=gm.member_directory_id);
DO $$ BEGIN
 IF (SELECT count(*) FROM orphan_groups) <> 7 THEN
   RAISE EXCEPTION 'Expected seven source orphan rows; review changed fixture';
 END IF;
 IF EXISTS (SELECT 1 FROM orphan_groups g LEFT JOIN public.memberships m ON m.legacy_group_member_id=g.id
   WHERE m.id IS NULL OR m.status <> 'ended' OR m.ends_at IS NULL) THEN
   RAISE EXCEPTION 'Canonical ended history is required before detach';
 END IF;
END $$;
UPDATE public.group_members SET member_directory_id=NULL, is_active=false
WHERE id IN (SELECT id FROM orphan_groups);
-- Repeated edits must not recreate phantom people after detachment.
UPDATE public.group_members SET is_active=false WHERE id IN (SELECT id FROM orphan_groups);
DO $$ BEGIN
 BEGIN
   UPDATE public.group_members SET member_directory_id='ffffffff-ffff-ffff-ffff-ffffffffffff'
   WHERE id=(SELECT id FROM orphan_groups LIMIT 1);
   RAISE EXCEPTION 'FAIL: missing directory accepted';
 EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'PASS: new missing directory rejected'; END;
 IF EXISTS ((SELECT * FROM public.memberships EXCEPT SELECT * FROM prior_memberships)
   UNION ALL (SELECT * FROM prior_memberships EXCEPT SELECT * FROM public.memberships)) THEN
   RAISE EXCEPTION 'FAIL: detaching legacy reference changed canonical membership history';
 END IF;
 IF EXISTS ((SELECT * FROM public.people EXCEPT SELECT * FROM prior_people)
   UNION ALL (SELECT * FROM prior_people EXCEPT SELECT * FROM public.people)) THEN
   RAISE EXCEPTION 'FAIL: detaching legacy reference changed people';
 END IF;
 RAISE NOTICE 'PASS: seven legacy links detached; all person rows and membership histories unchanged';
END $$;
ROLLBACK;
