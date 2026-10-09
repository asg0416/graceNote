BEGIN;
-- Component: person_department_details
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

-- Component: canonical_person_details_writer
-- DEV/isolated candidate: canonical person details writer.
--
-- Apply only after person_department_details.sql and the current canonical
-- person/affiliation writer. The candidate keeps that writer's latest
-- identity, scope, and projection behavior, then persists the canonical
-- person-wide fields and selected department details before the
-- member_directory projection. The whole RPC is atomic.
--
-- Nullable personal/detail parameters retain the existing edit contract:
-- passing NULL clears that field. Organization and identity parameters keep
-- their existing coalesce/validation behavior. No other department detail row
-- is touched because the canonical upsert key is (person_id, department_id).



DO $guard$
BEGIN
  IF to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details must be installed before the canonical details writer.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_details primary key is missing.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'birth_date'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'wedding_anniversary'
      AND data_type = 'date'
  ) OR NOT EXISTS (
    SELECT 1
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name = 'avatar_url'
      AND data_type = 'text'
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'people canonical basic columns are incomplete.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.upsert_member_person_membership(p_member_directory_id uuid DEFAULT NULL::uuid, p_church_id uuid DEFAULT NULL::uuid, p_department_id uuid DEFAULT NULL::uuid, p_full_name text DEFAULT NULL::text, p_phone text DEFAULT NULL::text, p_group_name text DEFAULT NULL::text, p_role_in_group text DEFAULT 'member'::text, p_family_name text DEFAULT NULL::text, p_spouse_name text DEFAULT NULL::text, p_children_info text DEFAULT NULL::text, p_birth_date date DEFAULT NULL::date, p_wedding_anniversary date DEFAULT NULL::date, p_notes text DEFAULT NULL::text, p_avatar_url text DEFAULT NULL::text, p_profile_id uuid DEFAULT NULL::uuid, p_person_id uuid DEFAULT NULL::uuid, p_is_active boolean DEFAULT true)
 RETURNS member_directory
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_member_directory_id uuid := p_member_directory_id;
  v_existing public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
  v_church_id uuid;
  v_department_id uuid;
  v_full_name text;
  v_phone text;
  v_group_name text;
  v_role_in_group text;
  v_profile_church_id uuid;
  v_person_id uuid;
  v_creation_group_id uuid;
  v_is_service boolean := coalesce(auth.role(), '') = 'service_role';
begin
  if not v_is_service and auth.uid() is null then
    raise exception using errcode = '42501', message = 'Authentication required.';
  end if;
  if v_member_directory_id is not null then
    select *
    into v_existing
    from public.member_directory
    where id = v_member_directory_id for update;

    if not found then
      raise exception 'Member directory row % does not exist.', v_member_directory_id;
    end if;
  end if;

  v_church_id := coalesce(p_church_id, v_existing.church_id);
  v_department_id := coalesce(p_department_id, v_existing.department_id);
  v_full_name := nullif(btrim(coalesce(p_full_name, v_existing.full_name)), '');
  v_phone := public.phase2_normalize_phone(coalesce(p_phone, v_existing.phone));
  v_group_name := nullif(btrim(coalesce(p_group_name, v_existing.group_name)), '');
  v_role_in_group := case
    when coalesce(p_role_in_group, v_existing.role_in_group, 'member') = 'leader' then 'leader'
    else 'member'
  end;

  if v_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if v_department_id is null then
    raise exception 'department_id is required.';
  end if;

  if v_full_name is null then
    raise exception 'full_name is required.';
  end if;

  if not exists (select 1 from public.departments where id = v_department_id and church_id = v_church_id) then
    raise exception using errcode = '23514', message = 'Department belongs to another church.';
  end if;

  if p_profile_id is not null then
    select church_id
    into v_profile_church_id
    from public.profiles
    where id = p_profile_id;

    if v_profile_church_id is null then
      raise exception 'Linked profile % does not exist.', p_profile_id;
    end if;

    if v_profile_church_id <> v_church_id then
      raise exception 'Linked profile belongs to another church.';
    end if;
  end if;

  if v_member_directory_id is null then
    select *
    into v_existing
    from public.member_directory
    where church_id = v_church_id
      and ((p_person_id is not null and person_id = p_person_id)
        or (p_profile_id is not null and profile_id = p_profile_id))
      and department_id = v_department_id
      and coalesce(nullif(btrim(group_name), ''), '') = coalesce(v_group_name, '')
    order by
      case when is_active is not false then 0 else 1 end,
      created_at desc nulls last
    limit 1;

    if found then
      v_member_directory_id := v_existing.id;
    end if;
  end if;

  -- Check both the source row (including duplicate matches) and the destination.
  if not v_is_service and (
    not coalesce(public.check_group_leader_permission(v_church_id, v_department_id, v_group_name), false)
    or (v_member_directory_id is not null and not coalesce(public.check_group_leader_permission(
      v_existing.church_id, v_existing.department_id, v_existing.group_name), false))
  ) then
    raise exception using errcode = '42501', message = 'Member is outside your management scope.';
  end if;
  if v_member_directory_id is not null and v_existing.church_id is distinct from v_church_id then
    raise exception using errcode = '23514', message = 'Church transfer requires a dedicated workflow.';
  end if;

  -- Source/destination scope is validated above; canonical identity is immutable.
  v_person_id := coalesce(p_person_id, v_existing.person_id,
    (select person_id from public.profiles where id = p_profile_id),
    p_profile_id, v_member_directory_id, gen_random_uuid());

  if v_member_directory_id is null then
    v_member_directory_id := gen_random_uuid();
    v_person_id := public.phase2_upsert_person(
      v_church_id, v_person_id, p_profile_id, NULL, v_full_name, v_phone
    );
    if v_person_id is null then
      raise exception 'Canonical person could not be resolved.';
    end if;

    update public.people
    set
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      avatar_url = p_avatar_url,
      updated_at = clock_timestamp()
    where id = v_person_id;
    if not found then
      raise exception 'Canonical person % does not exist.', v_person_id;
    end if;

    insert into public.person_department_details (
      person_id,
      department_id,
      family_name,
      spouse_name,
      children_info,
      notes
    )
    values (
      v_person_id,
      v_department_id,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_notes
    )
    on conflict (person_id, department_id) do update
    set
      family_name = excluded.family_name,
      spouse_name = excluded.spouse_name,
      children_info = excluded.children_info,
      notes = excluded.notes;
    select id into v_creation_group_id from public.groups
    where church_id=v_church_id and department_id=v_department_id and name=v_group_name
    limit 1;
    -- The compatibility foreign key is checked at commit, after the projection exists.
    insert into public.memberships(
      person_id,church_id,department_id,group_id,role,status,starts_at,ends_at,
      legacy_member_directory_id
    ) values (
      v_person_id,v_church_id,v_department_id,v_creation_group_id,v_role_in_group,
      case when coalesce(p_is_active,true) then 'active' else 'inactive' end,
      now(),case when coalesce(p_is_active,true) then NULL else now() end,
      v_member_directory_id
    );
    insert into public.member_directory (
      id,
      church_id,
      department_id,
      full_name,
      phone,
      group_name,
      role_in_group,
      family_name,
      spouse_name,
      children_info,
      birth_date,
      wedding_anniversary,
      notes,
      avatar_url,
      profile_id,
      person_id,
      is_linked,
      is_active,
      joined_at,
      left_at
    )
    values (
      v_member_directory_id,
      v_church_id,
      v_department_id,
      v_full_name,
      v_phone,
      v_group_name,
      v_role_in_group,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_birth_date,
      p_wedding_anniversary,
      p_notes,
      p_avatar_url,
      p_profile_id,
      v_person_id,
      p_profile_id is not null,
      coalesce(p_is_active, true),
      now(),
      case when coalesce(p_is_active, true) then null else now() end
    )
    returning * into v_saved;
  else
    -- Validate the original directory/person link and persist canonical identity
    -- before updating the legacy projection. Any later rejection rolls back both.
    v_person_id := public.phase2_upsert_person(
      v_church_id, v_person_id, p_profile_id, v_member_directory_id,
      v_full_name, v_phone
    );
    if v_person_id is null then
      raise exception 'Canonical person could not be resolved.';
    end if;

    update public.people
    set
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      avatar_url = p_avatar_url,
      updated_at = clock_timestamp()
    where id = v_person_id;
    if not found then
      raise exception 'Canonical person % does not exist.', v_person_id;
    end if;

    insert into public.person_department_details (
      person_id,
      department_id,
      family_name,
      spouse_name,
      children_info,
      notes
    )
    values (
      v_person_id,
      v_department_id,
      p_family_name,
      p_spouse_name,
      p_children_info,
      p_notes
    )
    on conflict (person_id, department_id) do update
    set
      family_name = excluded.family_name,
      spouse_name = excluded.spouse_name,
      children_info = excluded.children_info,
      notes = excluded.notes;
    update public.member_directory
    set
      church_id = v_church_id,
      department_id = v_department_id,
      full_name = v_full_name,
      phone = v_phone,
      group_name = v_group_name,
      role_in_group = v_role_in_group,
      family_name = p_family_name,
      spouse_name = p_spouse_name,
      children_info = p_children_info,
      birth_date = p_birth_date,
      wedding_anniversary = p_wedding_anniversary,
      notes = p_notes,
      avatar_url = p_avatar_url,
      profile_id = p_profile_id,
      person_id = v_person_id,
      is_linked = p_profile_id is not null,
      is_active = coalesce(p_is_active, true),
      left_at = case
        when coalesce(p_is_active, true) then null
        else coalesce(v_existing.left_at, now())
      end
    where id = v_member_directory_id
    returning * into v_saved;
  end if;

  return v_saved;
end;
$function$

;


-- Component: canonical_profile_person_basics
CREATE OR REPLACE FUNCTION public.sync_profile_to_member()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
    if pg_trigger_depth() > 1 then
        return NEW;
    end if;

    -- A church transfer clears legacy profile fields; it is not an edit to
    -- the person's church-independent anniversary or avatar.
    if NEW.person_id is not null
       and NEW.person_id is not distinct from OLD.person_id
       and NEW.church_id is not distinct from OLD.church_id then
      update public.people
      set avatar_url = NEW.avatar_url,
          wedding_anniversary = NEW.wedding_anniversary,
          updated_at = clock_timestamp()
      where id = NEW.person_id;
    end if;

    update public.member_directory
    set
        full_name = NEW.full_name,
        phone = NEW.phone,
        avatar_url = NEW.avatar_url,
        wedding_anniversary = NEW.wedding_anniversary
    where person_id = NEW.person_id
      and church_id = NEW.church_id
      and is_active IS NOT FALSE;

    return NEW;
end;
$function$;

-- Component: canonical_transfer_regrouping_person_details
-- DEV/isolated candidate: canonical person details for department transfer
-- acceptance and regrouping writes.
--
-- Destination departments own family/spouse/children/notes rows. Existing
-- destination details are preserved; a missing destination row starts empty.
-- Person-wide birth date, anniversary, avatar, and other canonical identity
-- values come from people. Source department details are never copied.
--
-- Only the two runtime writer families below are replaced. Existing transfer,
-- membership period, authorization, and prayer-scope behavior is retained.



set check_function_bodies = off;

DO $guard$
BEGIN
  IF to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'person_department_details must be installed first.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conrelid = 'public.person_department_details'::regclass
      AND conname = 'person_department_details_pkey'
      AND contype = 'p'
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'person_department_details primary key is missing.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM (VALUES
      ('birth_date', 'date'),
      ('wedding_anniversary', 'date'),
      ('avatar_url', 'text')
    ) AS required_column(column_name, expected_type)
    WHERE NOT EXISTS (
      SELECT 1
      FROM information_schema.columns AS column_info
      WHERE column_info.table_schema = 'public'
        AND column_info.table_name = 'people'
        AND column_info.column_name = required_column.column_name
        AND column_info.data_type = required_column.expected_type
    )
  ) THEN
    RAISE EXCEPTION USING ERRCODE = '55000',
      MESSAGE = 'people canonical basic columns are incomplete.';
  END IF;
