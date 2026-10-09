BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO public.churches(id,name) VALUES
('fdc10000-0000-0000-0000-000000000001','Synthetic profile source'),
('fdc10000-0000-0000-0000-000000000002','Synthetic profile target');
INSERT INTO public.people(id,church_id,display_name) VALUES
('fdc20000-0000-0000-0000-000000000001','fdc10000-0000-0000-0000-000000000001','Synthetic profile person');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
('fdc30000-0000-0000-0000-000000000001','canonical-profile-basics@example.invalid','{"full_name":"Synthetic profile person"}');
UPDATE public.profiles SET church_id='fdc10000-0000-0000-0000-000000000001',person_id='fdc20000-0000-0000-0000-000000000001'
WHERE id='fdc30000-0000-0000-0000-000000000001';
UPDATE public.profiles SET avatar_url='https://example.invalid/profile.png',wedding_anniversary='2020-01-02'
WHERE id='fdc30000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id='fdc20000-0000-0000-0000-000000000001' AND avatar_url='https://example.invalid/profile.png' AND wedding_anniversary='2020-01-02') THEN
  RAISE EXCEPTION 'Profile edit did not reach canonical person basics'; END IF;
END $$;
UPDATE public.profiles SET church_id='fdc10000-0000-0000-0000-000000000002',wedding_anniversary=NULL
WHERE id='fdc30000-0000-0000-0000-000000000001';
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id='fdc20000-0000-0000-0000-000000000001' AND wedding_anniversary='2020-01-02') THEN
  RAISE EXCEPTION 'Church transfer reset canonical anniversary'; END IF;
 RAISE NOTICE 'PASS: explicit profile edits update canonical basics; transfer cleanup preserves them';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
