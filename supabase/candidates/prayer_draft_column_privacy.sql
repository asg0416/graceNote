-- Apply only after all app/admin wildcard prayer SELECTs have been replaced.
BEGIN;
DO $$ BEGIN
 IF to_regprocedure('public.get_prayer_pending_drafts(uuid[])') IS NULL THEN
  RAISE EXCEPTION 'Editor draft API must be installed first';
 END IF;
END $$;
REVOKE SELECT ON public.prayer_entries FROM PUBLIC,anon,authenticated;
REVOKE SELECT(draft_content,draft_updated_at) ON public.prayer_entries FROM PUBLIC,anon,authenticated;
GRANT SELECT(id,week_id,group_id,author_id,member_id,content,ai_refined_content,status,
  is_refining,created_at,updated_at,directory_member_id,together_count,first_published_at,
  person_id,membership_id,recorded_group_id,recorded_department_id,weekly_joint_group_id)
ON public.prayer_entries TO authenticated;
COMMIT;
