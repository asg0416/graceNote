-- A person survives church changes. church_id is a compatibility cache, not identity.
BEGIN;
ALTER TABLE public.people ALTER COLUMN church_id DROP NOT NULL;
ALTER TABLE public.people DROP CONSTRAINT IF EXISTS people_church_id_fkey;
ALTER TABLE public.people ADD CONSTRAINT people_church_id_fkey
 FOREIGN KEY(church_id) REFERENCES public.churches(id) ON DELETE SET NULL;
DROP POLICY IF EXISTS "Phase2 people admin select" ON public.people;
DROP POLICY IF EXISTS "People current affiliation or self" ON public.people;
CREATE POLICY "People current affiliation or self" ON public.people FOR SELECT TO authenticated
USING (
 public.check_is_master() OR primary_profile_id=auth.uid()
 OR EXISTS(SELECT 1 FROM public.member_directory md WHERE md.person_id=people.id
   AND md.church_id=public.get_my_church_id() AND md.is_active IS NOT FALSE)
 OR EXISTS(SELECT 1 FROM public.memberships m WHERE m.person_id=people.id
   AND m.church_id=public.get_my_church_id() AND m.status='active'
   AND m.starts_at<=now() AND (m.ends_at IS NULL OR m.ends_at>now()))
);
COMMENT ON COLUMN public.people.church_id IS '기존 API 호환용 현재 교회 캐시. 사람 식별자는 id이며, 소속과 과거 이력은 memberships 및 교회별 상세 정보로 판단한다.';
-- This trigger duplicates a subset of on_member_directory_membership_sync.
DROP TRIGGER IF EXISTS on_directory_group_change ON public.member_directory;
-- The obsolete phone-only linker has no trigger dependency; RESTRICT is deliberate.
DROP FUNCTION IF EXISTS public.sync_profile_and_directory_by_phone() RESTRICT;
-- A verified account keeps access to its own history after a church transfer.
DROP POLICY IF EXISTS "Own person membership history" ON public.memberships;
CREATE POLICY "Own person membership history" ON public.memberships FOR SELECT TO authenticated
USING (person_id IN(SELECT pr.person_id FROM public.profiles pr WHERE pr.id=auth.uid()));
DROP POLICY IF EXISTS "Own person prayer history" ON public.prayer_entries;
CREATE POLICY "Own person prayer history" ON public.prayer_entries FOR SELECT TO authenticated
USING (person_id IN(SELECT pr.person_id FROM public.profiles pr WHERE pr.id=auth.uid()));
DROP POLICY IF EXISTS "Own person attendance history" ON public.attendance;
CREATE POLICY "Own person attendance history" ON public.attendance FOR SELECT TO authenticated
USING (person_id IN(SELECT pr.person_id FROM public.profiles pr WHERE pr.id=auth.uid()));
DROP POLICY IF EXISTS "Own person detail history" ON public.member_profiles;
CREATE POLICY "Own person detail history" ON public.member_profiles FOR SELECT TO authenticated
USING (person_id IN(SELECT pr.person_id FROM public.profiles pr WHERE pr.id=auth.uid()));
COMMIT;
