-- Private personal prayer and sermon-note records.
--
-- Both owner_profile_id and person_id are stored deliberately. The profile
-- foreign key is the account-erasure boundary, while person_id preserves the
-- canonical person scope used by RLS. Public prayer interactions remain in
-- prayer_interactions and are not duplicated here.
BEGIN;

CREATE TABLE IF NOT EXISTS public.personal_devotions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_profile_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE CASCADE,
  person_id uuid NOT NULL
    REFERENCES public.people(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('prayer', 'sermon_note')),
  title text NOT NULL,
  body text NOT NULL,
  entry_date date NOT NULL DEFAULT current_date,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT personal_devotions_title_length
    CHECK (char_length(btrim(title)) BETWEEN 1 AND 120),
  CONSTRAINT personal_devotions_body_length
    CHECK (char_length(btrim(body)) BETWEEN 1 AND 20000)
);

-- The first local candidate used a one-shot prayed_at cache. It is replaced by
-- the daily child table below; the column and its check must not survive a
-- re-application of this candidate.
ALTER TABLE public.personal_devotions
  DROP CONSTRAINT IF EXISTS personal_devotions_prayed_only_for_prayer;
ALTER TABLE public.personal_devotions
  DROP COLUMN IF EXISTS prayed_at;

CREATE INDEX IF NOT EXISTS personal_devotions_owner_date_idx
  ON public.personal_devotions(
    owner_profile_id,
    person_id,
    entry_date DESC,
    updated_at DESC,
    id DESC
  );

