-- Performance optimization: hot-path FK indexes + RLS InitPlan wrapping.
--
-- Pure performance improvement: no schema semantics, grants, or row-visibility
-- rules are changed. All index creations are idempotent (IF NOT EXISTS), and
-- policy rewrites are guarded by pg_policies lookup so they apply cleanly on
-- both DEV and PROD snapshots.

-- 1. Hot-path foreign key indexes (prevent sequential scans on joins, RLS, and erasure)
CREATE INDEX IF NOT EXISTS idx_profiles_church_id
  ON public.profiles (church_id);
CREATE INDEX IF NOT EXISTS idx_profiles_person_id
  ON public.profiles (person_id);
CREATE INDEX IF NOT EXISTS idx_profiles_department_id
  ON public.profiles (department_id);

CREATE INDEX IF NOT EXISTS idx_memberships_department_id
  ON public.memberships (department_id);
CREATE INDEX IF NOT EXISTS idx_memberships_group_id
  ON public.memberships (group_id);

CREATE INDEX IF NOT EXISTS idx_prayer_entries_group_id
  ON public.prayer_entries (group_id);
CREATE INDEX IF NOT EXISTS idx_prayer_entries_author_id
  ON public.prayer_entries (author_id);
CREATE INDEX IF NOT EXISTS idx_prayer_entries_member_id
  ON public.prayer_entries (member_id);

CREATE INDEX IF NOT EXISTS idx_attendance_group_id
  ON public.attendance (group_id);

CREATE INDEX IF NOT EXISTS idx_prayer_interactions_profile_id
  ON public.prayer_interactions (profile_id);

CREATE INDEX IF NOT EXISTS idx_notices_church_id
  ON public.notices (church_id);
CREATE INDEX IF NOT EXISTS idx_notices_department_id
  ON public.notices (department_id);

CREATE INDEX IF NOT EXISTS idx_notice_reads_user_id
  ON public.notice_reads (user_id);

CREATE INDEX IF NOT EXISTS idx_inquiries_user_id
  ON public.inquiries (user_id);

CREATE INDEX IF NOT EXISTS idx_regrouping_plan_assignments_person_id
  ON public.regrouping_plan_assignments (person_id);
CREATE INDEX IF NOT EXISTS idx_regrouping_plan_assignments_plan_group_id
  ON public.regrouping_plan_assignments (plan_group_id);

DO $$
BEGIN
  IF to_regclass('public.department_transfer_members') IS NOT NULL THEN
    CREATE INDEX IF NOT EXISTS idx_department_transfer_members_person_id
      ON public.department_transfer_members (person_id);
    CREATE INDEX IF NOT EXISTS idx_department_transfer_members_dest_dept_id
      ON public.department_transfer_members (destination_department_id);
  END IF;
END;
$$;

-- 2. Wrap auth.uid() and statement-stable helpers in InitPlans (SELECT ...)
-- on frequently-read tables so PostgreSQL evaluates them once per query
-- instead of once per scanned row.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'in_app_messages'
      AND policyname = 'IAM select active messages'
  ) THEN
    ALTER POLICY "IAM select active messages" ON public.in_app_messages
      USING (
        is_active = true
        AND is_deleted = false
        AND now() >= starts_at
        AND (expires_at IS NULL OR now() < expires_at)
        AND (church_id IS NULL OR church_id = (SELECT public.get_my_church_id()))
        AND (department_id IS NULL OR department_id = (
          SELECT p.department_id FROM public.profiles p
          WHERE p.id = (SELECT auth.uid()) LIMIT 1
        ))
        AND (target_role = 'all' OR target_role = (
          SELECT p.role FROM public.profiles p
          WHERE p.id = (SELECT auth.uid()) LIMIT 1
        ))
      );
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'in_app_messages'
      AND policyname = 'IAM master manage all'
  ) THEN
    ALTER POLICY "IAM master manage all" ON public.in_app_messages
      USING ((SELECT public.check_is_master()))
      WITH CHECK ((SELECT public.check_is_master()));
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'in_app_messages'
      AND policyname = 'IAM church admin manage'
  ) THEN
    ALTER POLICY "IAM church admin manage" ON public.in_app_messages
      USING (
        church_id IS NOT NULL
        AND church_id = (
          SELECT p.church_id FROM public.profiles p
          WHERE p.id = (SELECT auth.uid())
            AND p.role = 'admin'
            AND p.admin_status = 'approved'
          LIMIT 1
        )
      )
      WITH CHECK (
        church_id IS NOT NULL
        AND church_id = (
          SELECT p.church_id FROM public.profiles p
          WHERE p.id = (SELECT auth.uid())
            AND p.role = 'admin'
            AND p.admin_status = 'approved'
          LIMIT 1
        )
      );
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'iam_survey_responses'
      AND policyname = 'Survey responses insert own'
  ) THEN
    ALTER POLICY "Survey responses insert own" ON public.iam_survey_responses
      WITH CHECK (user_id = (SELECT auth.uid()));
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'iam_survey_responses'
      AND policyname = 'Survey responses select own'
  ) THEN
    ALTER POLICY "Survey responses select own" ON public.iam_survey_responses
      USING (user_id = (SELECT auth.uid()));
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'iam_survey_responses'
      AND policyname = 'survey_master_all'
  ) THEN
    ALTER POLICY "survey_master_all" ON public.iam_survey_responses
      USING ((SELECT public.check_is_master()))
      WITH CHECK ((SELECT public.check_is_master()));
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'notices'
      AND policyname = 'Notices admin manage'
  ) THEN
    ALTER POLICY "Notices admin manage" ON public.notices
      USING (public.can_manage_department(church_id, department_id) OR (SELECT public.check_is_master()))
      WITH CHECK (public.can_manage_department(church_id, department_id) OR (SELECT public.check_is_master()));
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'no_meeting_days'
      AND policyname = 'no_meeting_days_select'
  ) THEN
    ALTER POLICY "no_meeting_days_select" ON public.no_meeting_days
      USING (
        (SELECT public.check_is_master())
        OR public.can_manage_department(
          (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
          no_meeting_days.department_id
        )
        OR department_id IN (
          SELECT p.department_id FROM public.profiles p
          WHERE p.id = (SELECT auth.uid()) AND p.department_id IS NOT NULL
        )
      );
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'no_meeting_days'
      AND policyname = 'no_meeting_days_write'
  ) THEN
    ALTER POLICY "no_meeting_days_write" ON public.no_meeting_days
      USING (
        (SELECT public.check_is_master())
        OR public.can_manage_department(
          (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
          no_meeting_days.department_id
        )
      )
      WITH CHECK (
        (SELECT public.check_is_master())
        OR public.can_manage_department(
          (SELECT d.church_id FROM public.departments d WHERE d.id = no_meeting_days.department_id),
          no_meeting_days.department_id
        )
      );
  END IF;
END;
$$;
