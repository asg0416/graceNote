#!/usr/bin/env python3
"""스토어 심사관용 가상 테스트 교회·조·샘플 데이터·전용 계정을 멱등하게 생성한다.

기본 대상은 admin-web/.env.development.local 의 개발 Supabase 프로젝트다.
운영 DB에 실행하려면 명시적으로 --env-file 을 지정해야 한다.
비밀번호는 stdout에 출력하지 않고 .local-backups/store-review-credentials.json (chmod 600)에 저장한다.
"""
import argparse
import datetime
import json
import os
import pathlib
import secrets
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[1]
REVIEW_EMAIL = "reviewer@gracenote.io.kr"
CHURCH_NAME = "그루 테스트 교회"
DEPT_NAME = "청년부"
GROUP_NAME = "1조"
POLICY_VERSION = "2026-11-24"


def load_env(path: pathlib.Path) -> dict:
    env = {}
    for line in path.read_text().splitlines():
        if "=" in line and not line.strip().startswith("#"):
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env


class SupabaseAdmin:
    def __init__(self, url: str, service_key: str, anon_key: str):
        self.url = url.rstrip("/")
        self.service_key = service_key
        self.anon_key = anon_key

    def req(self, method: str, path: str, body=None, prefer: str = None, use_anon: bool = False):
        key = self.anon_key if use_anon else self.service_key
        headers = {
            "apikey": key,
            "Authorization": f"Bearer {key}",
            "Content-Type": "application/json",
        }
        if prefer:
            headers["Prefer"] = prefer
        data = json.dumps(body).encode("utf-8") if body is not None else None
        req = urllib.request.Request(f"{self.url}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=20) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw.strip() else None
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"HTTP {e.code} {method} {path}: {err_body}") from e

    def select(self, table: str, filters: dict):
        qs = urllib.parse.urlencode(filters)
        return self.req("GET", f"/rest/v1/{table}?{qs}")

    def insert(self, table: str, row: dict):
        res = self.req("POST", f"/rest/v1/{table}", body=row, prefer="return=representation")
        return res[0] if isinstance(res, list) and res else res

    def upsert(self, table: str, row: dict, on_conflict: str = None):
        path = f"/rest/v1/{table}"
        if on_conflict:
            path += f"?on_conflict={urllib.parse.quote(on_conflict)}"
        res = self.req(
            "POST",
            path,
            body=row,
            prefer="resolution=merge-duplicates,return=representation",
        )
        return res[0] if isinstance(res, list) and res else res

    def patch(self, table: str, filters: dict, row: dict):
        qs = urllib.parse.urlencode(filters)
        res = self.req("PATCH", f"/rest/v1/{table}?{qs}", body=row, prefer="return=representation")
        return res[0] if isinstance(res, list) and res else res


def ensure_auth_user(sb: SupabaseAdmin, email: str, password: str) -> str:
    # Check existing user
    users = sb.req("GET", f"/auth/v1/admin/users?page=1&per_page=1000")
    existing = None
    for u in users.get("users", []):
        if (u.get("email") or "").lower() == email.lower():
            existing = u
            break

    if existing:
        uid = existing["id"]
        sb.req(
            "PUT",
            f"/auth/v1/admin/users/{uid}",
            body={
                "password": password,
                "email_confirm": True,
                "user_metadata": {"full_name": "김그루"},
            },
        )
        return uid

    created = sb.req(
        "POST",
        "/auth/v1/admin/users",
        body={
            "email": email,
            "password": password,
            "email_confirm": True,
            "user_metadata": {"full_name": "김그루"},
        },
    )
    return created["id"]


