-- Synthetic fixtures only; safe for the isolated clone and DEV, always rolled back.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES
 ('af700000-0000-0000-0000-000000000001','Synthetic write church A'),
 ('af700000-0000-0000-0000-000000000002','Synthetic write church B');
INSERT INTO public.departments(id,church_id,name) VALUES
 ('af710000-0000-0000-0000-000000000001','af700000-0000-0000-0000-000000000001','Synthetic write department A'),
 ('af710000-0000-0000-0000-000000000002','af700000-0000-0000-0000-000000000002','Synthetic write department B');
SELECT set_config('request.jwt.claims','{"role":"service_role"}',true);
DO $$ DECLARE saved public.member_directory; original_person uuid; periods jsonb; BEGIN
 SELECT * INTO saved FROM public.upsert_member_person_membership(
  p_church_id=>'af700000-0000-0000-0000-000000000001',p_department_id=>'af710000-0000-0000-0000-000000000001',
  p_full_name=>'Synthetic cache member');
 original_person:=saved.person_id;
 SELECT jsonb_agg(jsonb_build_object('id',m.id,'person',m.person_id,'church',m.church_id,'starts',m.starts_at,'ends',m.ends_at,'status',m.status))
 INTO periods FROM public.memberships m WHERE m.person_id=original_person;
 UPDATE public.people SET church_id=NULL WHERE id=original_person;
 SELECT * INTO saved FROM public.upsert_member_person_membership(p_member_directory_id=>saved.id,p_full_name=>'Synthetic null cache edit');
 IF saved.person_id IS DISTINCT FROM original_person OR saved.full_name<>'Synthetic null cache edit' THEN RAISE EXCEPTION 'FAIL: NULL cache edit'; END IF;
 UPDATE public.people SET church_id='af700000-0000-0000-0000-000000000002' WHERE id=original_person;
 SELECT * INTO saved FROM public.upsert_member_person_membership(p_member_directory_id=>saved.id,p_full_name=>'Synthetic stale cache edit');
 IF saved.person_id IS DISTINCT FROM original_person OR saved.full_name<>'Synthetic stale cache edit' THEN RAISE EXCEPTION 'FAIL: stale cache edit'; END IF;
 IF (SELECT church_id FROM public.people WHERE id=original_person) IS DISTINCT FROM saved.church_id THEN RAISE EXCEPTION 'FAIL: cache not refreshed from validated affiliation'; END IF;
 IF periods IS DISTINCT FROM (SELECT jsonb_agg(jsonb_build_object('id',m.id,'person',m.person_id,'church',m.church_id,'starts',m.starts_at,'ends',m.ends_at,'status',m.status)) FROM public.memberships m WHERE m.person_id=original_person) THEN
  RAISE EXCEPTION 'FAIL: profile edit changed affiliation periods'; END IF;
 BEGIN
  PERFORM public.upsert_member_person_membership(p_person_id=>original_person,
   p_church_id=>'af700000-0000-0000-0000-000000000002',p_department_id=>'af710000-0000-0000-0000-000000000002',p_full_name=>'Forbidden transfer');
  RAISE EXCEPTION 'FAIL: ordinary write moved person across churches';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: cross-church write rejected'; END;
 BEGIN
  -- The deferred period constraint permits staging this conflict, never commit it.
  INSERT INTO public.memberships(person_id,church_id,department_id,role,status,starts_at)
  VALUES(original_person,'af700000-0000-0000-0000-000000000002','af710000-0000-0000-0000-000000000002','member','active',now());
  PERFORM public.upsert_member_person_membership(p_member_directory_id=>saved.id,p_full_name=>'Forbidden ambiguous edit');
  RAISE EXCEPTION 'FAIL: conflicting affiliations were silently resolved';
 EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: conflicting current affiliations rejected'; END;
 IF (SELECT display_name FROM public.people WHERE id=original_person) IS DISTINCT FROM 'Synthetic stale cache edit' THEN
  RAISE EXCEPTION 'FAIL: rejected write changed person'; END IF;
 IF has_function_privilege('authenticated','private.resolve_person_write_church(uuid)','EXECUTE')
    OR has_function_privilege('anon','private.resolve_person_write_church(uuid)','EXECUTE')
    OR has_function_privilege('service_role','private.resolve_person_write_church(uuid)','EXECUTE') THEN
  RAISE EXCEPTION 'FAIL: internal resolver is directly callable'; END IF;
 RAISE NOTICE 'PASS: NULL/stale cache edits preserve person and affiliation periods';
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
