-- Isolated local synthetic metadata only; all fixtures roll back.
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL storage.allow_delete_query = 'true';
INSERT INTO public.churches(id,name) VALUES
 ('ad440000-0000-0000-0000-000000000001','Synthetic media A'),
 ('ad440000-0000-0000-0000-000000000002','Synthetic media B');
INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES
 ('cd440000-0000-0000-0000-000000000001','iam-member@example.invalid','{"full_name":"Synthetic member"}'),
 ('cd440000-0000-0000-0000-000000000002','iam-admin@example.invalid','{"full_name":"Synthetic admin"}'),
 ('cd440000-0000-0000-0000-000000000003','iam-master@example.invalid','{"full_name":"Synthetic master"}'),
 ('cd440000-0000-0000-0000-000000000004','iam-coadmin@example.invalid','{"full_name":"Synthetic coadmin"}'),
 ('cd440000-0000-0000-0000-000000000005','iam-other-admin@example.invalid','{"full_name":"Synthetic other admin"}');
UPDATE public.profiles SET church_id='ad440000-0000-0000-0000-000000000001' WHERE id IN ('cd440000-0000-0000-0000-000000000001','cd440000-0000-0000-0000-000000000002','cd440000-0000-0000-0000-000000000003');
UPDATE public.profiles SET role='admin',admin_status='approved' WHERE id='cd440000-0000-0000-0000-000000000002';
UPDATE public.profiles SET is_master=true WHERE id='cd440000-0000-0000-0000-000000000003';
UPDATE public.profiles SET role='admin',admin_status='approved',church_id='ad440000-0000-0000-0000-000000000001' WHERE id='cd440000-0000-0000-0000-000000000004';
UPDATE public.profiles SET role='admin',admin_status='approved',church_id='ad440000-0000-0000-0000-000000000002' WHERE id='cd440000-0000-0000-0000-000000000005';
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000002","role":"authenticated"}',true);
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES
 ('iam-images','synthetic-iam-own.png','cd440000-0000-0000-0000-000000000002'),
 ('iam-images','synthetic-iam-shared.png','cd440000-0000-0000-0000-000000000002'),
 ('iam-images','synthetic-iam-global.png','cd440000-0000-0000-0000-000000000002'),
 ('iam-images','synthetic-iam-live.png','cd440000-0000-0000-0000-000000000002');
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000004","role":"authenticated"}',true);
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','synthetic-iam-coadmin.png','cd440000-0000-0000-0000-000000000004');
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000005","role":"authenticated"}',true);
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','synthetic-iam-other.png','cd440000-0000-0000-0000-000000000005');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','synthetic-iam-service-context.png','cd440000-0000-0000-0000-000000000002');
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM private.iam_media_ownership WHERE object_name='synthetic-iam-service-context.png' AND church_id='ad440000-0000-0000-0000-000000000001' AND uploader_id='cd440000-0000-0000-0000-000000000002') THEN
  RAISE EXCEPTION 'FAIL: Storage service persistence lost uploader scope'; END IF;
 RAISE NOTICE 'PASS: Storage service metadata uses trusted owner_id without end-user JWT';
END $$;
DELETE FROM storage.objects WHERE bucket_id='iam-images' AND name='synthetic-iam-service-context.png';
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000002","role":"authenticated"}',true);
DO $$ BEGIN
 BEGIN
  INSERT INTO storage.objects(bucket_id,name,owner_id) VALUES('iam-images','synthetic-iam-forged-owner.png','cd440000-0000-0000-0000-000000000005');
  RAISE EXCEPTION 'FAIL: caller forged uploader identity';
 EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'PASS: authenticated caller cannot forge uploader'; END;
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000003","role":"authenticated"}',true);
INSERT INTO public.in_app_messages(id,church_id,title,body,type,display_type,target_role,starts_at,is_active,is_deleted,image_url,slides) VALUES
 ('fd440000-0000-0000-0000-000000000001','ad440000-0000-0000-0000-000000000002','Synthetic other scope','','announcement','slide_up','all',now(),false,true,'HTTPS://example.invalid/storage/v1/object/public/iam-images/synthetic-iam-shared%2Epng?width=100',null),
 ('fd440000-0000-0000-0000-000000000002',null,'Synthetic global','','announcement','slide_up','all',now(),false,true,null,'[{"image_url":"https://example.invalid/storage/v1/object/public/iam-images/synthetic-iam-global.png#fragment"}]'),
 ('fd440000-0000-0000-0000-000000000003','ad440000-0000-0000-0000-000000000001','Synthetic same scope','','announcement','slide_up','all',now(),false,true,'https://example.invalid/storage/v1/object/public/iam-images/synthetic-iam-coadmin.png','{"malformed":"slides"}'),
 ('fd440000-0000-0000-0000-000000000004','ad440000-0000-0000-0000-000000000001','Synthetic still referenced','','announcement','slide_up','all',now(),false,false,'https://example.invalid/storage/v1/object/public/iam-images/synthetic-iam-live.png',null);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000001","role":"authenticated"}',true);
DO $$ DECLARE n integer; BEGIN
 DELETE FROM storage.objects WHERE bucket_id='iam-images' AND name LIKE 'synthetic-iam-%';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>0 THEN RAISE EXCEPTION 'FAIL: ordinary member deleted IAM files'; END IF;
 RAISE NOTICE 'PASS: ordinary member cannot delete IAM files';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000002","role":"authenticated"}',true);
-- A forged deleted message must not claim another church's unreferenced upload.
INSERT INTO public.in_app_messages(church_id,title,body,type,display_type,target_role,starts_at,is_active,is_deleted,image_url)
VALUES('ad440000-0000-0000-0000-000000000001','Synthetic forged ownership','','announcement','slide_up','all',now(),false,true,'https://example.invalid/storage/v1/object/public/iam-images/synthetic-iam-other.png');
-- A coadministrator replaces an image before the client cleans up its former file.
UPDATE public.in_app_messages SET image_url=NULL WHERE id='fd440000-0000-0000-0000-000000000003';
DO $$ DECLARE n integer; BEGIN
 DELETE FROM storage.objects WHERE bucket_id='iam-images' AND name LIKE 'synthetic-iam-%';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>2 THEN RAISE EXCEPTION 'FAIL: expected own unreferenced and same-church deleted assets only, got %',n; END IF;
 IF EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='iam-images' AND name IN ('synthetic-iam-own.png','synthetic-iam-coadmin.png')) THEN RAISE EXCEPTION 'FAIL: legitimate cleanup failed'; END IF;
 RAISE NOTICE 'PASS: own draft and same-church deleted message cleanup work; other owner, church, global, and live references protected';
END $$;
SELECT set_config('request.jwt.claims','{"sub":"cd440000-0000-0000-0000-000000000003","role":"authenticated"}',true);
DO $$ DECLARE n integer; BEGIN
 DELETE FROM storage.objects WHERE bucket_id='iam-images' AND name LIKE 'synthetic-iam-%';
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>3 THEN RAISE EXCEPTION 'FAIL: master cleanup scope incorrect, got %',n; END IF;
 IF NOT EXISTS(SELECT 1 FROM storage.objects WHERE bucket_id='iam-images' AND name='synthetic-iam-live.png') THEN RAISE EXCEPTION 'FAIL: master broke a referenced image'; END IF;
 RAISE NOTICE 'PASS: master can clean unused files without breaking live references';
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
