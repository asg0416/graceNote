-- DEV candidate: a signed-in member may create a service week only in their church.
BEGIN;
CREATE OR REPLACE FUNCTION public.ensure_week_exists(p_church_id uuid, p_week_date date)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $function$
DECLARE v_week_id uuid;
BEGIN
  IF p_church_id IS NULL OR p_week_date IS NULL THEN
    RAISE EXCEPTION USING ERRCODE='22004', MESSAGE='Church and week date are required.';
  END IF;
  IF coalesce(auth.role(),'') <> 'service_role' AND NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id=auth.uid()
      AND (p.is_master IS TRUE OR p.church_id=p_church_id)
  ) THEN
    RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='Week is outside your church.';
  END IF;
  INSERT INTO public.weeks(church_id,week_date) VALUES(p_church_id,p_week_date)
    ON CONFLICT(church_id,week_date) DO NOTHING;
  SELECT id INTO v_week_id FROM public.weeks WHERE church_id=p_church_id AND week_date=p_week_date;
  RETURN v_week_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.ensure_week_exists(uuid,date) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.ensure_week_exists(uuid,date) TO authenticated,service_role;
COMMIT;
