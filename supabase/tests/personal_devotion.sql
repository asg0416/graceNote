-- Run against an isolated local clone after applying
-- supabase/candidates/personal_devotion.sql. Every synthetic row is rolled back.
\set ON_ERROR_STOP on
BEGIN;

GRANT USAGE ON SCHEMA public, auth TO anon, authenticated, service_role;

INSERT INTO public.churches(id, name) VALUES
  ('d1000000-0000-0000-0000-000000000001', 'Synthetic personal A'),
  ('d1000000-0000-0000-0000-000000000002', 'Synthetic personal B');

INSERT INTO auth.users(id, email, raw_user_meta_data) VALUES
  ('d4000000-0000-0000-0000-000000000001',
   'personal-a@example.invalid', '{"full_name":"Synthetic personal A"}'),
  ('d4000000-0000-0000-0000-000000000002',
   'personal-b@example.invalid', '{"full_name":"Synthetic personal B"}');

INSERT INTO public.people(id, church_id, display_name) VALUES
  ('d5000000-0000-0000-0000-000000000001',
   'd1000000-0000-0000-0000-000000000001', 'Synthetic person A'),
  ('d5000000-0000-0000-0000-000000000002',
   'd1000000-0000-0000-0000-000000000002', 'Synthetic person B');

INSERT INTO public.profiles(
  id, church_id, full_name, person_id, is_onboarding_complete
) VALUES
  ('d4000000-0000-0000-0000-000000000001',
   'd1000000-0000-0000-0000-000000000001', 'Synthetic profile A',
   'd5000000-0000-0000-0000-000000000001', true),
  ('d4000000-0000-0000-0000-000000000002',
   'd1000000-0000-0000-0000-000000000002', 'Synthetic profile B',
   'd5000000-0000-0000-0000-000000000002', true)
ON CONFLICT (id) DO UPDATE SET
  church_id = EXCLUDED.church_id,
  full_name = EXCLUDED.full_name,
  person_id = EXCLUDED.person_id,
  is_onboarding_complete = EXCLUDED.is_onboarding_complete;

-- Trusted fixtures cover a valid private row for each account and a
-- deliberately mismatched account/person pair. The latter must be invisible.
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO public.personal_devotions(
  id, owner_profile_id, person_id, kind, title, body, entry_date
) VALUES (
  'd6000000-0000-0000-0000-000000000001',
  'd4000000-0000-0000-0000-000000000001',
  'd5000000-0000-0000-0000-000000000001',
  'prayer', 'Synthetic private A', 'Only person A can read this.', '2026-09-06'
), (
  'd6000000-0000-0000-0000-000000000002',
  'd4000000-0000-0000-0000-000000000002',
  'd5000000-0000-0000-0000-000000000002',
  'sermon_note', 'Synthetic private B', 'Only person B can read this.', '2026-09-06'
), (
  'd6000000-0000-0000-0000-000000000003',
  'd4000000-0000-0000-0000-000000000001',
  'd5000000-0000-0000-0000-000000000002',
  'prayer', 'Synthetic mismatched', 'The pair must remain private.', '2026-09-06'
);

