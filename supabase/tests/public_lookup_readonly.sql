-- Synthetic data only; rollback every fixture and attempted change.
\set ON_ERROR_STOP on
BEGIN;
INSERT INTO public.churches(id,name) VALUES ('ab380000-0000-0000-0000-000000000001','Synthetic public lookup');
INSERT INTO public.departments(id,church_id,name,is_active) VALUES
 ('ab380000-0000-0000-0000-000000000002','ab380000-0000-0000-0000-000000000001','Synthetic active',true),
 ('ab380000-0000-0000-0000-000000000003','ab380000-0000-0000-0000-000000000001','Synthetic inactive',false);
SET LOCAL ROLE anon;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.public_church_list WHERE id='ab380000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL public church lookup'; END IF;
 IF (SELECT count(*) FROM public.public_department_list WHERE church_id='ab380000-0000-0000-0000-000000000001') <> 1 THEN RAISE EXCEPTION 'FAIL active department lookup'; END IF;
 BEGIN
  UPDATE public.public_church_list SET name='Unauthorized' WHERE id='ab380000-0000-0000-0000-000000000001';
  RAISE EXCEPTION 'FAIL anonymous church update';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  INSERT INTO public.public_department_list(id,church_id,name) VALUES('ab380000-0000-0000-0000-000000000004','ab380000-0000-0000-0000-000000000001','Unauthorized');
  RAISE EXCEPTION 'FAIL anonymous department insert';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET LOCAL ROLE authenticated;
DO $$ BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.public_church_list WHERE id='ab380000-0000-0000-0000-000000000001') THEN RAISE EXCEPTION 'FAIL authenticated lookup'; END IF;
 BEGIN
  DELETE FROM public.public_department_list WHERE id='ab380000-0000-0000-0000-000000000002';
  RAISE EXCEPTION 'FAIL authenticated department delete';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE v text; r text; p text; BEGIN
 FOREACH v IN ARRAY ARRAY['public.public_church_list','public.public_department_list'] LOOP
  FOREACH r IN ARRAY ARRAY['anon','authenticated'] LOOP
   FOREACH p IN ARRAY ARRAY['INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER'] LOOP
    IF has_table_privilege(r,v,p) THEN RAISE EXCEPTION 'FAIL remaining privilege % % %',v,r,p; END IF;
    IF p IN ('INSERT','UPDATE','REFERENCES') AND has_any_column_privilege(r,v,p) THEN RAISE EXCEPTION 'FAIL remaining column privilege % % %',v,r,p; END IF;
   END LOOP;
  END LOOP;
 END LOOP;
 IF (SELECT name FROM public.churches WHERE id='ab380000-0000-0000-0000-000000000001') <> 'Synthetic public lookup' THEN RAISE EXCEPTION 'FAIL church changed'; END IF;
 IF (SELECT count(*) FROM public.departments WHERE church_id='ab380000-0000-0000-0000-000000000001') <> 2 THEN RAISE EXCEPTION 'FAIL departments changed'; END IF;
END $$;
ROLLBACK;
