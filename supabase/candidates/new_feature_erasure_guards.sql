-- Extend the existing deletion boundary to newly introduced features.
BEGIN;
DO $$ DECLARE target text; BEGIN
  FOREACH target IN ARRAY ARRAY['department_transfers','department_transfer_members',
    'personal_devotions','personal_devotion_prayer_days','weekly_joint_groups']
  LOOP
    IF EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid=format('public.%I',target)::regclass
      AND tgname='account_erasure_write_guard') THEN
      RAISE EXCEPTION 'Guard already exists on %, inspect before applying', target;
    END IF;
    EXECUTE format('CREATE TRIGGER account_erasure_write_guard BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor()',target);
    EXECUTE format('CREATE POLICY "Account erasure access guard" ON public.%I AS RESTRICTIVE FOR ALL TO authenticated USING ((SELECT public.account_access_allowed())) WITH CHECK ((SELECT public.account_access_allowed()))',target);
  END LOOP;
END $$;
COMMIT;
