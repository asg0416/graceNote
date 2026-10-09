-- Own published history is independent of the current church/directory projection.
BEGIN;
CREATE OR REPLACE FUNCTION public.get_own_person_prayer_history()
RETURNS SETOF jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE account_id uuid:=auth.uid(); canonical_person uuid;
BEGIN
 IF account_id IS NULL THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Authentication required.'; END IF;
 SELECT person_id INTO canonical_person FROM public.profiles WHERE id=account_id;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Active account required.'; END IF;
 IF EXISTS(SELECT 1 FROM public.account_deletion_requests WHERE user_id=account_id AND status IN ('processing','completed')) THEN
  RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='Account deletion is processing.';
 END IF;
 RETURN QUERY
 SELECT jsonb_build_object(
  'id',p.id,'content',p.content,'person_id',p.person_id,
  'first_published_at',p.first_published_at,'updated_at',p.updated_at,
  'recorded_group_name',g.name,
  'weeks',jsonb_build_object('week_date',w.week_date)
 ) FROM public.prayer_entries p JOIN public.weeks w ON w.id=p.week_id
 LEFT JOIN public.groups g ON g.id=coalesce(p.recorded_group_id,p.group_id) AND g.church_id=w.church_id
 WHERE p.status='published' AND (
  (canonical_person IS NOT NULL AND p.person_id=canonical_person)
  OR (p.person_id IS NULL AND p.member_id=account_id)
 ) ORDER BY p.first_published_at DESC NULLS LAST,p.id DESC;
END $$;
REVOKE ALL ON FUNCTION public.get_own_person_prayer_history() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_own_person_prayer_history() TO authenticated;
COMMENT ON FUNCTION public.get_own_person_prayer_history() IS '로그인한 본인의 공개 기도 이력만 반환. 현재 교회/명부 유무와 무관하며 다른 계정/인물 ID 인자를 받지 않는다. 과거 주차 날짜는 해당 본인 기록에 한정한다.';
COMMIT;