END
$guard$;

CREATE OR REPLACE FUNCTION public.accept_department_transfer_members(p_transfer_id uuid, p_assignments jsonb, p_started_at timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS TABLE(person_id uuid, membership_id uuid, destination_department_id uuid, destination_group_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamptz := now();
  v_started_at timestamptz := coalesce(p_started_at, now());
  v_transfer public.department_transfers%rowtype;
  v_transfer_member public.department_transfer_members%rowtype;
  v_destination_department public.departments%rowtype;
  v_destination_group public.groups%rowtype;
  v_person public.people%rowtype;
  v_source_membership public.memberships%rowtype;
  v_destination_detail public.person_department_details%rowtype;
  v_directory_id uuid;
  v_membership_id uuid;
  v_full_name text;
  v_phone text;
  v_assignment record;
  v_assignment_count integer;
  v_pending_count integer;
  v_accepted_count integer;
begin
  if p_transfer_id is null then
    raise exception using errcode = '23514', message = 'Transfer ID is required.';
  end if;

  if p_assignments is null or jsonb_typeof(p_assignments) <> 'array' then
    raise exception using errcode = '23514', message = 'Transfer assignments must be a JSON array.';
  end if;

  select count(*)::integer
  into v_assignment_count
  from jsonb_array_elements(p_assignments);

  if v_assignment_count = 0 or v_assignment_count > 1000 then
    raise exception using errcode = '23514', message = 'One to one thousand transfer assignments are required.';
  end if;

  if exists (
    select 1
    from jsonb_array_elements(p_assignments) as element(value)
    where jsonb_typeof(element.value) <> 'object'
  ) then
    raise exception using errcode = '23514', message = 'Each transfer assignment must be an object.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where assignment.person_id is null
      or assignment.destination_department_id is null
  ) then
    raise exception using errcode = '23514', message = 'Person and destination department are required.';
  end if;

  if exists (
    select assignment.person_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    group by assignment.person_id
    having count(*) > 1
  ) then
    raise exception using errcode = '23505', message = 'Duplicate transfer assignment.';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(format('department-transfer:%s', p_transfer_id), 0)
  );

  select *
  into v_transfer
  from public.department_transfers t
  where t.id = p_transfer_id
  for update;

  if not found then
    raise exception using errcode = 'P0002', message = 'Transfer not found.';
  end if;

  if coalesce((select auth.jwt() ->> 'role'), '') <> 'service_role'
     and not (
       coalesce(public.check_is_master(), false)
       or coalesce(public.is_admin_approved(v_transfer.church_id), false)
     ) then
    raise exception using errcode = '42501', message = 'Approved church administrator required.';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    where not exists (
      select 1
      from public.department_transfer_members tm
      where tm.transfer_id = v_transfer.id
        and tm.person_id = assignment.person_id
    )
  ) then
    raise exception using errcode = '23514', message = 'Person is not in this graduation batch.';
  end if;

  -- Lock transfer-member rows in the same order for every caller. This makes
  -- concurrent partial acceptance calls wait instead of interleaving state.
  perform 1
  from public.department_transfer_members tm
  join jsonb_to_recordset(p_assignments) as assignment(
    person_id uuid,
    destination_department_id uuid,
    destination_group_id uuid
  ) on assignment.person_id = tm.person_id
  where tm.transfer_id = v_transfer.id
  order by tm.person_id
  for update;

  if exists (
    select 1
    from public.department_transfer_members tm
    join jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    ) on assignment.person_id = tm.person_id
    where tm.transfer_id = v_transfer.id
      and tm.status <> 'pending'
  ) then
    raise exception using errcode = '23505', message = 'Transfer member already accepted.';
  end if;

  -- Person locks and destination validation happen before each write. Any
  -- invalid assignment aborts the entire RPC, so a partial handoff cannot be
  -- committed accidentally.
  for v_assignment in
    select assignment.person_id,
           assignment.destination_department_id,
           assignment.destination_group_id
    from jsonb_to_recordset(p_assignments) as assignment(
      person_id uuid,
      destination_department_id uuid,
      destination_group_id uuid
    )
    order by assignment.person_id
  loop
    select *
    into v_transfer_member
    from public.department_transfer_members tm
    where tm.transfer_id = v_transfer.id
      and tm.person_id = v_assignment.person_id
    for update;

    if v_transfer_member.status <> 'pending' then
      raise exception using errcode = '23505', message = 'Transfer member already accepted.';
    end if;

    select *
    into v_person
    from public.people p
    where p.id = v_assignment.person_id
    for update;

    if not found then
      raise exception using errcode = '23503', message = 'Person not found.';
    end if;

    if v_assignment.destination_department_id = v_transfer.source_department_id then
      raise exception using errcode = '23514', message = 'Destination department must differ from source department.';
    end if;

    select *
    into v_destination_department
    from public.departments d
    where d.id = v_assignment.destination_department_id
      and d.church_id = v_transfer.church_id
      and d.is_active is not false
    for share;

    if not found then
      raise exception using errcode = '23514', message = 'Destination department is not active in this church.';
    end if;

    if v_assignment.destination_group_id is not null then
      select *
      into v_destination_group
      from public.groups g
      where g.id = v_assignment.destination_group_id
        and g.church_id = v_transfer.church_id
        and g.department_id = v_destination_department.id
        and g.is_active is not false
        and (g.ended_at is null or g.ended_at >= v_started_at)
      for share;

      if not found then
        raise exception using errcode = '23514', message = 'Destination group is not active in the destination department.';
      end if;
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id <> v_transfer.church_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'A different church period overlaps the destination period.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23514', message = 'Source department affiliation is still active.';
    end if;

    if exists (
      select 1
      from public.memberships m
      where m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_destination_department.id
        and m.group_id is not distinct from v_assignment.destination_group_id
        and m.status = 'active'
        and tstzrange(m.starts_at, coalesce(m.ends_at, 'infinity'::timestamptz), '[)')
          && tstzrange(v_started_at, 'infinity'::timestamptz, '[)')
    ) then
      raise exception using errcode = '23505', message = 'Person already has an active membership in this destination group.';
    end if;

    -- Resolve display fields from the canonical person. Source directory
    -- aliases are historical projections and must not become the new row's
    -- person-wide identity values.
    v_source_membership := null;
    if (v_transfer_member.metadata ->> 'source_membership_id') is not null then
      select m.*
      into v_source_membership
      from public.memberships m
      join public.person_department_lifecycle_events e
        on e.id = v_transfer_member.source_lifecycle_event_id
       and e.person_id = v_transfer_member.person_id
       and e.church_id = m.church_id
       and e.department_id = m.department_id
       and e.action = 'archive'
      where m.id = (v_transfer_member.metadata ->> 'source_membership_id')::uuid
        and m.person_id = v_person.id
        and m.church_id = v_transfer.church_id
        and m.department_id = v_transfer.source_department_id
        and m.archived_by_event_id = e.id
      limit 1;
    end if;

    v_full_name := coalesce(nullif(btrim(v_person.display_name), ''), '성도');
    v_phone := v_person.normalized_phone;

    -- Destination details belong to the destination department. Preserve an
    -- existing canonical row; a new department starts with an empty detail row.
    insert into public.person_department_details (
      person_id,
      department_id
    )
    values (
      v_person.id,
      v_destination_department.id
    )
    on conflict on constraint person_department_details_pkey do nothing;

    select pdd.*
    into v_destination_detail
    from public.person_department_details AS pdd
    where pdd.person_id = v_person.id
      and pdd.department_id = v_destination_department.id;

    -- A new directory projection keeps the existing admin roster usable while
    -- preserving the source department row. Private source notes and account
    -- links are deliberately not copied to the new projection.
    insert into public.member_directory (
      church_id,
      department_id,
      full_name,
      phone,
      group_name,
      role_in_group,
      family_name,
      spouse_name,
      children_info,
      birth_date,
      wedding_anniversary,
      notes,
      avatar_url,
      is_linked,
      profile_id,
      is_active,
      joined_at,
      person_id
    )
    values (
      v_transfer.church_id,
      v_destination_department.id,
      v_full_name,
      v_phone,
      case when v_assignment.destination_group_id is null then null else v_destination_group.name end,
      'member',
      v_destination_detail.family_name,
      v_destination_detail.spouse_name,
      v_destination_detail.children_info,
      v_person.birth_date,
      v_person.wedding_anniversary,
      v_destination_detail.notes,
      v_person.avatar_url,
      false,
      null,
      true,
      v_started_at,
      v_person.id
    )
    returning id into v_directory_id;

    -- Current deployments have the legacy-to-canonical trigger. Resolve that
    -- membership if it exists; the fallback keeps this candidate compatible
    -- with the later direct-canonical write switch.
    select m.id
    into v_membership_id
    from public.memberships m
    where m.person_id = v_person.id
      and m.church_id = v_transfer.church_id
      and m.department_id = v_destination_department.id
      and m.legacy_member_directory_id = v_directory_id
      and m.status = 'active'
    order by m.created_at desc, m.id
    limit 1
    for update;

    if v_membership_id is null then
      insert into public.memberships (
        person_id,
        church_id,
        department_id,
        group_id,
        role,
        status,
        starts_at,
        ends_at,
        legacy_member_directory_id
      )
      values (
        v_person.id,
        v_transfer.church_id,
        v_destination_department.id,
        v_assignment.destination_group_id,
        'member',
        'active',
        v_started_at,
        null,
        v_directory_id
      )
      returning id into v_membership_id;
    else
      update public.memberships m
      set department_id = v_destination_department.id,
          group_id = v_assignment.destination_group_id,
          role = 'member',
          status = 'active',
          starts_at = v_started_at,
          ends_at = null,
          updated_at = v_now
      where m.id = v_membership_id;
    end if;

    update public.department_transfer_members tm
    set status = 'accepted',
        destination_department_id = v_destination_department.id,
        destination_group_id = v_assignment.destination_group_id,
        destination_membership_id = v_membership_id,
        destination_member_directory_id = v_directory_id,
        accepted_by = auth.uid(),
        accepted_at = v_now,
        updated_at = v_now,
        metadata = coalesce(tm.metadata, '{}'::jsonb) || jsonb_build_object(
          'source', 'accept_department_transfer_members'
        )
    where tm.id = v_transfer_member.id;

    person_id := v_person.id;
    membership_id := v_membership_id;
    destination_department_id := v_destination_department.id;
    destination_group_id := v_assignment.destination_group_id;
    return next;
  end loop;

  select
    count(*) filter (where tm.status = 'pending')::integer,
    count(*) filter (where tm.status = 'accepted')::integer
  into v_pending_count, v_accepted_count
  from public.department_transfer_members tm
  where tm.transfer_id = v_transfer.id;

  update public.department_transfers t
  set status = case
        when v_pending_count = 0 then 'completed'
        when v_accepted_count = 0 then 'pending'
        else 'partial'
      end,
      handoff_by = auth.uid(),
      handoff_at = v_now,
      completed_by = case when v_pending_count = 0 then auth.uid() else null end,
      completed_at = case when v_pending_count = 0 then v_now else null end,
      updated_at = v_now
  where t.id = v_transfer.id;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_now timestamp with time zone := now();
  v_group jsonb;
  v_assignment jsonb;
  v_client_group_id text;
  v_group_id uuid;
  v_group_name text;
  v_group_color text;
  v_member_directory_id uuid;
  v_reusable_member_directory_id uuid;
  v_existing_member public.member_directory%rowtype;
  v_saved public.member_directory%rowtype;
  v_role_in_group text;
  v_person_id uuid;
  v_person public.people%rowtype;
  v_person_found boolean;
  v_department_detail public.person_department_details%rowtype;
  v_detail_found boolean;
  v_full_name text;
  v_phone text;
  v_birth_date date;
  v_wedding_anniversary date;
  v_avatar_url text;
  v_family_name text;
  v_spouse_name text;
  v_children_info text;
  v_notes text;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  create temporary table if not exists pg_temp.regrouping_group_map (
    client_group_id text primary key,
    group_id uuid not null,
    group_name text not null
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_assignment_map (
    client_member_id text,
    member_directory_id uuid,
    person_id uuid,
    group_id uuid,
    group_name text,
    full_name text,
    phone text
  ) on commit drop;

  truncate table pg_temp.regrouping_group_map;
  truncate table pg_temp.regrouping_assignment_map;

  for v_group in select * from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb))
  loop
    v_client_group_id := nullif(v_group->>'id', '');
    v_group_name := nullif(btrim(v_group->>'name'), '');
    v_group_color := nullif(v_group->>'color_hex', '');

    if v_group_name is null then
      continue;
    end if;

    if public.phase3_is_uuid(v_client_group_id) then
      update public.groups
      set name = v_group_name,
          color_hex = coalesce(v_group_color, color_hex),
          department_id = p_department_id,
          church_id = p_church_id,
          is_active = true,
          ended_at = null
      where id = v_client_group_id::uuid
        and church_id = p_church_id
      returning id into v_group_id;
    else
      v_group_id := null;
    end if;

    if v_group_id is null then
      insert into public.groups (
        church_id,
        department_id,
        name,
        color_hex,
        is_active,
        ended_at
      )
      values (
        p_church_id,
        p_department_id,
        v_group_name,
        coalesce(v_group_color, '#4f46e5'),
        true,
        null
      )
      on conflict (church_id, department_id, name) do update
      set color_hex = coalesce(excluded.color_hex, public.groups.color_hex),
          is_active = true,
          ended_at = null
      returning id into v_group_id;
    end if;

    insert into pg_temp.regrouping_group_map (client_group_id, group_id, group_name)
    values (coalesce(v_client_group_id, v_group_id::text), v_group_id, v_group_name)
    on conflict (client_group_id) do update
    set group_id = excluded.group_id,
        group_name = excluded.group_name;
  end loop;

  update public.groups g
  set is_active = false,
      ended_at = coalesce(g.ended_at, v_now)
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active = true
    and not exists (
      select 1
      from pg_temp.regrouping_group_map gm
      where gm.group_id = g.id
    );

  for v_assignment in select * from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb))
  loop
    v_client_group_id := nullif(v_assignment->>'group_id', '');
    v_group_id := null;
    v_group_name := null;

    if v_client_group_id is not null then
      select gm.group_id, gm.group_name
      into v_group_id, v_group_name
      from pg_temp.regrouping_group_map gm
      where gm.client_group_id = v_client_group_id
         or gm.group_id::text = v_client_group_id
      limit 1;
    end if;

    v_member_directory_id := null;
    if public.phase3_is_uuid(nullif(v_assignment->>'id', '')) then
      v_member_directory_id := (v_assignment->>'id')::uuid;
    end if;

    insert into pg_temp.regrouping_assignment_map (
      client_member_id,
      member_directory_id,
      person_id,
      group_id,
      group_name,
      full_name,
      phone
    )
    values (
      nullif(v_assignment->>'id', ''),
      v_member_directory_id,
      case when public.phase3_is_uuid(nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), ''))
        then nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), '')::uuid
        else null
      end,
      v_group_id,
      v_group_name,
      nullif(btrim(v_assignment->>'full_name'), ''),
      public.phase2_normalize_phone(v_assignment->>'phone')
    );
  end loop;

  if exists (
    select 1
    from pg_temp.regrouping_assignment_map a
    where a.group_id is not null
    group by a.group_id, coalesce(a.person_id::text, a.full_name || '|' || coalesce(a.phone, ''))
    having count(*) > 1
  ) then
    raise exception '같은 조에 같은 성도가 중복 편성되어 있습니다.';
  end if;

  update public.member_directory md
  set is_active = false,
      left_at = coalesce(md.left_at, v_now)
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active is not false
    and not exists (
      select 1
      from pg_temp.regrouping_assignment_map a
      where a.member_directory_id = md.id
    );

  for v_assignment in select * from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb))
  loop
    v_client_group_id := nullif(v_assignment->>'group_id', '');
    v_group_id := null;
    v_group_name := null;

    if v_client_group_id is not null then
      select gm.group_id, gm.group_name
      into v_group_id, v_group_name
      from pg_temp.regrouping_group_map gm
      where gm.client_group_id = v_client_group_id
         or gm.group_id::text = v_client_group_id
      limit 1;
    end if;

    v_member_directory_id := null;
    if public.phase3_is_uuid(nullif(v_assignment->>'id', '')) then
      v_member_directory_id := (v_assignment->>'id')::uuid;
    end if;

    v_reusable_member_directory_id := null;
    if v_member_directory_id is not null then
      select md.id
      into v_reusable_member_directory_id
      from public.member_directory md
      where md.church_id = p_church_id
        and md.department_id = p_department_id
        and md.id <> v_member_directory_id
        and md.full_name = nullif(btrim(v_assignment->>'full_name'), '')
        and coalesce(public.phase2_normalize_phone(md.phone), '') = coalesce(public.phase2_normalize_phone(v_assignment->>'phone'), '')
        and coalesce(nullif(btrim(md.group_name), ''), '') = coalesce(v_group_name, '')
      order by
        case when md.is_active is not false then 0 else 1 end,
        md.created_at desc nulls last
      limit 1;

      if v_reusable_member_directory_id is not null then
        update public.member_directory
        set is_active = false,
            left_at = coalesce(left_at, v_now)
        where id = v_member_directory_id;

        v_member_directory_id := v_reusable_member_directory_id;
      end if;
    end if;

    v_existing_member := null;
    if v_member_directory_id is not null then
      select *
      into v_existing_member
      from public.member_directory
      where id = v_member_directory_id;

      if found
        and v_existing_member.church_id = p_church_id
        and v_existing_member.department_id = p_department_id
      then
        v_role_in_group := coalesce(nullif(v_assignment->>'role_in_group', ''), 'member');

        v_person_id := v_existing_member.person_id;
        if v_person_id is null
           and public.phase3_is_uuid(nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), ''))
        then
          v_person_id := nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), '')::uuid;
        end if;

        -- A same-department reassignment keeps its canonical detail row. If
        -- legacy data has no row yet, create an empty destination detail.
        if v_person_id is not null then
          insert into public.person_department_details (
            person_id,
            department_id
          )
          values (
            v_person_id,
            p_department_id
          )
          on conflict on constraint person_department_details_pkey do nothing;
        end if;

        if v_existing_member.is_active is not false
        and coalesce(nullif(btrim(v_existing_member.group_name), ''), '') = coalesce(v_group_name, '')
        and coalesce(v_existing_member.role_in_group, 'member') = v_role_in_group
        then
          member_directory_id := v_existing_member.id;
          return next;
          continue;
        end if;

        update public.member_directory
        set department_id = p_department_id,
            group_name = v_group_name,
            role_in_group = v_role_in_group,
            is_active = true,
            left_at = null
        where id = v_existing_member.id
        returning * into v_saved;

        member_directory_id := v_saved.id;
        return next;
        continue;
      end if;
    end if;

    -- Resolve person-wide values from people and department detail values
    -- from the destination key. Assignment JSON may contain a source row's
    -- details, so it is never used as a fallback for those fields.
    v_person_id := null;
    v_person_found := false;
    v_detail_found := false;
    v_person := null;
    v_department_detail := null;
    v_full_name := nullif(btrim(v_assignment->>'full_name'), '');
    v_phone := public.phase2_normalize_phone(v_assignment->>'phone');
    v_birth_date := case
      when nullif(v_assignment->>'birth_date', '') is not null then (v_assignment->>'birth_date')::date
      else null
    end;
    v_wedding_anniversary := case
      when nullif(v_assignment->>'wedding_anniversary', '') is not null then (v_assignment->>'wedding_anniversary')::date
      else null
    end;
    v_avatar_url := nullif(v_assignment->>'avatar_url', '');
    v_family_name := null;
    v_spouse_name := null;
    v_children_info := null;
    v_notes := null;

    if v_existing_member.person_id is not null then
      v_person_id := v_existing_member.person_id;
    elsif public.phase3_is_uuid(nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), '')) then
      v_person_id := nullif(coalesce(v_assignment->>'phase2_person_id', v_assignment->>'person_id'), '')::uuid;
    end if;

    if v_person_id is not null then
      select *
      into v_person
      from public.people
      where id = v_person_id;
      v_person_found := found;

      if v_person_found then
        v_full_name := coalesce(nullif(btrim(v_person.display_name), ''), v_full_name);
        v_phone := coalesce(v_person.normalized_phone, v_phone);
        v_birth_date := v_person.birth_date;
        v_wedding_anniversary := v_person.wedding_anniversary;
        v_avatar_url := v_person.avatar_url;
      end if;

      select pdd.*
      into v_department_detail
      from public.person_department_details AS pdd
      where pdd.person_id = v_person_id
        and pdd.department_id = p_department_id;
      v_detail_found := found;

      if v_detail_found then
        v_family_name := v_department_detail.family_name;
        v_spouse_name := v_department_detail.spouse_name;
        v_children_info := v_department_detail.children_info;
        v_notes := v_department_detail.notes;
      end if;
    end if;

    v_saved := public.upsert_member_person_membership(
      v_member_directory_id,
      p_church_id,
      p_department_id,
      v_full_name,
      v_phone,
      v_group_name,
      coalesce(nullif(v_assignment->>'role_in_group', ''), 'member'),
      v_family_name,
      v_spouse_name,
      v_children_info,
      v_birth_date,
      v_wedding_anniversary,
      v_notes,
      v_avatar_url,
      case when public.phase3_is_uuid(nullif(v_assignment->>'profile_id', '')) then (v_assignment->>'profile_id')::uuid else null end,
      v_person_id,
      true
    );

    member_directory_id := v_saved.id;
    return next;
  end loop;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.save_regrouping_memberships_unchecked(p_church_id uuid, p_department_id uuid, p_groups jsonb, p_assignments jsonb, p_effective_week_date date)
 RETURNS TABLE(member_directory_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_called_at timestamp with time zone := now();
  v_effective_start date := coalesce(p_effective_week_date, current_date);
  v_effective_end timestamp with time zone := (coalesce(p_effective_week_date, current_date)::timestamp - interval '1 second');
  v_current_week date := public.phase3_week_start(current_date);
  v_clamp_starts_to_effective_week boolean := false;
  v_active_groups jsonb;
begin
  if p_church_id is null then
    raise exception 'church_id is required.';
  end if;

  if p_department_id is null then
    raise exception 'department_id is required.';
  end if;

  create temporary table if not exists pg_temp.regrouping_effective_saved (
    member_directory_id uuid primary key
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_groups (
    client_group_id text,
    group_id uuid,
    group_name text,
    plan_status text,
    starts_week_date date,
    ends_week_date date
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_assignments (
    client_member_id text,
    member_directory_id uuid,
    source_membership_id uuid,
    person_id uuid,
    group_id uuid,
    group_name text,
    full_name text,
    phone text,
    starts_week_date date,
    ends_week_date date
  ) on commit drop;

  create temporary table if not exists pg_temp.regrouping_effective_membership_targets (
    membership_id uuid primary key
  ) on commit drop;

  truncate table pg_temp.regrouping_effective_saved;
  truncate table pg_temp.regrouping_effective_groups;
  truncate table pg_temp.regrouping_effective_assignments;
  truncate table pg_temp.regrouping_effective_membership_targets;

  select exists (
    select 1
    from public.regrouping_seasons s
    where s.church_id = p_church_id
      and s.department_id = p_department_id
      and s.status = 'applied'
      and s.effective_week_date <= v_current_week
      and (s.end_week_date is null or s.end_week_date >= v_current_week)
  )
  into v_clamp_starts_to_effective_week;

  if v_clamp_starts_to_effective_week
     and v_effective_start > v_current_week then
    v_effective_start := v_current_week;
    v_effective_end := v_current_week::timestamp - interval '1 second';
  end if;

  select coalesce(jsonb_agg(group_row.value), '[]'::jsonb)
  into v_active_groups
  from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as group_row(value)
  where coalesce(nullif(group_row.value->>'plan_status', ''), 'active') <> 'ended';

  insert into pg_temp.regrouping_effective_saved (member_directory_id)
  select s.member_directory_id
  from public.save_regrouping_memberships(
    p_church_id,
    p_department_id,
    v_active_groups,
    p_assignments
  ) s
  where s.member_directory_id is not null
  on conflict do nothing;

  insert into pg_temp.regrouping_effective_groups (
    client_group_id,
    group_id,
    group_name,
    plan_status,
    starts_week_date,
    ends_week_date
  )
  select
    nullif(g.value->>'id', ''),
    resolved.id,
    nullif(btrim(g.value->>'name'), ''),
    coalesce(nullif(g.value->>'plan_status', ''), 'active'),
    coalesce(
      case
        when nullif(g.value->>'starts_week_date', '') is not null
          then (g.value->>'starts_week_date')::date
        else null
      end,
      v_effective_start
    ),
    case
      when nullif(g.value->>'ends_week_date', '') is not null
        then (g.value->>'ends_week_date')::date
      else null
    end
  from jsonb_array_elements(coalesce(p_groups, '[]'::jsonb)) as g(value)
  left join public.groups resolved
    on resolved.church_id = p_church_id
   and resolved.department_id = p_department_id
   and (
     (
       public.phase3_is_uuid(nullif(g.value->>'id', ''))
       and resolved.id = nullif(g.value->>'id', '')::uuid
     )
     or (
       resolved.name = nullif(btrim(g.value->>'name'), '')
     )
   )
  where nullif(btrim(g.value->>'name'), '') is not null;

  if v_clamp_starts_to_effective_week then
    update pg_temp.regrouping_effective_groups
    set starts_week_date = least(starts_week_date, v_effective_start)
    where starts_week_date is not null
      and starts_week_date > v_effective_start;
  end if;

  insert into pg_temp.regrouping_effective_assignments (
    client_member_id,
    member_directory_id,
    source_membership_id,
    person_id,
    group_id,
    group_name,
    full_name,
    phone,
    starts_week_date,
    ends_week_date
  )
  select
    nullif(a.value->>'id', ''),
    case
      when public.phase3_is_uuid(nullif(a.value->>'id', ''))
        then nullif(a.value->>'id', '')::uuid
      else null
    end,
    case
      when public.phase3_is_uuid(nullif(a.value->>'source_membership_id', ''))
        then nullif(a.value->>'source_membership_id', '')::uuid
      else null
    end,
    case
      when public.phase3_is_uuid(nullif(coalesce(a.value->>'phase2_person_id', a.value->>'person_id'), ''))
        then nullif(coalesce(a.value->>'phase2_person_id', a.value->>'person_id'), '')::uuid
      else null
    end,
    eg.group_id,
    eg.group_name,
    nullif(btrim(a.value->>'full_name'), ''),
    public.phase2_normalize_phone(a.value->>'phone'),
    greatest(
      coalesce(
        eg.starts_week_date,
        v_effective_start
      ),
      coalesce(
        case
          when nullif(a.value->>'starts_week_date', '') is not null
            then (a.value->>'starts_week_date')::date
          else null
        end,
        v_effective_start
      )
    ),
    case
      when eg.ends_week_date is not null then least(
        coalesce(
          case
            when nullif(a.value->>'ends_week_date', '') is not null
              then (a.value->>'ends_week_date')::date
            else null
          end,
          eg.ends_week_date
        ),
        eg.ends_week_date
      )
      when nullif(a.value->>'ends_week_date', '') is not null
        then (a.value->>'ends_week_date')::date
      else null
    end
  from jsonb_array_elements(coalesce(p_assignments, '[]'::jsonb)) as a(value)
  left join pg_temp.regrouping_effective_groups eg
    on eg.client_group_id = nullif(a.value->>'group_id', '')
    or eg.group_id::text = nullif(a.value->>'group_id', '');

  if v_clamp_starts_to_effective_week then
    update pg_temp.regrouping_effective_assignments
    set starts_week_date = least(starts_week_date, v_effective_start)
    where starts_week_date is not null
      and starts_week_date > v_effective_start;
  end if;

  update pg_temp.regrouping_effective_assignments
  set starts_week_date = ends_week_date
  where ends_week_date is not null
    and starts_week_date > ends_week_date;

  -- Keep membership periods inside their group activity window. A group has a
  -- single active window within a season; person/group rows should not display
  -- outside that window even if older legacy aliases contain wider dates.
  update pg_temp.regrouping_effective_assignments ea
  set starts_week_date = greatest(ea.starts_week_date, eg.starts_week_date),
      ends_week_date = case
        when eg.ends_week_date is null then ea.ends_week_date
        else least(coalesce(ea.ends_week_date, eg.ends_week_date), eg.ends_week_date)
      end
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = ea.group_id
    and eg.starts_week_date is not null;

  -- Newly created or previously period-less groups should inherit the period
  -- selected in the current-season editor. Existing older groups keep their
  -- earlier active_from so past history is not moved forward accidentally.
  update public.groups g
  set active_from = case
        when g.active_from is null then eg.starts_week_date
        when g.created_at >= v_called_at - interval '5 seconds' then eg.starts_week_date
        when public.phase3_week_start(g.active_from) > eg.starts_week_date then eg.starts_week_date
        else g.active_from
      end
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = g.id
    and g.church_id = p_church_id
    and g.department_id = p_department_id
    and eg.plan_status <> 'ended'
    and eg.starts_week_date is not null;

  update public.groups g
  set is_active = false,
      ended_at = eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
  from pg_temp.regrouping_effective_groups eg
  where eg.group_id = g.id
    and g.church_id = p_church_id
    and g.department_id = p_department_id
    and eg.plan_status = 'ended'
    and eg.ends_week_date is not null;

  -- The 4-arg compatibility RPC soft-ends removed groups at save time. Move
  -- only those just-ended rows to the selected effective boundary.
  update public.groups g
  set ended_at = v_effective_end
  where g.church_id = p_church_id
    and g.department_id = p_department_id
    and g.is_active = false
    and g.ended_at >= v_called_at - interval '5 seconds'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_groups eg
      where eg.group_id = g.id
    );

  update public.member_directory md
  set left_at = v_effective_end
  where md.church_id = p_church_id
    and md.department_id = p_department_id
    and md.is_active = false
    and md.left_at >= v_called_at - interval '5 seconds'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_saved saved
      where saved.member_directory_id = md.id
    );

  update public.memberships m
  set ends_at = greatest(v_effective_end, coalesce(m.starts_at, v_effective_end)),
      updated_at = now()
  where m.department_id = p_department_id
    and m.status = 'ended'
    and m.ends_at >= v_called_at - interval '5 seconds';

  -- Multiple legacy alias rows can point to the same person/group. Only one
  -- membership row may be active for a person/group pair, so choose a single
  -- target row per submitted assignment before applying period/status updates.
  insert into pg_temp.regrouping_effective_membership_targets (membership_id)
  select ranked.membership_id
  from (
    select
      m.id as membership_id,
      row_number() over (
        partition by m.person_id, m.group_id
        order by
          case when m.status = 'active' then 0 else 1 end,
          case when ea.member_directory_id is not null and m.legacy_member_directory_id = ea.member_directory_id then 0 else 1 end,
          m.updated_at desc nulls last,
          m.starts_at desc nulls last,
          m.id
      ) as rn
    from public.memberships m
    join pg_temp.regrouping_effective_assignments ea
      on ea.person_id is not null
     and ea.person_id = m.person_id
     and (
       (ea.group_id is null and m.group_id is null)
       or ea.group_id = m.group_id
     )
    where m.church_id = p_church_id
      and m.department_id = p_department_id
  ) ranked
  where ranked.rn = 1
  on conflict do nothing;

  update public.memberships m
  set starts_at = case
        when ea.starts_week_date is not null
          then ea.starts_week_date::timestamp with time zone
        else m.starts_at
      end,
      ends_at = case
        when ea.ends_week_date is not null
             and ea.ends_week_date < coalesce(ea.starts_week_date, v_effective_start)
          then m.ends_at
        when ea.ends_week_date is not null
          then (ea.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second')
        else m.ends_at
      end,
      status = case
        when ea.ends_week_date is not null
             and (ea.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second') < now()
          then 'ended'
        else 'active'
      end,
      updated_at = now()
  from pg_temp.regrouping_effective_saved saved
  join public.member_directory md
    on md.id = saved.member_directory_id
  join pg_temp.regrouping_effective_assignments ea
    on true
  where saved.member_directory_id = m.legacy_member_directory_id
    and m.department_id = p_department_id
    and m.church_id = p_church_id
    and exists (
      select 1
      from pg_temp.regrouping_effective_membership_targets target
      where target.membership_id = m.id
    )
    and (
      ea.member_directory_id = md.id
      or (
        ea.person_id is not null
        and ea.person_id = m.person_id
        and (
          (ea.group_id is null and m.group_id is null)
          or ea.group_id = m.group_id
        )
      )
      or (
        ea.full_name = md.full_name
        and coalesce(ea.phone, '') = coalesce(public.phase2_normalize_phone(md.phone), '')
        and coalesce(ea.group_name, '') = coalesce(nullif(btrim(md.group_name), ''), '')
      )
    );

  -- If an assignment moved from one source membership/group into another group,
  -- close the source membership at the week before the new assignment starts.
  update public.memberships source_membership
  set status = 'ended',
      ends_at = least(
        coalesce(source_membership.ends_at, '9999-12-31'::timestamp with time zone),
        ea.starts_week_date::timestamp with time zone - interval '1 second'
      ),
      updated_at = now()
  from pg_temp.regrouping_effective_assignments ea
  where source_membership.id = ea.source_membership_id
    and ea.starts_week_date is not null
    and source_membership.church_id = p_church_id
    and source_membership.department_id = p_department_id
    and source_membership.person_id = ea.person_id
    and (
      (source_membership.group_id is null and ea.group_id is not null)
      or (source_membership.group_id is not null and ea.group_id is null)
      or source_membership.group_id is distinct from ea.group_id
    )
    and not exists (
      select 1
      from pg_temp.regrouping_effective_assignments kept
      where kept.person_id = source_membership.person_id
        and (
          (kept.group_id is null and source_membership.group_id is null)
          or kept.group_id = source_membership.group_id
        )
    )
    and source_membership.starts_at <= ea.starts_week_date::timestamp with time zone - interval '1 second';

  -- End memberships that belong to groups explicitly ended in the current
  -- season at the group's selected final active week. Every person/group row
  -- for that group is clamped into the group's season window so legacy alias
  -- rows cannot display outside the corrected group period.
  update public.memberships m
  set status = 'ended',
      starts_at = greatest(
        eg.starts_week_date::timestamp with time zone,
        least(
          coalesce(m.starts_at, eg.starts_week_date::timestamp with time zone),
          eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        )
      ),
      ends_at = greatest(
        eg.starts_week_date::timestamp with time zone,
        least(
          coalesce(m.ends_at, eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'),
          eg.ends_week_date::timestamp with time zone + interval '7 days' - interval '1 second'
        )
      ),
      updated_at = now()
  from pg_temp.regrouping_effective_groups eg
  where eg.plan_status = 'ended'
    and eg.group_id = m.group_id
    and eg.ends_week_date is not null
    and eg.starts_week_date is not null
    and m.church_id = p_church_id
    and m.department_id = p_department_id;

  -- After the season editor saves the full current board, any still-active
  -- membership row that is not represented by the submitted person/group
  -- assignment set is stale. This preserves legitimate multi-group membership
  -- rows because each active group row is present in p_assignments, while
  -- allowing an explicit unassigned row to end all old group memberships.
  update public.memberships m
  set status = 'ended',
      ends_at = greatest(
        coalesce(m.starts_at, v_effective_end),
        least(
          coalesce(m.ends_at, '9999-12-31'::timestamp with time zone),
          v_effective_end
        )
      ),
      updated_at = now()
  where m.church_id = p_church_id
    and m.department_id = p_department_id
    and m.status = 'active'
    and not exists (
      select 1
      from pg_temp.regrouping_effective_assignments ea
      where ea.person_id is not null
        and ea.person_id = m.person_id
        and (
          (ea.group_id is null and m.group_id is null)
          or ea.group_id = m.group_id
        )
    );
  -- Intentionally keep member_directory rows active.\n  -- Group assignment end dates are membership history, not department deactivation.
  return query
  select saved.member_directory_id
  from pg_temp.regrouping_effective_saved saved;
end;
$function$
;


-- Component: person_department_directory_read
-- Candidate only: canonical read contract for the retiring member_directory table.
--
-- This candidate deliberately creates a new view and RPC. It never replaces,
-- renames, or mutates public.member_directory. Apply only after
-- person_department_details.sql and the final canonical RLS policies are in
-- place. No caller may treat legacy_member_directory_id as membership_id.

DO $guard$
BEGIN
  IF to_regclass('public.people') IS NULL
     OR to_regclass('public.memberships') IS NULL
     OR to_regclass('public.departments') IS NULL
     OR to_regclass('public.groups') IS NULL
     OR to_regclass('public.person_department_details') IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical person, membership, organization, or department detail tables are missing; apply their candidates first.';
  END IF;

  IF (
    SELECT count(*)
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'people'
      AND column_name IN ('birth_date', 'wedding_anniversary', 'avatar_url')
  ) <> 3 THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'Canonical people profile columns are missing; apply the person detail candidate first.';
  END IF;

  IF to_regclass('public.person_department_directory_read') IS NOT NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '55000',
      MESSAGE = 'person_department_directory_read already exists; inspect the existing read contract before rerunning this candidate.';
  END IF;
END;
$guard$;

-- The view is intentionally not named member_directory. A joined view with
-- security_invoker keeps the caller's RLS context on every canonical source.
CREATE VIEW public.person_department_directory_read
WITH (security_invoker = true)
AS
WITH canonical AS (
  SELECT
    m.id AS membership_id,
    m.legacy_member_directory_id,
    m.person_id,
    m.church_id,
    m.department_id,
    m.group_id,
    d.name AS department_name,
    g.name AS group_name,
    p.primary_profile_id AS profile_id,
    p.display_name,
    p.normalized_phone,
    p.birth_date,
    p.wedding_anniversary,
    p.avatar_url,
    m.role,
    m.status,
    m.starts_at,
    m.ends_at,
    m.created_at,
    m.updated_at,
    pd.created_at AS detail_created_at,
    pd.family_name,
    pd.spouse_name,
    pd.children_info,
    pd.notes,
    d.is_active AS department_is_active,
    d.ended_at AS department_ended_at,
    g.is_active AS group_is_active,
    g.active_from AS group_active_from,
    g.ended_at AS group_ended_at
  FROM public.memberships AS m
  JOIN public.people AS p
    ON p.id = m.person_id
  LEFT JOIN public.departments AS d
    ON d.id = m.department_id
   AND d.church_id = m.church_id
  LEFT JOIN public.groups AS g
    ON g.id = m.group_id
   AND g.church_id = m.church_id
   AND g.department_id IS NOT DISTINCT FROM m.department_id
  LEFT JOIN public.person_department_details AS pd
    ON pd.person_id = m.person_id
   AND pd.department_id = m.department_id
), classified AS (
  SELECT
    canonical.*,
    CASE
      WHEN canonical.status = 'ended' THEN 'ended'
      WHEN canonical.status = 'inactive'
       AND canonical.ends_at IS NOT NULL
       AND canonical.ends_at <= now() THEN 'ended'
      WHEN canonical.status <> 'active' THEN 'dormant'
      WHEN canonical.ends_at IS NOT NULL
       AND canonical.ends_at <= now() THEN 'ended'
      WHEN canonical.starts_at > now() THEN 'scheduled'
      WHEN canonical.department_id IS NOT NULL
       AND canonical.department_name IS NULL THEN 'dormant'
      WHEN canonical.department_is_active IS FALSE
        OR (canonical.department_ended_at IS NOT NULL
            AND canonical.department_ended_at <= now()) THEN 'dormant'
      WHEN canonical.group_id IS NOT NULL
       AND (
         canonical.group_name IS NULL
         OR canonical.group_is_active IS FALSE
         OR (canonical.group_active_from IS NOT NULL
             AND canonical.group_active_from >
               (now() AT TIME ZONE 'Asia/Seoul')::date)
         OR (canonical.group_ended_at IS NOT NULL
             AND canonical.group_ended_at <= now())
       ) THEN 'dormant'
      ELSE 'current'
    END::text AS membership_state
  FROM canonical
)
SELECT
  classified.membership_id,
  classified.legacy_member_directory_id,
  classified.person_id,
  classified.church_id,
  classified.department_id,
  classified.department_name,
  classified.group_id,
  classified.group_name,
  classified.profile_id,
  classified.display_name,
  classified.display_name AS full_name,
  classified.normalized_phone AS phone,
  classified.normalized_phone,
  classified.role,
  classified.role AS role_in_group,
  classified.status,
  classified.membership_state,
  classified.membership_state = 'current' AS is_current,
  classified.membership_state = 'dormant' AS is_dormant,
  classified.membership_state = 'ended' AS is_ended,
  classified.membership_state = 'scheduled' AS is_scheduled,
  (
    classified.status = 'active'
    AND classified.starts_at <= now()
    AND (classified.ends_at IS NULL OR classified.ends_at > now())
  ) AS is_active,
  classified.starts_at,
  classified.ends_at,
  classified.starts_at AS joined_at,
  classified.ends_at AS left_at,
  classified.created_at,
  classified.updated_at,
  classified.detail_created_at,
  classified.family_name,
  classified.spouse_name,
  classified.children_info,
  classified.notes,
  classified.birth_date,
  classified.wedding_anniversary,
  classified.avatar_url,
  classified.profile_id IS NOT NULL AS is_linked
FROM classified;

COMMENT ON VIEW public.person_department_directory_read IS
  'Canonical read-only directory projection. One row per memberships row; membership_id is canonical and legacy_member_directory_id is an opaque compatibility reference. security_invoker preserves source-table RLS.';
COMMENT ON COLUMN public.person_department_directory_read.membership_id IS
  'Canonical memberships.id. Use this for canonical record scope and writes; it is never a member_directory.id.';
COMMENT ON COLUMN public.person_department_directory_read.legacy_member_directory_id IS
  'Nullable historical member_directory.id reference only. Never use it as membership_id or derive a person from its name.';
COMMENT ON COLUMN public.person_department_directory_read.membership_state IS
  'current, dormant, ended, or scheduled. Classification keeps every membership period and does not deduplicate a person across groups.';
COMMENT ON COLUMN public.person_department_directory_read.is_active IS
  'Canonical membership status/period flag. A membership can be active while dormant because its department or group is inactive.';

REVOKE ALL ON TABLE public.person_department_directory_read
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.person_department_directory_read
  TO authenticated, service_role;

-- Explicit RPC boundary for clients. The required church argument narrows the
-- request; security_invoker on the view and SECURITY INVOKER here retain the
-- underlying RLS authority and do not grant cross-church access.
CREATE FUNCTION public.get_person_department_directory(
  p_church_id uuid,
  p_department_id uuid DEFAULT NULL,
  p_group_id uuid DEFAULT NULL,
  p_person_id uuid DEFAULT NULL,
  p_state text DEFAULT NULL,
  p_include_ended boolean DEFAULT true
)
RETURNS TABLE (
  membership_id uuid,
  legacy_member_directory_id uuid,
  person_id uuid,
  church_id uuid,
  department_id uuid,
  department_name text,
  group_id uuid,
  group_name text,
  profile_id uuid,
  display_name text,
  full_name text,
  phone text,
  normalized_phone text,
  role text,
  role_in_group text,
  status text,
  membership_state text,
  is_current boolean,
  is_dormant boolean,
  is_ended boolean,
  is_scheduled boolean,
  is_active boolean,
  starts_at timestamptz,
  ends_at timestamptz,
  joined_at timestamptz,
  left_at timestamptz,
  created_at timestamptz,
  updated_at timestamptz,
  detail_created_at timestamptz,
  family_name text,
  spouse_name text,
  children_info text,
  notes text,
  birth_date date,
  wedding_anniversary date,
  avatar_url text,
  is_linked boolean
)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $function$
  SELECT
    v.membership_id,
    v.legacy_member_directory_id,
    v.person_id,
    v.church_id,
    v.department_id,
    v.department_name,
    v.group_id,
    v.group_name,
    v.profile_id,
    v.display_name,
    v.full_name,
    v.phone,
    v.normalized_phone,
    v.role,
    v.role_in_group,
    v.status,
    v.membership_state,
    v.is_current,
    v.is_dormant,
    v.is_ended,
    v.is_scheduled,
    v.is_active,
    v.starts_at,
    v.ends_at,
    v.joined_at,
    v.left_at,
    v.created_at,
    v.updated_at,
    v.detail_created_at,
    v.family_name,
    v.spouse_name,
    v.children_info,
    v.notes,
    v.birth_date,
    v.wedding_anniversary,
    v.avatar_url,
    v.is_linked
  FROM public.person_department_directory_read AS v
  WHERE v.church_id = p_church_id
    AND (p_department_id IS NULL OR v.department_id = p_department_id)
    AND (p_group_id IS NULL OR v.group_id = p_group_id)
    AND (p_person_id IS NULL OR v.person_id = p_person_id)
    AND (p_state IS NULL OR v.membership_state = p_state)
    AND (p_include_ended OR v.membership_state <> 'ended')
  ORDER BY
    v.display_name,
    v.department_name NULLS LAST,
    v.group_name NULLS LAST,
    v.starts_at DESC,
    v.membership_id;
$function$;

REVOKE ALL ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) TO authenticated, service_role;

COMMENT ON FUNCTION public.get_person_department_directory(
  uuid, uuid, uuid, uuid, text, boolean
) IS
  'Explicit canonical directory read. Requires church scope, keeps one row per membership period, and never aliases a legacy member_directory ID as membership_id.';

COMMIT;
