-- Canonical person details candidate.
--
-- This is a preparation candidate for the member_directory retirement. It
-- copies only person identity facts and department-scoped detail facts. It
-- deliberately does not copy organization, period, account, or contact
-- projections from member_directory. Apply only from the controlled database
-- cutover after reviewing the aggregate preflight result.
--
-- The source backup and migration metadata are private and contain no client
-- grants. Any non-NULL disagreement aborts the transaction before public data
-- is changed.

\set ON_ERROR_STOP on

BEGIN;

SELECT pg_advisory_xact_lock(
  hashtextextended('groo.person_department_details.v1', 0)
);

-- Keep the raw backup, conflict scan, and canonical seed on one stable source
-- while the controlled cutover is running. Reads continue; source DML waits.
LOCK TABLE public.member_directory, public.people, public.departments
  IN SHARE ROW EXCLUSIVE MODE;

CREATE SCHEMA IF NOT EXISTS private;

DO $guard$
BEGIN
  IF to_regclass('public.person_department_details') IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details already exists; inspect before rerunning the candidate.';
  END IF;

  IF to_regclass('private.member_directory_person_details_backup') IS NOT NULL
     OR to_regclass('private.person_department_details_people_backup') IS NOT NULL
     OR to_regclass('private.person_department_details_seed_backup') IS NOT NULL
     OR to_regclass('private.person_department_details_migration_meta') IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person department detail migration evidence already exists; inspect before rerunning the candidate.';
  END IF;
END
$guard$;

-- Remember whether each people column existed before this candidate. The
-- rollback uses these flags and never drops a pre-existing column.
CREATE TEMP TABLE _person_department_details_column_state (
  birth_date_was_present boolean NOT NULL,
  wedding_anniversary_was_present boolean NOT NULL,
  avatar_url_was_present boolean NOT NULL
) ON COMMIT DROP;

INSERT INTO _person_department_details_column_state
SELECT
  EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'birth_date'
  ),
  EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'wedding_anniversary'
  ),
  EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'avatar_url'
  );

ALTER TABLE public.people
  ADD COLUMN IF NOT EXISTS birth_date date,
  ADD COLUMN IF NOT EXISTS wedding_anniversary date,
  ADD COLUMN IF NOT EXISTS avatar_url text;

COMMENT ON COLUMN public.people.birth_date IS
  '사람 기본 정보. 명부의 부서·조·기간과 분리된 canonical 값.';
COMMENT ON COLUMN public.people.wedding_anniversary IS
  '사람 기본 정보. 명부의 부서·조·기간과 분리된 canonical 값.';
COMMENT ON COLUMN public.people.avatar_url IS
  '사람 기본 정보. 명부의 부서·조·기간과 분리된 canonical 값.';

-- The raw source remains private for recovery and later legacy-table
-- retirement. CTAS intentionally preserves every old column without making a
-- second public projection.
CREATE TABLE private.member_directory_person_details_backup AS
SELECT md.*, clock_timestamp() AS backed_up_at
FROM public.member_directory AS md
WITH NO DATA;

ALTER TABLE private.member_directory_person_details_backup
  ADD PRIMARY KEY (id);
ALTER TABLE private.member_directory_person_details_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.member_directory_person_details_backup
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.member_directory_person_details_backup IS
  'person_department_details 초기 이행 당시 member_directory 원본. 운영 복구 전용이며 클라이언트에 공개하지 않는다.';

INSERT INTO private.member_directory_person_details_backup
SELECT md.*, clock_timestamp()
FROM public.member_directory AS md;

CREATE TEMP TABLE _person_department_details_person_source ON COMMIT DROP AS
SELECT
  md.person_id,
  max(md.birth_date) AS birth_date,
  max(md.wedding_anniversary) AS wedding_anniversary,
  max(md.avatar_url) AS avatar_url,
  count(DISTINCT md.birth_date) AS birth_date_value_count,
  count(DISTINCT md.wedding_anniversary) AS wedding_anniversary_value_count,
  count(DISTINCT md.avatar_url) AS avatar_url_value_count
