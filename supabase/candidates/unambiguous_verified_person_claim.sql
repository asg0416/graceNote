-- Apply after atomic_member_account_link.sql. Phone possession is not person identity.
BEGIN;
CREATE OR REPLACE FUNCTION private.can_claim_verified_person(p_person_id uuid, p_profile_id uuid, p_name text, p_phone text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS $$
  SELECT p_profile_id = auth.uid() AND private.has_verified_phone(p_profile_id, p_phone)
    AND EXISTS (SELECT 1 FROM public.people pe
      WHERE pe.id = p_person_id AND (pe.primary_profile_id IS NULL OR pe.primary_profile_id = p_profile_id)
      AND (
        (pe.normalized_phone = public.phase2_normalize_phone(p_phone) AND btrim(pe.display_name) = btrim(p_name))
        OR EXISTS (SELECT 1 FROM public.member_directory md WHERE md.person_id = pe.id AND md.church_id = pe.church_id
          AND public.phase2_normalize_phone(md.phone) = public.phase2_normalize_phone(p_phone) AND btrim(md.full_name) = btrim(p_name))
      )
      AND NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.person_id = pe.id AND p.id <> p_profile_id))
    AND NOT EXISTS (
      SELECT 1 FROM public.people other
      WHERE other.id <> p_person_id
        AND (
          (other.normalized_phone = public.phase2_normalize_phone(p_phone) AND btrim(other.display_name) = btrim(p_name))
          OR EXISTS (SELECT 1 FROM public.member_directory md WHERE md.person_id = other.id
            AND public.phase2_normalize_phone(md.phone) = public.phase2_normalize_phone(p_phone)
            AND btrim(md.full_name) = btrim(p_name))
        )
        -- During profile AFTER triggers, its old empty identity still exists until cleanup.
        -- Its explicit primary account and lack of history establish ownership in both phases.
        AND NOT EXISTS (SELECT 1 FROM public.profiles own
          WHERE own.id = p_profile_id
            AND other.primary_profile_id = own.id
            AND NOT private.profile_person_has_history(other.id, own.id, own.church_id))
    );
$$;
REVOKE ALL ON FUNCTION private.can_claim_verified_person(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated;
COMMIT;
