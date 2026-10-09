-- Additive API/atomic publication preparation. Column access cutover is separate.
BEGIN;
CREATE OR REPLACE FUNCTION public.get_prayer_pending_drafts(p_prayer_ids uuid[])
RETURNS TABLE(id uuid,draft_content text,draft_updated_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
BEGIN
  IF auth.uid() IS NULL OR NOT coalesce(public.account_access_allowed(),false) THEN
    RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active authenticated account required';
  END IF;
  IF coalesce(cardinality(p_prayer_ids),0)>500 THEN
    RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='At most 500 prayer IDs per request';
  END IF;
  RETURN QUERY SELECT pe.id,pe.draft_content,pe.draft_updated_at
  FROM public.prayer_entries pe
  WHERE pe.id=ANY(coalesce(p_prayer_ids,'{}'::uuid[]))
    AND (
      pe.member_id=auth.uid()
      OR EXISTS (
        SELECT 1 FROM public.weeks w JOIN public.groups g
          ON g.id=coalesce(pe.recorded_group_id,pe.group_id) AND g.church_id=w.church_id
        WHERE w.id=pe.week_id AND (
          coalesce(public.check_is_master(),false)
          OR coalesce(public.is_admin_approved(w.church_id),false)
          OR coalesce(public.can_manage_group_week_record_submission(g.id,w.id,w.church_id),false)
          OR coalesce(public.can_act_for_weekly_joint_source(g.id,w.id,w.church_id),false)
        )
      )
    );
END;
$$;
REVOKE ALL ON FUNCTION public.get_prayer_pending_drafts(uuid[]) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.get_prayer_pending_drafts(uuid[]) TO authenticated;
COMMENT ON FUNCTION public.get_prayer_pending_drafts(uuid[]) IS
  'Editor-only pending drafts. Public prayer reads must exclude draft columns.';

CREATE OR REPLACE FUNCTION private.clear_pending_draft_on_publication()
RETURNS trigger LANGUAGE plpgsql SET search_path TO '' AS $$
BEGIN
  IF NEW.status='published' THEN
    NEW.draft_content:=NULL;
    NEW.draft_updated_at:=NULL;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION private.clear_pending_draft_on_publication() FROM PUBLIC,anon,authenticated,service_role;
-- UPDATE OF detects explicit publication even when the text did not change.
-- Autosaving a pending draft updates only draft columns, so it stays intact.
CREATE TRIGGER clear_pending_draft_on_publication
BEFORE INSERT OR UPDATE OF content,status ON public.prayer_entries
FOR EACH ROW EXECUTE FUNCTION private.clear_pending_draft_on_publication();
COMMIT;
