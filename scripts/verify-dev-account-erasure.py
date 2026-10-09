#!/usr/bin/env python3
"""Run the approved synthetic-account account-erasure E2E check against DEV.

This script is intentionally separate from the historical 2026-09-08 smoke
script. It creates only synthetic DEV accounts, keeps credentials in memory,
and writes state/evidence without identifiers, tokens, or response bodies.
"""

from __future__ import annotations

import base64
from dataclasses import dataclass
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import secrets
import sys
import time
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import HTTPRedirectHandler, Request, build_opener, urlopen
import uuid


ROOT = Path(__file__).resolve().parents[1]
DEV_REF = "eftdfxmdiefdduksdpwg"
DEV_URL = f"https://{DEV_REF}.supabase.co"
KEYS_PATH = ROOT / ".local-backups/2026-09-07/dev-api-keys.json"
STATE_DIR = ROOT / ".local-backups/2026-09-07/account-erasure-verification"
EVIDENCE_DIR = ROOT / "docs/release/evidence"
PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
)
UUID_RE = r"^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$"
CACHE_STATES = {
    "no_owned_media",
    "private_media_removed",
    "private_cache_expiry_unconfirmed",
    "public_cache_purge_requested",
    "public_cache_expiry_unconfirmed",
}


class VerificationFailure(RuntimeError):
    """A check failed without retaining a remote response body."""


class NetworkFailure(RuntimeError):
    """A request could not be completed."""


@dataclass(frozen=True)
class ApiResponse:
    status: int
    data: Any


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req: Request, fp: Any, code: int, msg: str, headers: Any, newurl: str) -> None:
        return None


OPENER = build_opener(NoRedirect)


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


def uuid_string(value: Any) -> bool:
    return isinstance(value, str) and bool(re.match(UUID_RE, value, re.IGNORECASE))


def json_object(value: Any) -> dict[str, Any] | None:
    return value if isinstance(value, dict) else None


def first_row(value: Any) -> dict[str, Any] | None:
    if isinstance(value, list):
        return value[0] if value and isinstance(value[0], dict) else None
    return value if isinstance(value, dict) else None


def read_api_keys() -> tuple[str, str]:
    try:
        raw = json.loads(KEYS_PATH.read_text())
    except (OSError, ValueError) as error:
        raise VerificationFailure("DEV API 키 파일을 읽지 못했습니다.") from error
    if not isinstance(raw, list):
        raise VerificationFailure("DEV API 키 파일 형식이 올바르지 않습니다.")
    found: dict[str, str] = {}
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        name = entry.get("name")
        key = entry.get("api_key")
        if name in {"service_role", "anon"} and isinstance(key, str) and key:
            found[name] = key
    if set(found) != {"service_role", "anon"}:
        raise VerificationFailure("필요한 DEV API 키가 없습니다.")

    # The key values never leave this function or the in-memory request code.
    for key in found.values():
        try:
            parts = key.split(".")
            if len(parts) < 2:
                raise ValueError
            payload = base64.urlsafe_b64decode(parts[1] + "=" * (-len(parts[1]) % 4))
            claims = json.loads(payload)
        except (ValueError, TypeError, json.JSONDecodeError):
            raise VerificationFailure("DEV API 키가 JWT 형식이 아닙니다.")
        if not isinstance(claims, dict) or claims.get("ref") != DEV_REF:
            raise VerificationFailure("DEV 프로젝트가 아닌 API 키입니다.")
    return found["service_role"], found["anon"]


