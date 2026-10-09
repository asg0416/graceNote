-- Only retire an unused installation. Never discard real graduation history.
BEGIN;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.department_transfers)
     OR EXISTS (SELECT 1 FROM public.department_transfer_members) THEN
    RAISE EXCEPTION 'Graduation history exists; retain the tables and use a forward fix.';
  END IF;
END;
$$;
DROP POLICY IF EXISTS people_department_transfer_read ON public.people;
DROP FUNCTION public.accept_department_transfer_members(uuid, jsonb, timestamptz) RESTRICT;
DROP FUNCTION public.graduate_department_members(uuid, uuid, integer, uuid[]) RESTRICT;
DROP TABLE public.department_transfer_members RESTRICT;
DROP TABLE public.department_transfers RESTRICT;
COMMIT;