-- A trusted fixture proves that account erasure removes child rows even when
-- the canonical person is retained. It also supplies an RLS pair-mismatch row.
DO $$ DECLARE today date;
BEGIN
  today := (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date;
  INSERT INTO public.personal_devotion_prayer_days(
    devotion_id, prayer_date, owner_profile_id
  ) VALUES (
    'd6000000-0000-0000-0000-000000000003', today,
    'd4000000-0000-0000-0000-000000000001'
  );
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"d4000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

DO $$ DECLARE own_count integer; day_count integer; BEGIN
  SELECT count(*) INTO own_count FROM public.personal_devotions;
  SELECT count(*) INTO day_count FROM public.personal_devotion_prayer_days;
  IF own_count <> 1
     OR day_count <> 0
     OR NOT EXISTS (
       SELECT 1 FROM public.personal_devotions
        WHERE id = 'd6000000-0000-0000-0000-000000000001'
     )
     OR EXISTS (
       SELECT 1 FROM public.personal_devotions
        WHERE id IN (
          'd6000000-0000-0000-0000-000000000002',
          'd6000000-0000-0000-0000-000000000003'
        )
     ) THEN
    RAISE EXCEPTION 'FAIL: private rows crossed the account/person boundary';
  END IF;
  RAISE NOTICE 'PASS: private rows and day rows require the caller pair';
END $$;

-- The app creates a note without identity values; the trigger binds the
-- authenticated profile and canonical person atomically.
INSERT INTO public.personal_devotions(kind, title, body, entry_date)
VALUES ('sermon_note', 'Synthetic inserted note', 'Bound to person A.', '2026-09-07');

DO $$ DECLARE owner_id uuid; linked_person_id uuid; BEGIN
  SELECT owner_profile_id, personal_devotions.person_id
    INTO owner_id, linked_person_id
    FROM public.personal_devotions
   WHERE title = 'Synthetic inserted note';
  IF owner_id <> auth.uid()
     OR linked_person_id <> 'd5000000-0000-0000-0000-000000000001' THEN
    RAISE EXCEPTION 'FAIL: owner trigger did not bind account/person';
  END IF;
END $$;

DO $$ BEGIN
  UPDATE public.personal_devotions
     SET title = 'Synthetic inserted note edited', entry_date = '2026-09-08'
   WHERE title = 'Synthetic inserted note';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FAIL: own personal update was rejected';
  END IF;
END $$;

DO $$ BEGIN
  UPDATE public.personal_devotions
     SET title = 'Unauthorized update'
   WHERE id = 'd6000000-0000-0000-0000-000000000002';
  IF FOUND THEN
    RAISE EXCEPTION 'FAIL: another person''s row updated';
  END IF;
  RAISE NOTICE 'PASS: update requires the caller''s account/person pair';
END $$;

-- The app sends only the devotion id. The database chooses Seoul's current
-- date and the primary key makes a second mark a safe duplicate.
DO $$ DECLARE
  marked_date date;
  marked_owner uuid;
  expected_date date;
BEGIN
  expected_date := (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date;
  INSERT INTO public.personal_devotion_prayer_days(devotion_id)
  VALUES ('d6000000-0000-0000-0000-000000000001')
  RETURNING prayer_date, owner_profile_id INTO marked_date, marked_owner;
  IF marked_date IS DISTINCT FROM expected_date
     OR marked_owner IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'FAIL: prayer day did not bind Seoul date and owner';
  END IF;
END $$;

DO $$ BEGIN
  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(devotion_id)
    VALUES ('d6000000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL: duplicate prayer day was accepted';
  EXCEPTION WHEN unique_violation THEN
    RAISE NOTICE 'PASS: duplicate prayer day is protected by the unique key';
  END;
END $$;

-- Authenticated callers cannot provide a backdated column. The trusted path
-- is also checked by the trigger so a privileged fixture cannot forge a day.
DO $$ BEGIN
  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(
      devotion_id, prayer_date
    ) VALUES (
      'd6000000-0000-0000-0000-000000000001',
      ((CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date - 1)
    );
    RAISE EXCEPTION 'FAIL: authenticated caller backdated a prayer mark';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: authenticated caller cannot provide prayer date';
  END;
END $$;

RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
DO $$ BEGIN
  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(
      devotion_id, prayer_date, owner_profile_id
    ) VALUES (
      'd6000000-0000-0000-0000-000000000001',
      ((CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Seoul')::date - 1),
      'd4000000-0000-0000-0000-000000000001'
    );
    RAISE EXCEPTION 'FAIL: trusted caller backdated a prayer mark';
  EXCEPTION WHEN check_violation THEN
    RAISE NOTICE 'PASS: database rejects backdated prayer marks';
  END;
END $$;

SET LOCAL ROLE authenticated;
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"d4000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

DO $$ BEGIN
  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(devotion_id)
    VALUES ('d6000000-0000-0000-0000-000000000004');
    RAISE EXCEPTION 'FAIL: unknown devotion accepted a prayer mark';
  EXCEPTION WHEN foreign_key_violation OR insufficient_privilege THEN
    RAISE NOTICE 'PASS: unknown devotion cannot be marked';
  END;

  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(devotion_id)
    VALUES ('d6000000-0000-0000-0000-000000000002');
    RAISE EXCEPTION 'FAIL: sermon note accepted a prayer mark';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: only personal prayer notes can be marked';
  END;
END $$;

DO $$ BEGIN
  DELETE FROM public.personal_devotions
   WHERE title = 'Synthetic inserted note edited';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'FAIL: own personal delete was rejected';
  END IF;
END $$;

-- A different account sees exactly its own note and cannot see the mismatched
-- row or the first account's daily mark.
SELECT set_config(
  'request.jwt.claims',
  '{"sub":"d4000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);
DO $$ BEGIN
  IF (SELECT count(*) FROM public.personal_devotions) <> 1
     OR (SELECT count(*) FROM public.personal_devotion_prayer_days) <> 0
     OR NOT EXISTS (
       SELECT 1 FROM public.personal_devotions
        WHERE id = 'd6000000-0000-0000-0000-000000000002'
     ) THEN
    RAISE EXCEPTION 'FAIL: second account saw the wrong private rows';
  END IF;
  RAISE NOTICE 'PASS: second account remains isolated';
END $$;

RESET ROLE;
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
-- Profile deletion is the account-erasure boundary. The person remains so
-- shared historical records are not implicitly erased with the account.
DELETE FROM public.profiles
 WHERE id = 'd4000000-0000-0000-0000-000000000001';

DO $$ BEGIN
  IF EXISTS (
    SELECT 1 FROM public.personal_devotions
     WHERE owner_profile_id = 'd4000000-0000-0000-0000-000000000001'
  ) OR EXISTS (
    SELECT 1 FROM public.personal_devotion_prayer_days
     WHERE owner_profile_id = 'd4000000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: account deletion did not cascade private rows';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.people
     WHERE id = 'd5000000-0000-0000-0000-000000000001'
  ) THEN
    RAISE EXCEPTION 'FAIL: account deletion removed the canonical person';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.personal_devotions
     WHERE id = 'd6000000-0000-0000-0000-000000000002'
  ) THEN
    RAISE EXCEPTION 'FAIL: account deletion removed another account''s note';
  END IF;
  RAISE NOTICE 'PASS: profile erasure removes private rows and preserves person history';
END $$;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
DO $$ BEGIN
  BEGIN
    PERFORM count(*) FROM public.personal_devotions;
    RAISE EXCEPTION 'FAIL: anonymous personal devotion read';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anonymous personal devotion access denied';
  END;
  BEGIN
    INSERT INTO public.personal_devotions(kind, title, body, entry_date)
    VALUES ('prayer', 'Unauthorized', 'Unauthorized', '2026-09-08');
    RAISE EXCEPTION 'FAIL: anonymous personal devotion insert';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anonymous personal devotion write denied';
  END;
  BEGIN
    INSERT INTO public.personal_devotion_prayer_days(devotion_id)
    VALUES ('d6000000-0000-0000-0000-000000000002');
    RAISE EXCEPTION 'FAIL: anonymous prayer mark insert';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: anonymous prayer mark write denied';
  END;
END $$;

RESET ROLE;
DO $$ BEGIN
  IF has_table_privilege('anon', 'public.personal_devotions', 'SELECT')
     OR has_table_privilege(
       'anon', 'public.personal_devotion_prayer_days', 'SELECT'
     ) THEN
    RAISE EXCEPTION 'FAIL: anonymous table grant remains';
  END IF;
  IF has_column_privilege(
    'authenticated', 'public.personal_devotions', 'owner_profile_id', 'INSERT'
  ) OR has_column_privilege(
    'authenticated', 'public.personal_devotion_prayer_days',
    'prayer_date', 'INSERT'
  ) THEN
    RAISE EXCEPTION 'FAIL: authenticated identity/date insert grant remains';
  END IF;
  IF has_table_privilege(
    'authenticated', 'public.personal_devotion_prayer_days', 'UPDATE'
  ) THEN
    RAISE EXCEPTION 'FAIL: authenticated prayer day update grant remains';
  END IF;
END $$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
