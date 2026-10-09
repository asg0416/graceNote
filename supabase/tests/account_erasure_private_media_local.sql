-- NETWORK-NONE LOCAL CLONE ONLY. Fileless object metadata; all fixtures roll back.
\set ON_ERROR_STOP on
BEGIN;

DO $$ DECLARE bucket storage.buckets; BEGIN
  SELECT * INTO bucket FROM storage.buckets WHERE id='inquiry-private-images';
  IF NOT FOUND OR bucket.public OR bucket.file_size_limit<>10485760
    OR bucket.allowed_mime_types IS DISTINCT FROM ARRAY['image/jpeg','image/png','image/gif','image/webp','image/heic']::text[] THEN
    RAISE EXCEPTION 'FAIL: private inquiry bucket policy or upload limits differ';
  END IF;
END $$;

INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('ce710000-0000-0000-0000-000000000001','private-media-owner@example.invalid','{}'),
 ('ce710000-0000-0000-0000-000000000002','private-media-other@example.invalid','{}'),
 ('ce710000-0000-0000-0000-000000000003','private-media-master@example.invalid','{}');
UPDATE public.profiles SET is_master=true WHERE id='ce710000-0000-0000-0000-000000000003';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"ce710000-0000-0000-0000-000000000001","role":"authenticated"}',true);
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES
 ('inquiry-private-images','ce710000-0000-0000-0000-000000000001/owner.png','ce710000-0000-0000-0000-000000000001');
DO $$ BEGIN
  IF (SELECT count(*) FROM storage.objects WHERE bucket_id='inquiry-private-images')<>1 THEN
    RAISE EXCEPTION 'FAIL: owner cannot read own private image';
  END IF;
  BEGIN
    INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES
     ('inquiry-private-images','ce710000-0000-0000-0000-000000000002/wrong-folder.png','ce710000-0000-0000-0000-000000000001');
    RAISE EXCEPTION 'FAIL: owner uploaded into another user folder';
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS: owner-folder mismatch is rejected';
  END;
END $$;

SELECT set_config('request.jwt.claims','{"sub":"ce710000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
  IF (SELECT count(*) FROM storage.objects WHERE bucket_id='inquiry-private-images')<>0 THEN
    RAISE EXCEPTION 'FAIL: another member can read private inquiry media';
  END IF;
END $$;

RESET ROLE;
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES
 ('inquiry-private-images','ce710000-0000-0000-0000-000000000002/mismatched-owner.png','ce710000-0000-0000-0000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"ce710000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ BEGIN
  IF (SELECT count(*) FROM storage.objects WHERE bucket_id='inquiry-private-images')<>1 THEN
    RAISE EXCEPTION 'FAIL: owner mismatch bypasses private folder boundary';
  END IF;
END $$;

RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims','{"role":"anon"}',true);
DO $$ BEGIN
  IF (SELECT count(*) FROM storage.objects WHERE bucket_id='inquiry-private-images')<>0 THEN
    RAISE EXCEPTION 'FAIL: anonymous role can read private inquiry media';
  END IF;
END $$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"ce710000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ BEGIN
  IF (SELECT count(*) FROM storage.objects WHERE bucket_id='inquiry-private-images')<>2 THEN
    RAISE EXCEPTION 'FAIL: master cannot inspect private inquiry attachments';
  END IF;
END $$;

SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
