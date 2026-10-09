-- Deactivation of one group member preserves every other affiliation.
DO $patch$
DECLARE definition text;
BEGIN
 definition := pg_get_functiondef('public.upsert_canonical_person_membership(uuid,uuid,uuid,uuid,text,text,text,text,text,text,date,date,text,text,uuid,uuid,boolean,timestamptz,timestamptz,boolean,boolean,boolean)'::regprocedure);
 IF position($old$    v_ends_at := CASE
      WHEN p_is_active IS FALSE AND v_target_membership.status = 'active'
      THEN greatest(v_target_membership.starts_at,
        least(coalesce(v_target_membership.ends_at, clock_timestamp()), clock_timestamp()))
      ELSE coalesce(p_ends_at, v_target_membership.ends_at)
    END;$old$ IN definition)=0 THEN RAISE EXCEPTION 'Writer definition changed; review before applying'; END IF;
 definition := replace(definition,$old$    v_ends_at := CASE
      WHEN p_is_active IS FALSE AND v_target_membership.status = 'active'
      THEN greatest(v_target_membership.starts_at,
        least(coalesce(v_target_membership.ends_at, clock_timestamp()), clock_timestamp()))
      ELSE coalesce(p_ends_at, v_target_membership.ends_at)
    END;$old$,$new$    v_ends_at := coalesce(p_ends_at, v_target_membership.ends_at);$new$);
 EXECUTE definition;
END $patch$;
