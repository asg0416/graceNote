BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.people(id,display_name) VALUES('fde10000-0000-0000-0000-000000000001','Synthetic private history owner');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES('fde20000-0000-0000-0000-000000000001','private-history-guard@example.invalid','{"full_name":"Synthetic private history owner"}');
UPDATE public.profiles SET person_id='fde10000-0000-0000-0000-000000000001' WHERE id='fde20000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF private.profile_person_has_history('fde10000-0000-0000-0000-000000000001','fde20000-0000-0000-0000-000000000001',NULL) THEN
  RAISE EXCEPTION 'Unused own placeholder incorrectly marked as historical'; END IF;
END $$;
INSERT INTO public.personal_devotions(owner_profile_id,person_id,kind,title,body) VALUES
('fde20000-0000-0000-0000-000000000001','fde10000-0000-0000-0000-000000000001','prayer','Synthetic private prayer','Synthetic body');
DO $$ BEGIN
 IF NOT private.profile_person_has_history('fde10000-0000-0000-0000-000000000001','fde20000-0000-0000-0000-000000000001',NULL) THEN
  RAISE EXCEPTION 'Personal prayer must prevent disposable-placeholder handling'; END IF;
 IF NOT private.person_has_direct_reference('fde10000-0000-0000-0000-000000000001') THEN
  RAISE EXCEPTION 'Canonical reference guard missed personal data'; END IF;
 RAISE NOTICE 'PASS: an unused placeholder can be linked, but personal prayer history prevents destructive replacement';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