def write_json(path: Path, payload: dict[str, Any], mode: int) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700 if path.parent == STATE_DIR else 0o755)
    if path.parent == STATE_DIR:
        os.chmod(path.parent, 0o700)
    encoded = (json.dumps(payload, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode()
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC
    descriptor = os.open(path, flags, mode)
    try:
        os.fchmod(descriptor, mode)
        with os.fdopen(descriptor, "wb") as output:
            output.write(encoded)
            output.flush()
            os.fsync(output.fileno())
    except Exception:
        try:
            os.close(descriptor)
        except OSError:
            pass
        raise


class VerificationRun:
    def __init__(self, service_key: str, anon_key: str) -> None:
        self.service_key = service_key
        self.anon_key = anon_key
        self.run_id = uuid.uuid4().hex
        self.started_at = utc_now()
        self.state_path = STATE_DIR / f"verify-dev-account-erasure-{self.run_id}.json"
        self.evidence_path = EVIDENCE_DIR / f"verify-dev-account-erasure-{self.run_id}.json"
        self.checks: list[dict[str, Any]] = []
        self.cleanup: dict[str, bool] = {}
        self.cache_cleanup_status: str | None = None
        self.failure: str | None = None
        self.status = "running"
        self.accounts: dict[str, dict[str, Any]] = {}
        self.request_id: str | None = None
        self.target_storage_paths: list[tuple[str, str]] = []
        self.fixture_church_id: str | None = None
        self.fixture_person_ids: set[str] = set()

    def state_payload(self) -> dict[str, Any]:
        return {
            "schema": "2026-09-22.v1",
            "project": "GraceNote-dev",
            "run_id": self.run_id,
            "started_at": self.started_at,
            "updated_at": utc_now(),
            "status": self.status,
            "checks": self.checks,
            "cache_cleanup_status": self.cache_cleanup_status,
            "cleanup": self.cleanup,
            "failure": self.failure,
        }

    def evidence_payload(self) -> dict[str, Any]:
        return {
            "schema": "2026-09-22.v1",
            "project": "GraceNote-dev",
            "run_id": self.run_id,
            "started_at": self.started_at,
            "finished_at": utc_now(),
            "complete": self.status == "passed"
            and all(check["passed"] for check in self.checks)
            and all(self.cleanup.values()),
            "checks": self.checks,
            "cache_cleanup_status": self.cache_cleanup_status,
            "cleanup": self.cleanup,
            "scope": (
                "synthetic DEV accounts, church/person fixture, avatar and private "
                "inquiry image, account erasure, rejoin identity boundary"
            ),
            "cache_policy": "receipt state only; no immediate public URL 404 assertion",
        }

    def save(self) -> None:
        write_json(self.state_path, self.state_payload(), 0o600)
        write_json(self.evidence_path, self.evidence_payload(), 0o644)

    def check(self, name: str, passed: bool, status: int | None = None) -> None:
        result: dict[str, Any] = {"name": name, "passed": bool(passed)}
        if status is not None:
            result["http_status"] = status
        self.checks.append(result)
        self.save()
        print(f"{name}: {'PASS' if passed else 'FAIL'}", flush=True)
        if not passed:
            raise VerificationFailure(name)

    def fail(self, message: str) -> None:
        self.failure = message
        self.status = "failed"
        self.save()


def api(
    method: str,
    path: str,
    *,
    service_key: str,
    anon_key: str,
    body: Any = None,
    token: str | None = None,
    service: bool = False,
    raw_body: bytes | None = None,
    content_type: str = "application/json",
) -> ApiResponse:
    key = service_key if service else anon_key
    headers = {
        "apikey": key,
        "Authorization": f"Bearer {token or key}",
        "Accept": "application/json",
        "Content-Type": content_type,
    }
    if raw_body is not None:
        payload = raw_body
    elif body is None:
        payload = None
    else:
        payload = json.dumps(body, ensure_ascii=False).encode()
    request = Request(DEV_URL + path, data=payload, headers=headers, method=method)
    try:
        with urlopen(request, timeout=60) as response:
            raw = response.read()
            status = response.status
    except HTTPError as error:
        raw = error.read()
        status = error.code
    except (OSError, URLError, TimeoutError) as error:
        raise NetworkFailure("DEV API 요청에 실패했습니다.") from error
    if not raw:
        return ApiResponse(status, None)
    try:
        return ApiResponse(status, json.loads(raw))
    except (ValueError, UnicodeDecodeError):
        return ApiResponse(status, None)


def require_user(run: VerificationRun, label: str, response: ApiResponse) -> dict[str, Any]:
    data = json_object(response.data)
    user_id = data.get("id") if data else None
    account = {"id": user_id}
    # Retain a valid id before asserting the response so a partially successful
    # create is still cleaned up on a later check failure.
    if uuid_string(user_id):
        run.accounts[label] = account
    run.check(f"{label}_created", response.status in (200, 201) and uuid_string(user_id), response.status)
    return account


def login(run: VerificationRun, label: str, email: str, password: str) -> dict[str, Any]:
    response = api(
        "POST",
        "/auth/v1/token?grant_type=password",
        service_key=run.service_key,
        anon_key=run.anon_key,
        body={"email": email, "password": password},
    )
    data = json_object(response.data)
    user = json_object(data.get("user")) if data else None
    access = data.get("access_token") if data else None
    refresh = data.get("refresh_token") if data else None
    user_id = user.get("id") if user else None
    run.check(
        f"{label}_login",
        response.status == 200
        and uuid_string(user_id)
        and isinstance(access, str)
        and isinstance(refresh, str),
        response.status,
    )
    return {"id": user_id, "access_token": access, "refresh_token": refresh}


def quote_path(path: str) -> str:
    return quote(path, safe="/")


def storage_list(run: VerificationRun, bucket: str, object_path: str) -> tuple[ApiResponse, list[dict[str, Any]]]:
    parent, separator, basename = object_path.rpartition("/")
    prefix = f"{parent}/" if separator else ""
    response = api(
        "POST",
        f"/storage/v1/object/list/{quote(bucket, safe='')}",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={"prefix": prefix, "search": basename, "limit": 100, "offset": 0},
    )
    rows = response.data if isinstance(response.data, list) else []
    return response, [row for row in rows if isinstance(row, dict)]


def object_is_present(rows: list[dict[str, Any]], object_path: str) -> bool:
    parent, separator, basename = object_path.rpartition("/")
    for row in rows:
        name = row.get("name")
        if not isinstance(name, str):
            continue
        if name == object_path or name == basename or (separator and name == f"{parent}/{basename}"):
            return True
    return False


def storage_state(run: VerificationRun, bucket: str, object_path: str, present: bool) -> bool:
    for attempt in range(5):
        response, rows = storage_list(run, bucket, object_path)
        if response.status == 200 and object_is_present(rows, object_path) == present:
            return True
        if attempt < 4:
            time.sleep(1)
    return False


def profile_row(run: VerificationRun, user_id: str) -> dict[str, Any] | None:
    response = api(
        "GET",
        f"/rest/v1/profiles?id=eq.{quote(user_id, safe='')}&select=id,person_id,church_id",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    rows = response.data if isinstance(response.data, list) else []
    return rows[0] if response.status == 200 and rows and isinstance(rows[0], dict) else None


def person_row(run: VerificationRun, person_id: str) -> dict[str, Any] | None:
    response = api(
        "GET",
        f"/rest/v1/people?id=eq.{quote(person_id, safe='')}&select=id,church_id,primary_profile_id",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    rows = response.data if isinstance(response.data, list) else []
    return rows[0] if response.status == 200 and rows and isinstance(rows[0], dict) else None


def create_person_fixture(
    run: VerificationRun,
    target_id: str,
    display_name: str,
    phone: str,
) -> str:
    church_id = run.fixture_church_id
    if not uuid_string(church_id):
        raise VerificationFailure("synthetic_church_id_missing")
    person_id = str(uuid.uuid4())
    run.fixture_person_ids.add(person_id)
    response = api(
        "POST",
        "/rest/v1/people",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={
            "id": person_id,
            "church_id": church_id,
            "display_name": display_name,
            "normalized_phone": phone,
            "primary_profile_id": None,
        },
    )
    run.check("target_person_fixture_created", response.status in (200, 201, 204), response.status)

    profile_update = api(
        "PATCH",
        f"/rest/v1/profiles?id=eq.{quote(target_id, safe='')}",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={
            "church_id": church_id,
            "person_id": person_id,
            "is_onboarding_complete": True,
        },
    )
    run.check("target_person_fixture_linked", profile_update.status in (200, 204), profile_update.status)
    return person_id


def create_church_fixture(run: VerificationRun) -> str:
    church_id = str(uuid.uuid4())
    run.fixture_church_id = church_id
    response = api(
        "POST",
        "/rest/v1/churches",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={"id": church_id, "name": f"Synthetic erasure verifier {run.run_id}"},
    )
    run.check("synthetic_church_fixture_created", response.status in (200, 201, 204), response.status)
    return church_id


def delete_storage_object(run: VerificationRun, bucket: str, object_path: str) -> bool:
    response = api(
        "DELETE",
        f"/storage/v1/object/{quote(bucket, safe='')}",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={"prefixes": [object_path]},
    )
    return response.status in (200, 204)


def delete_auth_user(run: VerificationRun, user_id: str) -> bool:
    response = api(
        "DELETE",
        f"/auth/v1/admin/users/{quote(user_id, safe='')}",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    return response.status in (200, 204, 404)


def cleanup_fixture(run: VerificationRun) -> None:
    try:
        person_ok = True
        for person_id in sorted(run.fixture_person_ids):
            response = api(
                "DELETE",
                f"/rest/v1/people?id=eq.{quote(person_id, safe='')}",
                service_key=run.service_key,
                anon_key=run.anon_key,
                service=True,
            )
            person_ok = person_ok and response.status in (200, 204, 404)
        run.cleanup["fixture_person"] = person_ok

        church_id = run.fixture_church_id
        if not uuid_string(church_id):
            run.cleanup["fixture_church"] = True
        else:
            response = api(
                "DELETE",
                f"/rest/v1/churches?id=eq.{quote(church_id, safe='')}",
                service_key=run.service_key,
                anon_key=run.anon_key,
                service=True,
            )
            run.cleanup["fixture_church"] = response.status in (200, 204, 404)
    except Exception:
        run.cleanup["fixture_person"] = False
        run.cleanup["fixture_church"] = False
    try:
        run.save()
    except Exception:
        pass


def cleanup_account(
    run: VerificationRun,
    label: str,
    account: dict[str, Any],
    *,
    request_id: str | None = None,
) -> bool:
    try:
        user_id = account.get("id")
        if not uuid_string(user_id):
            run.cleanup[label] = True
            run.save()
            return True

        # The target may have reached the database phase before a network error.
        # Remove only this run's known objects, then finish the synthetic job via
        # the service-only RPC when a receipt proves that a job exists.
        storage_ok = all(
            delete_storage_object(run, bucket, path)
            for bucket, path in run.target_storage_paths
            if label == "target"
        )
        if not storage_ok:
            run.cleanup[label] = False
            run.save()
            return False

        if label == "target" and request_id:
            receipt = api(
                "POST",
                "/rest/v1/rpc/get_account_erasure_receipt",
                service_key=run.service_key,
                anon_key=run.anon_key,
                service=True,
                body={"p_request_id": request_id},
            )
            receipt_data = json_object(receipt.data)
            phase = receipt_data.get("phase") if receipt_data else None
            if phase in {"prepared", "database_erased"}:
                erase = api(
                    "POST",
                    "/rest/v1/rpc/erase_account_database",
                    service_key=run.service_key,
                    anon_key=run.anon_key,
                    service=True,
                    body={"p_request_id": request_id},
                )
                if erase.status not in (200, 204):
                    run.cleanup[label] = False
                    run.save()
                    return False
            elif phase not in {None, "completed"}:
                run.cleanup[label] = False
                run.save()
                return False

        result = delete_auth_user(run, user_id)
        run.cleanup[label] = result
        run.save()
        return result
    except Exception:
        # Cleanup must not hide the original failure or prevent the final
        # evidence write. The state file records that manual follow-up is needed.
        run.cleanup[label] = False
        try:
            run.save()
        except Exception:
            pass
        return False


def run_e2e(run: VerificationRun) -> None:
    run.save()
    run_id = run.run_id
    target_email = f"groo-erasure-20260922-{run_id}@example.invalid"
    target_password = secrets.token_urlsafe(32)
    other_email = f"groo-erasure-other-20260922-{run_id}@example.invalid"
    other_password = secrets.token_urlsafe(32)
    target_phone = "010" + "".join(str(secrets.randbelow(10)) for _ in range(8))
    target_display_name = "Synthetic erasure verifier"

    create_church_fixture(run)

    target_response = api(
        "POST",
        "/auth/v1/admin/users",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={
            "email": target_email,
            "password": target_password,
            "email_confirm": True,
            "app_metadata": {"groo_erasure_test": True},
            "user_metadata": {"full_name": target_display_name, "phone": target_phone},
        },
    )
    target = require_user(run, "target", target_response)
    run.accounts["target"] = target

    initial_profile = profile_row(run, target["id"])
    run.check("target_profile_exists", initial_profile is not None)
    person_id = create_person_fixture(run, target["id"], target_display_name, target_phone)
    old_profile = profile_row(run, target["id"])
    old_person_id = old_profile.get("person_id") if old_profile else None
    run.check("target_old_person_id_present", uuid_string(old_person_id))
    run.check(
        "target_person_fixture_attached",
        old_profile is not None and old_person_id == person_id,
    )
    person = person_row(run, person_id)
    run.check(
        "target_person_fixture_backlink_present",
        person is not None
        and person.get("church_id") == run.fixture_church_id
        and person.get("primary_profile_id") == target["id"],
    )

    other_response = api(
        "POST",
        "/auth/v1/admin/users",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={
            "email": other_email,
            "password": other_password,
            "email_confirm": True,
            "app_metadata": {"groo_erasure_test": True},
            "user_metadata": {"full_name": "Synthetic erasure other account"},
        },
    )
    other = require_user(run, "other", other_response)
    run.accounts["other"] = other

    target_session = login(run, "target", target_email, target_password)
    other_session = login(run, "other", other_email, other_password)
    target.update(target_session)
    other.update(other_session)

    anonymous_request = api(
        "POST",
        "/rest/v1/rpc/request_account_deletion",
        service_key=run.service_key,
        anon_key=run.anon_key,
        body={"p_confirm": True},
    )
    run.check("anonymous_deletion_request_rejected", anonymous_request.status in (401, 403), anonymous_request.status)

    avatar_path = f"{target['id']}_account-erasure-{run_id}.png"
    private_path = f"{target['id']}/account-erasure-{run_id}.png"
    run.target_storage_paths = [("avatars", avatar_path), ("inquiry-private-images", private_path)]
    for label, bucket, path in (
        ("avatar", "avatars", avatar_path),
        ("private_inquiry", "inquiry-private-images", private_path),
    ):
        upload = api(
            "POST",
            f"/storage/v1/object/{quote(bucket, safe='')}/{quote_path(path)}",
            service_key=run.service_key,
            anon_key=run.anon_key,
            token=target["access_token"],
            raw_body=PNG,
            content_type="image/png",
        )
        run.check(f"{label}_uploaded", upload.status in (200, 201), upload.status)
        run.check(f"{label}_source_present_before_erasure", storage_state(run, bucket, path, True))

    request_response = api(
        "POST",
        "/rest/v1/rpc/request_account_deletion",
        service_key=run.service_key,
        anon_key=run.anon_key,
        token=target["access_token"],
        body={"p_confirm": True},
    )
    request_row = first_row(request_response.data)
    request_id = request_row.get("id") if request_row else None
    if uuid_string(request_id):
        run.request_id = request_id
    run.check(
        "target_deletion_request_created",
        request_response.status == 200 and uuid_string(request_id),
        request_response.status,
    )

    other_attempt = api(
        "POST",
        "/functions/v1/delete-account",
        service_key=run.service_key,
        anon_key=run.anon_key,
        token=other["access_token"],
        body={"request_id": request_id, "confirm": "DELETE"},
    )
    other_data = json_object(other_attempt.data)
    run.check(
        "other_account_cannot_execute_target_request",
        other_attempt.status == 409 and other_data and other_data.get("error") == "erasure_review_required",
        other_attempt.status,
    )

    deletion = api(
        "POST",
        "/functions/v1/delete-account",
        service_key=run.service_key,
        anon_key=run.anon_key,
        token=target["access_token"],
        body={"request_id": request_id, "confirm": "DELETE"},
    )
    deletion_data = json_object(deletion.data)
    cache = json_object(deletion_data.get("cache_cleanup")) if deletion_data else None
    cache_status = cache.get("status") if cache else None
    run.cache_cleanup_status = cache_status if isinstance(cache_status, str) else None
    run.check(
        "target_erasure_completed_with_cache_receipt",
        deletion.status == 200
        and deletion_data
        and deletion_data.get("status") == "completed"
        and deletion_data.get("request_id") == request_id
        and isinstance(cache_status, str)
        and cache_status in CACHE_STATES,
        deletion.status,
    )

    auth_after = api(
        "GET",
        f"/auth/v1/admin/users/{quote(target['id'], safe='')}",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    run.check("target_auth_user_absent", auth_after.status == 404, auth_after.status)

    profile_after = api(
        "GET",
        f"/rest/v1/profiles?id=eq.{quote(target['id'], safe='')}&select=id",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    run.check("target_profile_absent", profile_after.status == 200 and profile_after.data == [], profile_after.status)
    for label, bucket, path in (
        ("avatar", "avatars", avatar_path),
        ("private_inquiry", "inquiry-private-images", private_path),
    ):
        run.check(f"{label}_source_absent_after_erasure", storage_state(run, bucket, path, False))

    person_after = api(
        "GET",
        f"/rest/v1/people?id=eq.{quote(old_person_id, safe='')}&select=id",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
    )
    run.check(
        "target_person_absent_after_erasure",
        person_after.status == 200 and person_after.data == [],
        person_after.status,
    )

    refresh = api(
        "POST",
        "/auth/v1/token?grant_type=refresh_token",
        service_key=run.service_key,
        anon_key=run.anon_key,
        body={"refresh_token": target["refresh_token"]},
    )
    run.check("target_old_refresh_token_rejected", refresh.status in (400, 401, 403), refresh.status)

    rejoined_password = secrets.token_urlsafe(32)
    rejoined_response = api(
        "POST",
        "/auth/v1/admin/users",
        service_key=run.service_key,
        anon_key=run.anon_key,
        service=True,
        body={
            "email": target_email,
            "password": rejoined_password,
            "email_confirm": True,
            "app_metadata": {"groo_erasure_test": True},
            # Reuse the synthetic church and identity marker so a stale person
            # match would be observable instead of being skipped by no context.
            "user_metadata": {
                "full_name": "Synthetic erasure rejoin",
                "phone": target_phone,
                "church_id": run.fixture_church_id,
            },
        },
    )
    rejoined = require_user(run, "rejoined", rejoined_response)
    run.accounts["rejoined"] = rejoined
    run.check("rejoined_is_new_auth_user", rejoined["id"] != target["id"])
    rejoined_session = login(run, "rejoined", target_email, rejoined_password)
    rejoined.update(rejoined_session)
    rejoined_profile = profile_row(run, rejoined["id"])
    rejoined_person_id = rejoined_profile.get("person_id") if rejoined_profile else None
    if uuid_string(rejoined_person_id):
        run.fixture_person_ids.add(rejoined_person_id)
    no_old_person_restore = rejoined_profile is not None and rejoined_person_id != old_person_id
    run.check("rejoined_profile_does_not_restore_old_person", no_old_person_restore)


def main() -> int:
    if sys.argv[1:] == ["--help"]:
        print("사용법: python3 scripts/verify-dev-account-erasure.py --run-approved-dev-test")
        print("      python3 scripts/verify-dev-account-erasure.py --preflight")
        return 0
    if sys.argv[1:] == ["--preflight"]:
        read_api_keys()
        print("DEV account-erasure smoke preflight: PASS")
        return 0
    if sys.argv[1:] != ["--run-approved-dev-test"]:
        print("명시적 DEV 합성 계정 시험 인자가 필요합니다.", file=sys.stderr)
        return 2

    try:
        service_key, anon_key = read_api_keys()
    except VerificationFailure as error:
        print(f"사전 검사 실패: {error}", file=sys.stderr)
        return 1
    run = VerificationRun(service_key, anon_key)
    try:
        run_e2e(run)
        run.status = "passed"
        run.save()
        print(f"완료: {run.evidence_path}")
        return 0
    except (VerificationFailure, NetworkFailure) as error:
        run.fail(str(error))
        print("검사 실패: 비공개 상태와 PII 없는 증거를 보존했습니다.", file=sys.stderr)
        return 1
    except Exception:
        run.fail("unexpected_failure")
        print("검사 실패: 비공개 상태와 PII 없는 증거를 보존했습니다.", file=sys.stderr)
        return 1
    finally:
        # Cleanup is intentionally best effort and runs for every failure path.
        for label in ("rejoined", "other", "target"):
            account = run.accounts.get(label)
            if account:
                cleanup_account(run, label, account, request_id=run.request_id)
        cleanup_fixture(run)
        if run.status == "running":
            run.status = "failed"
        run.save()


if __name__ == "__main__":
    raise SystemExit(main())
