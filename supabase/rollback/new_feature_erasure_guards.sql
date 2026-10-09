-- Installation rollback only; keeps records and existing feature RLS intact.
BEGIN;
DO $$ DECLARE target text; BEGIN
  FOREACH target IN ARRAY ARRAY['department_transfers','department_transfer_members',
    'personal_devotions','personal_devotion_prayer_days','weekly_joint_groups']
  LOOP
    EXECUTE format('DROP TRIGGER account_erasure_write_guard ON public.%I',target);
    EXECUTE format('DROP POLICY "Account erasure access guard" ON public.%I',target);
  END LOOP;
END $$;
COMMIT;
