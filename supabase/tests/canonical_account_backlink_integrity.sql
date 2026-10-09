BEGIN;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$
DECLARE u uuid:=gen_random_uuid(); p uuid:=gen_random_uuid(); other_person uuid:=gen_random_uuid();
BEGIN
 INSERT INTO auth.users(id,email,raw_user_meta_data) VALUES(u,'backlink-'||u::text||'@example.invalid','{"full_name":"Synthetic backlink"}');
 INSERT INTO public.people(id,display_name) VALUES(p,'Synthetic correct person'),(other_person,'Synthetic wrong person');
 UPDATE public.profiles SET person_id=p WHERE id=u;
 UPDATE public.people SET primary_profile_id=u WHERE id=p;
 SET CONSTRAINTS account_person_backlink_people,account_person_backlink_profiles IMMEDIATE;
 BEGIN
  UPDATE public.people SET primary_profile_id=NULL WHERE id=p;
  UPDATE public.people SET primary_profile_id=u WHERE id=other_person;
  RAISE EXCEPTION 'FAIL: reverse link to another person accepted';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
 IF NOT EXISTS(SELECT 1 FROM public.people WHERE id=p AND primary_profile_id=u) THEN
  RAISE EXCEPTION 'FAIL: rejected reverse link damaged correct link';
 END IF;
 SET CONSTRAINTS ALL IMMEDIATE;
 RAISE NOTICE 'PASS: reverse account link must point to the same canonical person';
END $$;
ROLLBACK;