def latest_sunday() -> str:
    today = datetime.date.today()
    days_since_sunday = (today.weekday() + 1) % 7
    sun = today - datetime.timedelta(days=days_since_sunday)
    return sun.isoformat()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--env-file",
        default=str(ROOT / "admin-web" / ".env.development.local"),
        help="Supabase URL 및 SERVICE_ROLE_KEY가 들어있는 env 파일",
    )
    args = parser.parse_args()

    env = load_env(pathlib.Path(args.env_file))
    url = env["NEXT_PUBLIC_SUPABASE_URL"]
    service_key = env["SUPABASE_SERVICE_ROLE_KEY"]
    anon_key = env["NEXT_PUBLIC_SUPABASE_ANON_KEY"]

    # Safety check: refuse accidental prod execution without explicit confirmation
    if "eejqiddsdovrabcsxznu" in url:
        raise SystemExit("Refusing to seed production DB automatically.")

    sb = SupabaseAdmin(url, service_key, anon_key)

    # Reuse existing password from local credentials file if present, else generate strong password
    cred_path = ROOT / ".local-backups" / "store-review-credentials.json"
    cred_path.parent.mkdir(parents=True, exist_ok=True)
    if cred_path.exists():
        saved = json.loads(cred_path.read_text())
        password = saved.get("password") or f"Groo!{secrets.token_hex(6)}9"
    else:
        password = f"Groo!{secrets.token_hex(6)}9"

    # 1. Auth user (email confirmed, no SMS needed)
    uid = ensure_auth_user(sb, REVIEW_EMAIL, password)

    # 2. Virtual Church
    churches = sb.select("churches", {"name": f"eq.{CHURCH_NAME}", "select": "id,name"})
    if churches:
        church_id = churches[0]["id"]
    else:
        church_id = sb.insert("churches", {"name": CHURCH_NAME, "address": "서울특별시 강남구 테스트로 1"})["id"]

    # 3. Department
    depts = sb.select("departments", {"church_id": f"eq.{church_id}", "name": f"eq.{DEPT_NAME}", "select": "id,name"})
    if depts:
        dept_id = depts[0]["id"]
    else:
        dept_id = sb.insert(
            "departments",
            {
                "church_id": church_id,
                "name": DEPT_NAME,
                "is_active": True,
                "profile_mode": "individual",
                "color_hex": "#1B6B5B",
            },
        )["id"]

    # 4. Group
    groups = sb.select("groups", {"department_id": f"eq.{dept_id}", "name": f"eq.{GROUP_NAME}", "select": "id,name"})
    if groups:
        group_id = groups[0]["id"]
    else:
        group_id = sb.insert(
            "groups",
            {
                "church_id": church_id,
                "department_id": dept_id,
                "name": GROUP_NAME,
                "description": "함께 기도하고 일상을 나누는 테스트 소그룹입니다.",
                "is_active": True,
                "color_hex": "#1B6B5B",
            },
        )["id"]

    # 5. People (3 virtual members)
    now_iso = datetime.datetime.now(datetime.timezone.utc).isoformat()
    sample_people = [
        ("김그루", "01000000001", "leader", uid),
        ("이은혜", "01000000002", "member", None),
        ("박소망", "01000000003", "member", None),
    ]
    people_map = {}
    for display_name, phone, role, profile_link in sample_people:
        found = sb.select(
            "people",
            {"church_id": f"eq.{church_id}", "display_name": f"eq.{display_name}", "select": "id,display_name"},
        )
        if found:
            pid = found[0]["id"]
        else:
            row = {
                "church_id": church_id,
                "display_name": display_name,
                "normalized_phone": phone,
            }
            pid = sb.insert("people", row)["id"]
        people_map[display_name] = (pid, phone, role)

    reviewer_person_id = people_map["김그루"][0]

    # 6. Profile (onboarding complete, linked to virtual church & person)
    sb.upsert(
        "profiles",
        {
            "id": uid,
            "full_name": "김그루",
            "email": REVIEW_EMAIL,
            "phone": "01000000001",
            "church_id": church_id,
            "department_id": dept_id,
            "person_id": reviewer_person_id,
            "role": "leader",
            "admin_status": "none",
            "is_master": False,
            "is_onboarding_complete": True,
        },
        on_conflict="id",
    )

    # Ensure primary_profile_id is linked after profile exists
    sb.patch("people", {"id": f"eq.{reviewer_person_id}"}, {"primary_profile_id": uid})

    # 7. Memberships
    membership_map = {}
    for display_name, (pid, _phone, role) in people_map.items():
        found = sb.select(
            "memberships",
            {
                "person_id": f"eq.{pid}",
                "group_id": f"eq.{group_id}",
                "status": "eq.active",
                "select": "id",
            },
        )
        if found:
            mid = found[0]["id"]
            sb.patch("memberships", {"id": f"eq.{mid}"}, {"starts_at": "2026-11-01T00:00:00+00:00"})
        else:
            mid = sb.insert(
                "memberships",
                {
                    "person_id": pid,
                    "church_id": church_id,
                    "department_id": dept_id,
                    "group_id": group_id,
                    "role": role,
                    "status": "active",
                    "starts_at": "2026-11-01T00:00:00+00:00",
                },
            )["id"]
        membership_map[display_name] = mid

    # 8. Ensure service_policy_versions has POLICY_VERSION & record user consent
    sb.patch("service_policy_versions", {"is_current": "eq.true"}, {"is_current": False})
    sb.upsert(
        "service_policy_versions",
        {
            "version": POLICY_VERSION,
            "is_current": True,
            "minimum_age": 14,
            "publication_ready": True,
        },
        on_conflict="version",
    )
    existing_consents = sb.select(
        "user_policy_consents",
        {"user_id": f"eq.{uid}", "policy_version": f"eq.{POLICY_VERSION}", "select": "id"},
    )
    if not existing_consents:
        sb.insert(
            "user_policy_consents",
            {
                "user_id": uid,
                "policy_version": POLICY_VERSION,
                "age_confirmed": True,
                "terms_accepted": True,
                "privacy_accepted": True,
                "sensitive_accepted": True,
                "ai_accepted": False,
                "recorded_at": now_iso,
            },
        )

    # 9. Active week + sample attendance + sample prayers
    week_date = latest_sunday()
    weeks = sb.select("weeks", {"church_id": f"eq.{church_id}", "week_date": f"eq.{week_date}", "select": "id"})
    if weeks:
        week_id = weeks[0]["id"]
    else:
        week_id = sb.insert("weeks", {"church_id": church_id, "week_date": week_date, "is_active": True})["id"]

    sample_prayers = {
        "김그루": "이번 한 주도 가족과 공동체가 평안하고 감사함으로 하루를 살아가게 해주세요.",
        "이은혜": "새로 시작한 업무에 지혜와 체력을 주시고, 주변 이웃에게 따뜻한 마음을 전할 수 있도록 기도합니다.",
        "박소망": "다가오는 연말 준비를 차분히 잘 마치고, 조원들과 기쁨으로 교제할 수 있게 해주세요.",
    }
    for display_name, prayer_text in sample_prayers.items():
        pid = people_map[display_name][0]
        mid = membership_map[display_name]

        att = sb.select("attendance", {"week_id": f"eq.{week_id}", "person_id": f"eq.{pid}", "select": "id"})
        if not att:
            sb.insert(
                "attendance",
                {
                    "week_id": week_id,
                    "group_id": group_id,
                    "person_id": pid,
                    "membership_id": mid,
                    "recorded_group_id": group_id,
                    "recorded_department_id": dept_id,
                    "status": "present",
                },
            )

        pr = sb.select("prayer_entries", {"week_id": f"eq.{week_id}", "person_id": f"eq.{pid}", "select": "id"})
        if not pr:
            sb.insert(
                "prayer_entries",
                {
                    "week_id": week_id,
                    "group_id": group_id,
                    "author_id": uid,
                    "person_id": pid,
                    "membership_id": mid,
                    "recorded_group_id": group_id,
                    "recorded_department_id": dept_id,
                    "content": prayer_text,
                    "status": "published",
                    "first_published_at": now_iso,
                },
            )

    # 10. Sample Notice
    notices = sb.select("notices", {"church_id": f"eq.{church_id}", "select": "id"})
    if not notices:
        sb.insert(
            "notices",
            {
                "church_id": church_id,
                "department_id": dept_id,
                "title": "그루 테스트 교회에 오신 것을 환영합니다",
                "content": "매주 소그룹 출석과 기도제목을 나누고 서로를 위해 함께 기도할 수 있습니다.",
                "category": "general",
                "is_global": False,
                "target_role": "all",
                "created_by": uid,
                "is_pinned": True,
            },
        )

    # 11. Sample Personal Devotion
    devotions = sb.select("personal_devotions", {"owner_profile_id": f"eq.{uid}", "select": "id"})
    if not devotions:
        sb.insert(
            "personal_devotions",
            {
                "owner_profile_id": uid,
                "person_id": reviewer_person_id,
                "kind": "prayer",
                "title": "감사 기도",
                "body": "오늘 하루도 은혜 가운데 지켜주심에 감사합니다.",
                "entry_date": datetime.date.today().isoformat(),
            },
        )

    # 12. Verify real email+password login works via Auth API
    login_res = sb.req(
        "POST",
        "/auth/v1/token?grant_type=password",
        body={"email": REVIEW_EMAIL, "password": password},
        use_anon=True,
    )
    if not login_res or not login_res.get("access_token"):
        raise RuntimeError("Login verification failed.")

    # Save credentials securely (never print password to stdout)
    cred_path.write_text(
        json.dumps(
            {
                "environment": url,
                "email": REVIEW_EMAIL,
                "password": password,
                "church": CHURCH_NAME,
                "department": DEPT_NAME,
                "group": GROUP_NAME,
                "person_name": "김그루",
                "policy_version": POLICY_VERSION,
                "user_id": uid,
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    os.chmod(cred_path, 0o600)

    print(
        json.dumps(
            {
                "ok": True,
                "supabase_url": url,
                "email": REVIEW_EMAIL,
                "church_id": church_id,
                "department_id": dept_id,
                "group_id": group_id,
                "week_date": week_date,
                "login_verified": True,
                "credentials_file": str(cred_path),
            },
            ensure_ascii=False,
            indent=2,
        )
    )


if __name__ == "__main__":
    main()
