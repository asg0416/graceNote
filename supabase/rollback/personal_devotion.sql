-- Only remove an unused installation. Existing private notes must be retained.
BEGIN;
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.personal_devotions)
     OR EXISTS (SELECT 1 FROM public.personal_devotion_prayer_days) THEN
    RAISE EXCEPTION 'Private records exist; preserve them and use a forward fix.';
  END IF;
END;
$$;
DROP TABLE public.personal_devotion_prayer_days RESTRICT;
DROP TABLE public.personal_devotions RESTRICT;
DROP FUNCTION public.bind_personal_prayer_day() RESTRICT;
DROP FUNCTION public.bind_personal_owner() RESTRICT;
DROP FUNCTION public.set_personal_devotion_updated_at() RESTRICT;
COMMIT;