-- One row per private prayer note and Seoul calendar date. The devotion FK
-- removes marks when a note is deleted; owner_profile_id removes them when an
-- account is erased even if the person is retained for historical records.
CREATE TABLE IF NOT EXISTS public.personal_devotion_prayer_days (
  devotion_id uuid NOT NULL
    REFERENCES public.personal_devotions(id) ON DELETE CASCADE,
  prayer_date date NOT NULL DEFAULT
    ((CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date),
  owner_profile_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY (devotion_id, prayer_date)
);

CREATE INDEX IF NOT EXISTS personal_devotion_prayer_days_owner_date_idx
  ON public.personal_devotion_prayer_days(
    owner_profile_id,
    prayer_date DESC,
    devotion_id
  );

-- The owner is always bound by the current authenticated profile. Trusted
-- service-role maintenance may provide both values explicitly.
CREATE OR REPLACE FUNCTION public.bind_personal_owner()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  current_account uuid := (SELECT auth.uid());
  current_person uuid;
BEGIN
  IF coalesce(auth.role(), '') = 'service_role' THEN
    IF NEW.owner_profile_id IS NULL OR NEW.person_id IS NULL THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Trusted writes must provide an owner profile and person.';
    END IF;
    RETURN NEW;
  END IF;

  IF current_account IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Authentication required.';
  END IF;

  SELECT p.person_id
    INTO current_person
    FROM public.profiles AS p
   WHERE p.id = current_account;

  IF current_person IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'A canonical person link is required.';
  END IF;

  IF TG_OP = 'UPDATE'
     AND (OLD.owner_profile_id IS DISTINCT FROM current_account
       OR OLD.person_id IS DISTINCT FROM current_person) THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Personal record ownership cannot be changed.';
  END IF;

  NEW.owner_profile_id := current_account;
  NEW.person_id := current_person;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.bind_personal_owner() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS personal_devotions_bind_owner
  ON public.personal_devotions;
CREATE TRIGGER personal_devotions_bind_owner
  BEFORE INSERT OR UPDATE ON public.personal_devotions
  FOR EACH ROW EXECUTE FUNCTION public.bind_personal_owner();

CREATE OR REPLACE FUNCTION public.set_personal_devotion_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := clock_timestamp();
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.set_personal_devotion_updated_at()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS personal_devotions_updated_at
  ON public.personal_devotions;
CREATE TRIGGER personal_devotions_updated_at
  BEFORE UPDATE ON public.personal_devotions
  FOR EACH ROW EXECUTE FUNCTION public.set_personal_devotion_updated_at();

-- Every day row is checked against the current Seoul date and the canonical
-- owner/person pair of its prayer note. The app cannot provide prayer_date or
-- owner_profile_id; the trigger and RLS supply and verify both values.
CREATE OR REPLACE FUNCTION public.bind_personal_prayer_day()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  current_account uuid := (SELECT auth.uid());
  current_person uuid;
  devotion_owner uuid;
  devotion_person uuid;
  devotion_kind text;
  seoul_today date := ((CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date);
BEGIN
  IF NEW.prayer_date IS DISTINCT FROM seoul_today THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = 'Prayer marks can only be recorded for today in Seoul.';
  END IF;

  SELECT d.owner_profile_id, d.person_id, d.kind
    INTO devotion_owner, devotion_person, devotion_kind
    FROM public.personal_devotions AS d
   WHERE d.id = NEW.devotion_id;

  IF devotion_owner IS NULL
     OR devotion_kind IS DISTINCT FROM 'prayer' THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Only the owner can mark a personal prayer note.';
  END IF;

  IF coalesce(auth.role(), '') = 'service_role' THEN
    NEW.owner_profile_id := coalesce(NEW.owner_profile_id, devotion_owner);
    IF NEW.owner_profile_id IS DISTINCT FROM devotion_owner THEN
      RAISE EXCEPTION USING
        ERRCODE = '42501',
        MESSAGE = 'Prayer mark ownership cannot be changed.';
    END IF;
    RETURN NEW;
  END IF;

  IF current_account IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Authentication required.';
  END IF;

  SELECT p.person_id
    INTO current_person
    FROM public.profiles AS p
   WHERE p.id = current_account;

  IF current_person IS NULL
     OR devotion_owner IS DISTINCT FROM current_account
     OR devotion_person IS DISTINCT FROM current_person THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'Only the owner person can mark a personal prayer note.';
  END IF;

  NEW.owner_profile_id := current_account;
  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION public.bind_personal_prayer_day()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS personal_devotion_prayer_days_bind_owner
  ON public.personal_devotion_prayer_days;
CREATE TRIGGER personal_devotion_prayer_days_bind_owner
  BEFORE INSERT ON public.personal_devotion_prayer_days
  FOR EACH ROW EXECUTE FUNCTION public.bind_personal_prayer_day();

ALTER TABLE public.personal_devotions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.personal_devotion_prayer_days ENABLE ROW LEVEL SECURITY;

-- Column grants survive table-level REVOKE, so remove every writable column
-- explicitly before granting the small app surface below.
REVOKE ALL ON TABLE public.personal_devotions
  FROM PUBLIC, anon, authenticated;
REVOKE
  INSERT(
    id, owner_profile_id, person_id, kind, title, body, entry_date,
    created_at, updated_at
  ),
  UPDATE(
    id, owner_profile_id, person_id, kind, title, body, entry_date,
    created_at, updated_at
  ),
  REFERENCES(
    id, owner_profile_id, person_id, kind, title, body, entry_date,
    created_at, updated_at
  )
  ON public.personal_devotions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.personal_devotions TO authenticated;
GRANT INSERT(kind, title, body, entry_date),
  UPDATE(kind, title, body, entry_date),
  DELETE ON TABLE public.personal_devotions TO authenticated;
GRANT ALL ON TABLE public.personal_devotions TO service_role;

REVOKE ALL ON TABLE public.personal_devotion_prayer_days
  FROM PUBLIC, anon, authenticated;
REVOKE
  INSERT(devotion_id, prayer_date, owner_profile_id, created_at),
  UPDATE(devotion_id, prayer_date, owner_profile_id, created_at),
  REFERENCES(devotion_id, prayer_date, owner_profile_id, created_at)
  ON public.personal_devotion_prayer_days FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.personal_devotion_prayer_days TO authenticated;
GRANT INSERT(devotion_id) ON TABLE public.personal_devotion_prayer_days
  TO authenticated;
GRANT ALL ON TABLE public.personal_devotion_prayer_days TO service_role;

DROP POLICY IF EXISTS "Personal devotions own account person"
  ON public.personal_devotions;
CREATE POLICY "Personal devotions own account person"
  ON public.personal_devotions FOR SELECT TO authenticated
  USING (
    owner_profile_id = (SELECT auth.uid())
    AND person_id = (
      SELECT p.person_id
        FROM public.profiles AS p
       WHERE p.id = (SELECT auth.uid())
    )
  );

DROP POLICY IF EXISTS "Personal devotions insert own account person"
  ON public.personal_devotions;
CREATE POLICY "Personal devotions insert own account person"
  ON public.personal_devotions FOR INSERT TO authenticated
  WITH CHECK (
    owner_profile_id = (SELECT auth.uid())
    AND person_id = (
      SELECT p.person_id
        FROM public.profiles AS p
       WHERE p.id = (SELECT auth.uid())
    )
  );

DROP POLICY IF EXISTS "Personal devotions update own account person"
  ON public.personal_devotions;
CREATE POLICY "Personal devotions update own account person"
  ON public.personal_devotions FOR UPDATE TO authenticated
  USING (
    owner_profile_id = (SELECT auth.uid())
    AND person_id = (
      SELECT p.person_id
        FROM public.profiles AS p
       WHERE p.id = (SELECT auth.uid())
    )
  )
  WITH CHECK (
    owner_profile_id = (SELECT auth.uid())
    AND person_id = (
      SELECT p.person_id
        FROM public.profiles AS p
       WHERE p.id = (SELECT auth.uid())
    )
  );

DROP POLICY IF EXISTS "Personal devotions delete own account person"
  ON public.personal_devotions;
CREATE POLICY "Personal devotions delete own account person"
  ON public.personal_devotions FOR DELETE TO authenticated
  USING (
    owner_profile_id = (SELECT auth.uid())
    AND person_id = (
      SELECT p.person_id
        FROM public.profiles AS p
       WHERE p.id = (SELECT auth.uid())
    )
  );

DROP POLICY IF EXISTS "Personal prayer days own account person select"
  ON public.personal_devotion_prayer_days;
CREATE POLICY "Personal prayer days own account person select"
  ON public.personal_devotion_prayer_days FOR SELECT TO authenticated
  USING (
    owner_profile_id = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1
        FROM public.personal_devotions AS d
        JOIN public.profiles AS viewer
          ON viewer.id = (SELECT auth.uid())
       WHERE d.id = personal_devotion_prayer_days.devotion_id
         AND d.kind = 'prayer'
         AND d.owner_profile_id = (SELECT auth.uid())
         AND d.person_id = viewer.person_id
    )
  );

DROP POLICY IF EXISTS "Personal prayer days own account person insert"
  ON public.personal_devotion_prayer_days;
CREATE POLICY "Personal prayer days own account person insert"
  ON public.personal_devotion_prayer_days FOR INSERT TO authenticated
  WITH CHECK (
    owner_profile_id = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1
        FROM public.personal_devotions AS d
        JOIN public.profiles AS viewer
          ON viewer.id = (SELECT auth.uid())
       WHERE d.id = personal_devotion_prayer_days.devotion_id
         AND d.kind = 'prayer'
         AND d.owner_profile_id = (SELECT auth.uid())
         AND d.person_id = viewer.person_id
    )
  );

COMMENT ON TABLE public.personal_devotions IS
  '로그인한 본인의 계정·person 쌍만 읽고 쓰는 개인기도/설교 메모. owner_profile_id 삭제 CASCADE는 계정 탈퇴 정리용이며 person_id가 canonical identity다.';
COMMENT ON TABLE public.personal_devotion_prayer_days IS
  '본인 개인기도의 서울 기준 일별 기도 표시. 기록 당시 조작을 막고 개인기도 원문과 계정 탈퇴에 함께 정리된다.';

COMMIT;
