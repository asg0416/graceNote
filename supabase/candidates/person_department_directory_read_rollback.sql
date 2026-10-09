-- Rollback for person_department_directory_read.sql only.
-- It leaves public.member_directory and all canonical source data untouched.
BEGIN;

DROP FUNCTION IF EXISTS public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
);

DROP VIEW IF EXISTS public.person_department_directory_read;

COMMIT;