FROM public.member_directory AS md
WHERE md.person_id IS NOT NULL
GROUP BY md.person_id;

CREATE TEMP TABLE _person_department_details_department_source ON COMMIT DROP AS
SELECT
  md.person_id,
  md.department_id,
  max(md.family_name) AS family_name,
  max(md.spouse_name) AS spouse_name,
  max(md.children_info) AS children_info,
  max(md.notes) AS notes,
  coalesce(min(md.created_at), clock_timestamp()) AS created_at,
  count(DISTINCT md.family_name) AS family_name_value_count,
  count(DISTINCT md.spouse_name) AS spouse_name_value_count,
  count(DISTINCT md.children_info) AS children_info_value_count,
  count(DISTINCT md.notes) AS notes_value_count
FROM public.member_directory AS md
WHERE md.person_id IS NOT NULL
  AND md.department_id IS NOT NULL
GROUP BY md.person_id, md.department_id;

CREATE TABLE private.person_department_details_people_backup (
  person_id uuid PRIMARY KEY,
  old_birth_date date,
  old_wedding_anniversary date,
  old_avatar_url text,
  new_birth_date date,
  new_wedding_anniversary date,
  new_avatar_url text,
  backed_up_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE private.person_department_details_people_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.person_department_details_people_backup
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.person_department_details_people_backup IS
  'people 기본정보 컬럼의 이행 전·후 값. 정식 rollback 검증 전용이며 클라이언트에 공개하지 않는다.';

INSERT INTO private.person_department_details_people_backup (
  person_id,
  old_birth_date,
  old_wedding_anniversary,
  old_avatar_url,
  new_birth_date,
  new_wedding_anniversary,
  new_avatar_url
)
SELECT
  source.person_id,
  person.birth_date,
  person.wedding_anniversary,
  person.avatar_url,
  coalesce(person.birth_date, source.birth_date),
  coalesce(person.wedding_anniversary, source.wedding_anniversary),
  coalesce(person.avatar_url, source.avatar_url)
FROM _person_department_details_person_source AS source
JOIN public.people AS person
  ON person.id = source.person_id;

CREATE TABLE private.person_department_details_seed_backup (
  person_id uuid NOT NULL,
  department_id uuid NOT NULL,
  family_name text,
  spouse_name text,
  children_info text,
  notes text,
  created_at timestamptz NOT NULL,
  PRIMARY KEY (person_id, department_id)
);

ALTER TABLE private.person_department_details_seed_backup ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.person_department_details_seed_backup
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.person_department_details_seed_backup IS
  'person_department_details 초기 이행 예상 행. rollback 변경 감지 전용이며 클라이언트에 공개하지 않는다.';

INSERT INTO private.person_department_details_seed_backup (
  person_id,
  department_id,
  family_name,
  spouse_name,
  children_info,
  notes,
  created_at
)
SELECT
  source.person_id,
  source.department_id,
  source.family_name,
  source.spouse_name,
  source.children_info,
  source.notes,
  source.created_at
FROM _person_department_details_department_source AS source;

CREATE TABLE private.person_department_details_migration_meta (
  migration_key text PRIMARY KEY,
  source_row_count bigint NOT NULL,
  source_key_count bigint NOT NULL,
  duplicate_key_count bigint NOT NULL,
  duplicate_extra_row_count bigint NOT NULL,
  missing_person_count bigint NOT NULL,
  invalid_department_count bigint NOT NULL,
  person_birth_conflict_count bigint NOT NULL,
  person_wedding_conflict_count bigint NOT NULL,
  person_avatar_conflict_count bigint NOT NULL,
  department_detail_conflict_count bigint NOT NULL,
  people_birth_date_was_present boolean NOT NULL,
  people_wedding_anniversary_was_present boolean NOT NULL,
  people_avatar_url_was_present boolean NOT NULL,
  created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE private.person_department_details_migration_meta ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.person_department_details_migration_meta
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.person_department_details_migration_meta IS
  'person_department_details 이행의 aggregate metadata. 원문·개인 식별값은 저장하지 않는다.';

DO $validate$
DECLARE
  v_source_row_count bigint;
  v_source_key_count bigint;
  v_duplicate_key_count bigint;
  v_duplicate_extra_row_count bigint;
  v_missing_person_count bigint;
  v_invalid_department_count bigint;
  v_person_birth_conflict_count bigint;
  v_person_wedding_conflict_count bigint;
  v_person_avatar_conflict_count bigint;
  v_department_detail_conflict_count bigint;
  v_birth_date_was_present boolean;
  v_wedding_anniversary_was_present boolean;
  v_avatar_url_was_present boolean;
BEGIN
  SELECT count(*)
  INTO v_source_row_count
  FROM public.member_directory;

  SELECT count(*)
  INTO v_source_key_count
  FROM (
    SELECT md.person_id, md.department_id
    FROM public.member_directory AS md
    GROUP BY md.person_id, md.department_id
  ) AS keys;

  SELECT count(*)
  INTO v_duplicate_key_count
  FROM (
    SELECT md.person_id, md.department_id
    FROM public.member_directory AS md
    GROUP BY md.person_id, md.department_id
    HAVING count(*) > 1
  ) AS duplicate_keys;

  SELECT coalesce(sum(duplicate_rows.row_count - 1), 0)
  INTO v_duplicate_extra_row_count
  FROM (
    SELECT count(*) AS row_count
    FROM public.member_directory AS md
    GROUP BY md.person_id, md.department_id
    HAVING count(*) > 1
  ) AS duplicate_rows;

  SELECT count(*)
  INTO v_missing_person_count
  FROM public.member_directory AS md
  LEFT JOIN public.people AS person
    ON person.id = md.person_id
  WHERE md.person_id IS NULL
     OR person.id IS NULL;

  SELECT count(*)
  INTO v_invalid_department_count
  FROM public.member_directory AS md
  LEFT JOIN public.departments AS department
    ON department.id = md.department_id
  WHERE md.department_id IS NULL
     OR department.id IS NULL
     OR md.church_id IS DISTINCT FROM department.church_id;

  SELECT count(*)
  INTO v_person_birth_conflict_count
  FROM _person_department_details_person_source AS source
  LEFT JOIN public.people AS person
    ON person.id = source.person_id
  WHERE source.birth_date_value_count > 1
     OR (
       person.birth_date IS NOT NULL
       AND source.birth_date IS NOT NULL
       AND person.birth_date IS DISTINCT FROM source.birth_date
     );

  SELECT count(*)
  INTO v_person_wedding_conflict_count
  FROM _person_department_details_person_source AS source
  LEFT JOIN public.people AS person
    ON person.id = source.person_id
  WHERE source.wedding_anniversary_value_count > 1
     OR (
       person.wedding_anniversary IS NOT NULL
       AND source.wedding_anniversary IS NOT NULL
       AND person.wedding_anniversary IS DISTINCT FROM source.wedding_anniversary
     );

  SELECT count(*)
  INTO v_person_avatar_conflict_count
  FROM _person_department_details_person_source AS source
  LEFT JOIN public.people AS person
    ON person.id = source.person_id
  WHERE source.avatar_url_value_count > 1
     OR (
       person.avatar_url IS NOT NULL
       AND source.avatar_url IS NOT NULL
       AND person.avatar_url IS DISTINCT FROM source.avatar_url
     );

  SELECT count(*)
  INTO v_department_detail_conflict_count
  FROM _person_department_details_department_source AS source
  WHERE source.family_name_value_count > 1
     OR source.spouse_name_value_count > 1
     OR source.children_info_value_count > 1
     OR source.notes_value_count > 1;

  SELECT
    state.birth_date_was_present,
    state.wedding_anniversary_was_present,
    state.avatar_url_was_present
  INTO
    v_birth_date_was_present,
    v_wedding_anniversary_was_present,
    v_avatar_url_was_present
  FROM _person_department_details_column_state AS state;

  -- Only aggregate counts are included in the error and notice. Never expose
  -- names, phone numbers, URLs, or row IDs in migration output.
  IF v_missing_person_count > 0
     OR v_invalid_department_count > 0
     OR v_person_birth_conflict_count > 0
     OR v_person_wedding_conflict_count > 0
     OR v_person_avatar_conflict_count > 0
     OR v_department_detail_conflict_count > 0 THEN
    RAISE EXCEPTION USING
      ERRCODE = '23514',
      MESSAGE = format(
        'person detail migration aborted: rows=%s keys=%s duplicate_keys=%s duplicate_extra_rows=%s missing_people=%s invalid_departments=%s birth_conflicts=%s wedding_conflicts=%s avatar_conflicts=%s department_detail_conflicts=%s',
        v_source_row_count,
        v_source_key_count,
        v_duplicate_key_count,
        v_duplicate_extra_row_count,
        v_missing_person_count,
        v_invalid_department_count,
        v_person_birth_conflict_count,
        v_person_wedding_conflict_count,
        v_person_avatar_conflict_count,
        v_department_detail_conflict_count
      );
  END IF;

  INSERT INTO private.person_department_details_migration_meta (
    migration_key,
    source_row_count,
    source_key_count,
    duplicate_key_count,
    duplicate_extra_row_count,
    missing_person_count,
    invalid_department_count,
    person_birth_conflict_count,
    person_wedding_conflict_count,
    person_avatar_conflict_count,
    department_detail_conflict_count,
    people_birth_date_was_present,
    people_wedding_anniversary_was_present,
    people_avatar_url_was_present
  )
  VALUES (
    'groo.person_department_details.v1',
    v_source_row_count,
    v_source_key_count,
    v_duplicate_key_count,
    v_duplicate_extra_row_count,
    v_missing_person_count,
    v_invalid_department_count,
    v_person_birth_conflict_count,
    v_person_wedding_conflict_count,
    v_person_avatar_conflict_count,
    v_department_detail_conflict_count,
    v_birth_date_was_present,
    v_wedding_anniversary_was_present,
    v_avatar_url_was_present
  );

  RAISE NOTICE
    'person detail migration preflight passed: rows=% keys=% duplicate_keys=% duplicate_extra_rows=%',
    v_source_row_count,
    v_source_key_count,
    v_duplicate_key_count,
    v_duplicate_extra_row_count;
END
$validate$;

-- people owns person-wide basic facts. Existing non-NULL values were checked
-- above and are preserved; only an absent canonical value is filled.
UPDATE public.people AS person
SET
  birth_date = coalesce(person.birth_date, source.birth_date),
  wedding_anniversary = coalesce(
    person.wedding_anniversary,
    source.wedding_anniversary
  ),
  avatar_url = coalesce(person.avatar_url, source.avatar_url),
  updated_at = clock_timestamp()
FROM _person_department_details_person_source AS source
WHERE person.id = source.person_id
  AND (
    (person.birth_date IS NULL AND source.birth_date IS NOT NULL)
    OR (
      person.wedding_anniversary IS NULL
      AND source.wedding_anniversary IS NOT NULL
    )
    OR (person.avatar_url IS NULL AND source.avatar_url IS NOT NULL)
  );

CREATE TABLE public.person_department_details (
  person_id uuid NOT NULL,
  department_id uuid NOT NULL,
  family_name text,
  spouse_name text,
  children_info text,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT person_department_details_pkey
    PRIMARY KEY (person_id, department_id),
  CONSTRAINT person_department_details_person_id_fkey
    FOREIGN KEY (person_id)
    REFERENCES public.people(id)
    ON DELETE CASCADE,
  CONSTRAINT person_department_details_department_id_fkey
    FOREIGN KEY (department_id)
    REFERENCES public.departments(id)
    ON DELETE CASCADE
);

CREATE INDEX person_department_details_department_person_idx
  ON public.person_department_details (department_id, person_id);

COMMENT ON TABLE public.person_department_details IS
  '[사람·부서 상세] person과 부서의 조합별 가족·관리 메모. 교회는 department에서 도출하며 소속 기간·역할·이름·전화번호·계정은 저장하지 않는다.';
COMMENT ON COLUMN public.person_department_details.person_id IS
  'people.id 기준 사람 식별자.';
COMMENT ON COLUMN public.person_department_details.department_id IS
  'departments.id. 교회 범위는 부서의 church_id에서 도출한다.';
COMMENT ON COLUMN public.person_department_details.family_name IS
  '부서별 가족명 또는 관리용 가족 표기.';
COMMENT ON COLUMN public.person_department_details.spouse_name IS
  '부서별 배우자 표기.';
COMMENT ON COLUMN public.person_department_details.children_info IS
  '부서별 자녀 정보.';
COMMENT ON COLUMN public.person_department_details.notes IS
  '부서별 관리자 메모. 다른 부서·교회의 메모를 의미하지 않는다.';

INSERT INTO public.person_department_details (
  person_id,
  department_id,
  family_name,
  spouse_name,
  children_info,
  notes,
  created_at
)
SELECT
  source.person_id,
  source.department_id,
  source.family_name,
  source.spouse_name,
  source.children_info,
  source.notes,
  source.created_at
FROM _person_department_details_department_source AS source;

ALTER TABLE public.person_department_details ENABLE ROW LEVEL SECURITY;

-- Details are visible only to the person, a master, an approved administrator
-- of the department's church, or a currently active leader of that department.
-- There is intentionally no ordinary-member or same-church-wide branch.
CREATE POLICY person_department_details_read
  ON public.person_department_details
  FOR SELECT
  TO authenticated
  USING (
    public.check_is_master()
    OR EXISTS (
      SELECT 1
      FROM public.profiles AS viewer
      WHERE viewer.id = auth.uid()
        AND viewer.person_id = person_department_details.person_id
    )
    OR EXISTS (
      SELECT 1
      FROM public.departments AS department
      WHERE department.id = person_department_details.department_id
        AND public.is_admin_approved(department.church_id)
    )
    OR EXISTS (
      SELECT 1
      FROM public.profiles AS viewer
      JOIN public.memberships AS leader
        ON leader.person_id = viewer.person_id
      JOIN public.departments AS department
        ON department.id = person_department_details.department_id
       AND department.id = leader.department_id
       AND department.church_id = leader.church_id
      WHERE viewer.id = auth.uid()
        AND leader.role = 'leader'
        AND leader.status = 'active'
        AND leader.starts_at <= now()
        AND (leader.ends_at IS NULL OR leader.ends_at > now())
        AND department.is_active IS NOT FALSE
        AND (department.ended_at IS NULL OR department.ended_at > now())
    )
  );

-- Until the canonical write RPC owns these fields, clients must not write
-- either the new detail rows or the new person-wide columns directly.
REVOKE ALL
  ON TABLE public.person_department_details
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.person_department_details TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.person_department_details
  TO service_role;

CREATE TRIGGER account_erasure_write_guard
BEFORE INSERT OR UPDATE OR DELETE ON public.person_department_details
FOR EACH ROW EXECUTE FUNCTION private.guard_erasing_actor();
CREATE POLICY "Account erasure access guard" ON public.person_department_details
AS RESTRICTIVE FOR ALL TO authenticated
USING ((SELECT public.account_access_allowed()))
WITH CHECK ((SELECT public.account_access_allowed()));
COMMIT;
