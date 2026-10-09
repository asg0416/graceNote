-- Requires preserve_legacy_membership_history.sql. Capture a private backup first.
-- A missing row cannot be reconstructed by name/phone; preserve canonical history.
BEGIN;
LOCK TABLE public.group_members, public.memberships, public.people IN SHARE ROW EXCLUSIVE MODE;
CREATE TEMP TABLE transition_memberships_before ON COMMIT DROP AS SELECT * FROM public.memberships;
CREATE TEMP TABLE transition_people_before ON COMMIT DROP AS SELECT * FROM public.people;
CREATE TEMP TABLE transition_orphan_links ON COMMIT DROP AS
 SELECT gm.id FROM public.group_members gm
 WHERE gm.member_directory_id IS NOT NULL
 AND NOT EXISTS (SELECT 1 FROM public.member_directory md WHERE md.id=gm.member_directory_id);
DO $$ BEGIN
 IF EXISTS (SELECT 1 FROM transition_orphan_links g
   LEFT JOIN public.memberships m ON m.legacy_group_member_id=g.id
   WHERE m.id IS NULL OR m.status <> 'ended' OR m.ends_at IS NULL) THEN
   RAISE EXCEPTION 'Manual review required: missing canonical ended membership';
 END IF;
END $$;
UPDATE public.group_members SET member_directory_id=NULL, is_active=false
WHERE id IN (SELECT id FROM transition_orphan_links);
DO $$ BEGIN
 IF EXISTS ((SELECT * FROM public.memberships EXCEPT SELECT * FROM transition_memberships_before)
   UNION ALL (SELECT * FROM transition_memberships_before EXCEPT SELECT * FROM public.memberships)) THEN
   RAISE EXCEPTION 'Canonical membership history changed; aborting repair';
 END IF;
 IF EXISTS ((SELECT * FROM public.people EXCEPT SELECT * FROM transition_people_before)
   UNION ALL (SELECT * FROM transition_people_before EXCEPT SELECT * FROM public.people)) THEN
   RAISE EXCEPTION 'Canonical people changed; aborting repair';
 END IF;
END $$;
COMMIT;
