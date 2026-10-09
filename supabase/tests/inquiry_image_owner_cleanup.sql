-- Storage metadata is synthetic and rolled back; actual file API is verified separately.
\set ON_ERROR_STOP on
BEGIN;
-- Isolated local synthetic metadata only. Real DEV files must use the Storage API.
SET LOCAL storage.allow_delete_query = 'true';
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('cd420000-0000-0000-0000-000000000001','storage-owner@example.invalid','{"full_name":"Synthetic owner"}'),
 ('cd420000-0000-0000-0000-000000000002','storage-other@example.invalid','{"full_name":"Synthetic other"}');
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES
 ('inquiry_images','cd420000-0000-0000-0000-000000000001/own.png','cd420000-0000-0000-0000-000000000001'),
 ('inquiry_images','cd420000-0000-0000-0000-000000000001/admin-reply.png','cd420000-0000-0000-0000-000000000002'),
 ('inquiry_images','cd420000-0000-0000-0000-000000000002/other.png','cd420000-0000-0000-0000-000000000002'),
 ('inquiry_images','cd420000-0000-0000-0000-000000000002/wrong-folder.png','cd420000-0000-0000-0000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cd420000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE deleted integer; BEGIN
 DELETE FROM storage.objects WHERE bucket_id='inquiry_images' AND name IN (
  'cd420000-0000-0000-0000-000000000001/own.png',
  'cd420000-0000-0000-0000-000000000001/admin-reply.png',
  'cd420000-0000-0000-0000-000000000002/other.png',
  'cd420000-0000-0000-0000-000000000002/wrong-folder.png');
 GET DIAGNOSTICS deleted=ROW_COUNT;
 IF deleted<>1 THEN RAISE EXCEPTION 'FAIL: expected only own folder and owned file deletion, got %',deleted; END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='inquiry_images' AND name='cd420000-0000-0000-0000-000000000001/own.png') THEN
  RAISE EXCEPTION 'FAIL: own temporary file retained'; END IF;
 RAISE NOTICE 'PASS: own cleanup works; other uploader, admin reply, and wrong folder are protected';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
