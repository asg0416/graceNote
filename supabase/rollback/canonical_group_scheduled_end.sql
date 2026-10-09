DO $patch$ DECLARE definition text; BEGIN
 definition := pg_get_functiondef('public.handle_group_soft_end()'::regprocedure);
 IF position($old$  if NEW.is_active = true then
    -- Explicit reactivation clears an old end; editing an already-active
    -- group preserves a scheduled future end.
    if OLD.is_active is false then NEW.ended_at := null; end if;
    return NEW;
  end if;$old$ IN definition)=0 THEN RAISE EXCEPTION 'Group end definition changed'; END IF;
 EXECUTE replace(definition,$old$  if NEW.is_active = true then
    -- Explicit reactivation clears an old end; editing an already-active
    -- group preserves a scheduled future end.
    if OLD.is_active is false then NEW.ended_at := null; end if;
    return NEW;
  end if;$old$,$new$  if NEW.is_active = true then
    NEW.ended_at := null;
    return NEW;
  end if;$new$);
END $patch$;
