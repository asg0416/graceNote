-- Isolated synthetic rows, rolled back. No email/SMS/remote provider is invoked.
\set ON_ERROR_STOP on
BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $test$
DECLARE c uuid:=gen_random_uuid(); a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
 p uuid; original uuid;
BEGIN
 INSERT INTO public.churches(id,name) VALUES(c,'Synthetic nested identity church');
 INSERT INTO auth.users(id,email,raw_user_meta_data,raw_app_meta_data)
 VALUES(a,'nested-'||a||'@example.invalid',jsonb_build_object('full_name','Synthetic nested','church_id',c),'{"groo_erasure_test":true}');
 SELECT person_id INTO p FROM public.profiles WHERE id=a;
 IF p IS NULL OR NOT EXISTS(SELECT 1 FROM public.people WHERE id=p AND primary_profile_id=a) THEN
  RAISE EXCEPTION 'FAIL: Auth-trigger signup did not materialize its person';
 END IF;
 SET CONSTRAINTS ALL IMMEDIATE;
 original:=p;
 UPDATE public.profiles SET full_name='Synthetic renamed' WHERE id=a;
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id=original AND display_name='Synthetic renamed') THEN
  RAISE EXCEPTION 'FAIL: ordinary profile edit no longer synchronizes identity';
 END IF;
 IF (SELECT count(*) FROM public.people WHERE primary_profile_id=a)<>1 THEN
  RAISE EXCEPTION 'FAIL: profile synchronization duplicated identity';
 END IF;
 -- Existing onboarding flow: initially no church, then join one.
 SET CONSTRAINTS ALL DEFERRED;
 INSERT INTO auth.users(id,email,raw_user_meta_data,raw_app_meta_data)
 VALUES(b,'nested-'||b||'@example.invalid','{"full_name":"Synthetic onboarding"}','{"groo_erasure_test":true}');
 IF EXISTS(SELECT 1 FROM public.profiles WHERE id=b AND person_id IS NOT NULL) THEN
  RAISE EXCEPTION 'FAIL: churchless signup gained an unsolicited identity';
 END IF;
 UPDATE public.profiles SET church_id=c WHERE id=b;
 SELECT person_id INTO p FROM public.profiles WHERE id=b;
 IF p IS NULL OR p=original OR NOT EXISTS(SELECT 1 FROM public.people WHERE id=p AND primary_profile_id=b) THEN
  RAISE EXCEPTION 'FAIL: onboarding did not create an independent identity';
 END IF;
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE NOTICE 'PASS: nested signup, direct profile update and churchless onboarding preserve one identity per account';
END;
$test$;
ROLLBACK;
