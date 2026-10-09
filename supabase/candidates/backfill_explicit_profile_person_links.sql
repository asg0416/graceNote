-- Only use existing account foreign keys; never infer ownership from name/phone.
BEGIN;
CREATE TEMP TABLE profile_link_prayers_before ON COMMIT DROP AS SELECT * FROM public.prayer_entries;
CREATE TEMP TABLE profile_link_attendance_before ON COMMIT DROP AS SELECT * FROM public.attendance;
CREATE TEMP TABLE profile_link_memberships_before ON COMMIT DROP AS SELECT * FROM public.memberships;
CREATE TEMP TABLE profile_link_directories_before ON COMMIT DROP AS SELECT * FROM public.member_directory;
WITH explicit_links AS (
 SELECT p.id, (array_agg(DISTINCT md.person_id))[1] AS person_id
 FROM public.profiles p JOIN public.member_directory md ON md.profile_id=p.id
 JOIN public.people pe ON pe.id=md.person_id
 WHERE p.person_id IS NULL
 GROUP BY p.id
 HAVING count(DISTINCT md.person_id)=1 AND bool_and(pe.primary_profile_id=p.id)
  AND bool_and(md.church_id=p.church_id AND pe.church_id=p.church_id)
)
UPDATE public.profiles p SET person_id=l.person_id FROM explicit_links l WHERE p.id=l.id;
DO $function$ BEGIN
 IF EXISTS((SELECT * FROM public.prayer_entries EXCEPT SELECT * FROM profile_link_prayers_before)
  UNION ALL (SELECT * FROM profile_link_prayers_before EXCEPT SELECT * FROM public.prayer_entries))
 OR EXISTS((SELECT * FROM public.attendance EXCEPT SELECT * FROM profile_link_attendance_before)
  UNION ALL (SELECT * FROM profile_link_attendance_before EXCEPT SELECT * FROM public.attendance))
 OR EXISTS((SELECT * FROM public.memberships EXCEPT SELECT * FROM profile_link_memberships_before)
  UNION ALL (SELECT * FROM profile_link_memberships_before EXCEPT SELECT * FROM public.memberships))
 OR EXISTS((SELECT * FROM public.member_directory EXCEPT SELECT * FROM profile_link_directories_before)
  UNION ALL (SELECT * FROM profile_link_directories_before EXCEPT SELECT * FROM public.member_directory)) THEN
  RAISE EXCEPTION 'Profile link backfill changed existing history or directory data';
 END IF;
END $function$;
COMMIT;
