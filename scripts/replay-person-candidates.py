#!/usr/bin/env python3
"""보관 백업에서 복원한 전용 로컬 DB에 person 후보 순서를 재현한다."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_MANIFEST = Path("supabase/candidates/person-replay-manifest.json")
LOCAL_REPLAY_MANIFEST = Path("supabase/candidates/person-replay-local-chain-20260914.json")
LOCAL_REPLAY_CONTAINER = "groo-person-replay-20260914-v1"
LATEST_LOCAL_REPLAY_MANIFEST = Path("supabase/candidates/person-replay-local-chain-20260926.json")
LATEST_LOCAL_REPLAY_CONTAINER = "groo-release-replay-20260926-v1"
LATEST_LOCAL_REPLAY_121_MANIFEST = Path("supabase/candidates/person-replay-local-chain-20260926-121.json")
LATEST_LOCAL_REPLAY_121_CONTAINER = "groo-release-replay-20260926-v2"
LOCAL_REPLAY_TARGETS = {
    LOCAL_REPLAY_MANIFEST: LOCAL_REPLAY_CONTAINER,
    LATEST_LOCAL_REPLAY_MANIFEST: LATEST_LOCAL_REPLAY_CONTAINER,
    LATEST_LOCAL_REPLAY_121_MANIFEST: LATEST_LOCAL_REPLAY_121_CONTAINER,
}
REPLAY_ALLOWED_MIGRATIONS = frozenset(
    {
        "supabase/migrations/20260925145354_notification_prayer_entry_dedup.sql",
        "supabase/migrations/20260925145438_dev_notification_scheduler.sql",
        "supabase/migrations/20260925145532_notification_webhook_rpc_privilege.sql",
        "supabase/migrations/20260926133345_optimize_directory_read_permissions.sql",
    }
)
ALLOWED_CONTAINERS = frozenset(
    {
        "groo-person-replay-20260908",
        "groo-person-replay-20260908-v2",
        "groo-person-replay-20260908-v3",
        "groo-person-replay-20260908-v4",
        "groo-person-replay-20260908-v5",
        "groo-person-replay-20260914-v1",
        LATEST_LOCAL_REPLAY_CONTAINER,
        LATEST_LOCAL_REPLAY_121_CONTAINER,
    }
)


class ReplayValidationError(ValueError):
    """재현 전에 차단해야 하는 매니페스트 또는 로컬 컨테이너 상태."""


def _is_within(path, directory):
    return path == directory or directory in path.parents


def resolve_manifest_path(manifest_arg, root=ROOT):
    root = Path(root).resolve()
    raw_path = Path(manifest_arg)
    if raw_path.is_absolute():
        candidate = raw_path.resolve()
    else:
        candidate = (root / raw_path).resolve()

    candidate_root = (root / "supabase/candidates").resolve()
    if not _is_within(candidate, candidate_root):
        raise ReplayValidationError(
            "매니페스트는 저장소의 supabase/candidates 아래에 있어야 합니다."
        )
    if candidate.suffix.lower() != ".json" or not candidate.is_file():
        raise ReplayValidationError("읽을 수 있는 JSON 매니페스트 파일이 필요합니다.")
    return candidate


def load_manifest(path):
    try:
        manifest = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ReplayValidationError("매니페스트 JSON을 읽을 수 없습니다: " + str(exc))
    if not isinstance(manifest, dict):
        raise ReplayValidationError("매니페스트 최상위 값은 객체여야 합니다.")
    return manifest


def _validate_sequence_shape(manifest):
    entries = manifest.get("candidates")
    if not isinstance(entries, list) or not entries:
        raise ReplayValidationError("매니페스트에 candidates 목록이 없습니다.")

    seen_orders = set()
    seen_paths = set()
    for entry in entries:
        if not isinstance(entry, dict):
            raise ReplayValidationError("후보 항목은 객체여야 합니다.")
        order = entry.get("order")
        if isinstance(order, bool) or not isinstance(order, int) or order < 1:
            raise ReplayValidationError("후보 order는 양의 정수여야 합니다.")
        if order in seen_orders:
            raise ReplayValidationError("후보 order가 중복되었습니다: " + str(order))
        seen_orders.add(order)

        path = entry.get("path")
        if not isinstance(path, str) or not path:
            raise ReplayValidationError("후보 path가 없습니다: order " + str(order))
        if path in seen_paths:
            raise ReplayValidationError("후보 path가 중복되었습니다: " + path)
        seen_paths.add(path)

        expected = entry.get("sha256")
        if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ReplayValidationError("후보 SHA-256 형식이 잘못되었습니다: " + path)

    unresolved = manifest.get("unresolved_migrations", [])
    if not isinstance(unresolved, list):
        raise ReplayValidationError("unresolved_migrations는 목록이어야 합니다.")
    for entry in unresolved:
        if not isinstance(entry, dict):
            raise ReplayValidationError("unresolved migration 항목은 객체여야 합니다.")
        order = entry.get("order")
        if isinstance(order, bool) or not isinstance(order, int) or order < 1:
            raise ReplayValidationError("unresolved order는 양의 정수여야 합니다.")
        if order in seen_orders:
            raise ReplayValidationError("후보와 unresolved order가 겹칩니다: " + str(order))
        seen_orders.add(order)

    expected_count = manifest.get("expected_followup_count")
    if expected_count is not None and expected_count != len(seen_orders):
        raise ReplayValidationError(
            "후속 항목 수가 일치하지 않습니다: expected_followup_count="
            + str(expected_count)
            + ", mapped plus unresolved="
            + str(len(seen_orders))
        )
    return sorted(entries, key=lambda entry: entry["order"])


def resolve_candidate_path(path_value, root=ROOT):
    root = Path(root).resolve()
    raw_path = Path(path_value)
    if raw_path.is_absolute():
        raise ReplayValidationError("후보 경로는 저장소 기준 상대 경로여야 합니다: " + path_value)
    path = (root / raw_path).resolve()
    candidates_root = (root / "supabase/candidates").resolve()
    permitted_exact = {
        (root / "supabase/dev-fixtures/disable-local-event-delivery.sql").resolve(),
        (root / "supabase/migrations/20260907062037_guard_ai_request_quota.sql").resolve(),
        *((root / path).resolve() for path in REPLAY_ALLOWED_MIGRATIONS),
    }
    if not _is_within(path, candidates_root) and path not in permitted_exact:
        raise ReplayValidationError("검토된 후보·기존 마이그레이션·로컬 fixture 경로만 허용합니다: " + path_value)
    if not path.is_file():
        raise ReplayValidationError("후보 파일이 없습니다: " + path_value)
    return path


def validate_manifest_candidates(manifest, root=ROOT):
    entries = _validate_sequence_shape(manifest)
    sources = []
    for entry in entries:
        path = resolve_candidate_path(entry["path"], root=root)
        data = path.read_bytes()
        actual_sha256 = hashlib.sha256(data).hexdigest()
        if actual_sha256 != entry["sha256"]:
            raise ReplayValidationError(
                "후보가 매니페스트의 SHA-256과 다릅니다: " + entry["path"]
            )
        sources.append((entry, data))
    return sources


def validate_manifest_prerequisites(manifest, root=ROOT):
    prerequisites = manifest.get("prerequisites", [])
    if not isinstance(prerequisites, list):
        raise ReplayValidationError("prerequisites는 목록이어야 합니다.")
    verified = []
    seen = set()
    for prerequisite in prerequisites:
        if not isinstance(prerequisite, dict):
            raise ReplayValidationError("선행 항목은 객체여야 합니다.")
        path_value = prerequisite.get("path")
        expected = prerequisite.get("sha256")
        if not isinstance(path_value, str) or not path_value:
            raise ReplayValidationError("선행 항목 경로가 없습니다.")
        if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ReplayValidationError("선행 항목 SHA-256 형식이 잘못되었습니다: " + path_value)
        if path_value in seen:
            raise ReplayValidationError("선행 항목 경로가 중복되었습니다: " + path_value)
        seen.add(path_value)
        path = resolve_candidate_path(path_value, root=root)
        if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise ReplayValidationError("선행 항목이 매니페스트의 SHA-256과 다릅니다: " + path_value)
        verified.append(prerequisite)
    return verified


def resolve_review_path(path_value, root=ROOT):
    root = Path(root).resolve()
    raw_path = Path(path_value)
    if raw_path.is_absolute():
        raise ReplayValidationError("검토 파일 경로는 저장소 기준 상대 경로여야 합니다: " + path_value)
    path = (root / raw_path).resolve()
    permitted_roots = [
        (root / "supabase/candidates").resolve(),
        (root / "supabase/rollback").resolve(),
        (root / "supabase/tests").resolve(),
    ]
    if not any(_is_within(path, permitted) for permitted in permitted_roots):
        raise ReplayValidationError("검토된 후보·rollback·test 경로만 허용합니다: " + path_value)
    if not path.is_file():
        raise ReplayValidationError("검토 파일이 없습니다: " + path_value)
    return path


def validate_manifest_review_artifacts(manifest, root=ROOT):
    artifacts = manifest.get("review_artifacts", [])
    if not isinstance(artifacts, list):
        raise ReplayValidationError("review_artifacts는 목록이어야 합니다.")
    verified = []
    seen = set()
    for artifact in artifacts:
        if not isinstance(artifact, dict) or artifact.get("kind") not in {"rollback", "test"}:
            raise ReplayValidationError("검토 파일 항목은 rollback 또는 test여야 합니다.")
        path_value = artifact.get("path")
        expected = artifact.get("sha256")
        if not isinstance(path_value, str) or not path_value:
            raise ReplayValidationError("검토 파일 경로가 없습니다.")
        if not isinstance(expected, str) or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ReplayValidationError("검토 파일 SHA-256 형식이 잘못되었습니다: " + path_value)
        key = (artifact["kind"], path_value)
        if key in seen:
            raise ReplayValidationError("검토 파일 경로가 중복되었습니다: " + path_value)
        seen.add(key)
        path = resolve_review_path(path_value, root=root)
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise ReplayValidationError("검토 파일이 매니페스트의 SHA-256과 다릅니다: " + path_value)
        verified.append(artifact)
    return verified


def validate_local_replay_authorization(manifest, manifest_path, requested, root=ROOT):
    if not requested:
        return
    expected_targets = {
        (Path(root) / path).resolve(): container
        for path, container in LOCAL_REPLAY_TARGETS.items()
    }
    expected_container = expected_targets.get(Path(manifest_path).resolve())
    if expected_container is None:
        raise ReplayValidationError("--execute-local-replay는 승인된 전체 로컬 재현 매니페스트에서만 허용됩니다.")
    if manifest.get("local_replay_authorized") is not True:
        raise ReplayValidationError("매니페스트에 명시적 로컬 재현 승인이 없습니다.")
    if manifest.get("allowed_container") != expected_container:
        raise ReplayValidationError("로컬 재현 매니페스트와 지정 컨테이너가 일치하지 않습니다.")
    if manifest.get("network_mode") not in {None, "none"}:
        raise ReplayValidationError("로컬 재현 매니페스트는 network_mode=none만 허용합니다.")
    if manifest.get("port_bindings") not in {None, "none"}:
        raise ReplayValidationError("로컬 재현 매니페스트는 공개 포트가 없어야 합니다.")
    if resolve_database_name(manifest) != "postgres":
        raise ReplayValidationError("로컬 백업 복원 데이터베이스 postgres만 허용됩니다.")


def resolve_database_name(manifest):
    database = manifest.get("database", "postgres")
    if not isinstance(database, str) or not re.fullmatch(r"[a-z_][a-z0-9_]*", database):
        raise ReplayValidationError("database는 안전한 PostgreSQL 식별자여야 합니다.")
    return database


def select_source_range(sources, start_order=None, end_order=None):
    orders = [entry["order"] for entry, _ in sources]
    if not orders:
        raise ReplayValidationError("실행할 후보가 없습니다.")

    start = min(orders) if start_order is None else start_order
    end = max(orders) if end_order is None else end_order
    for label, value in (("start-order", start), ("end-order", end)):
        if isinstance(value, bool) or not isinstance(value, int) or value < 1:
            raise ReplayValidationError("--" + label + "는 양의 정수여야 합니다.")
    if start > end:
        raise ReplayValidationError("--start-order는 --end-order보다 클 수 없습니다.")
    if start not in orders or end not in orders:
        raise ReplayValidationError("지정한 실행 구간의 시작·끝 order가 매니페스트에 없습니다.")

    selected = [source for source in sources if start <= source[0]["order"] <= end]
    expected = list(range(start, end + 1))
    selected_orders = [entry["order"] for entry, _ in selected]
    if selected_orders != expected:
        raise ReplayValidationError("실행 구간 안의 후보 order가 연속되지 않습니다.")
    return selected


def validate_container_state(state):
    if not state.get("State", {}).get("Running"):
        raise ReplayValidationError("실행 중인 전용 로컬 재현 컨테이너가 필요합니다.")
    host = state.get("HostConfig", {})
    if host.get("NetworkMode") != "none":
        raise ReplayValidationError("외부 네트워크가 차단된 컨테이너가 필요합니다.")
    if host.get("PortBindings"):
        raise ReplayValidationError("외부 포트가 연결된 컨테이너에서는 실행하지 않습니다.")


def validate_local_docker_endpoint(host):
    if not isinstance(host, str) or not host.startswith(("unix://", "npipe://")):
        raise ReplayValidationError("로컬 Unix/npipe Docker 엔드포인트만 허용합니다.")


def inspect_allowed_container(container):
    if container not in ALLOWED_CONTAINERS:
        raise ReplayValidationError("전용 로컬 재현 컨테이너만 허용합니다.")
    try:
        context_name = subprocess.check_output(["docker", "context", "show"], text=True).strip()
        context = json.loads(
            subprocess.check_output(["docker", "context", "inspect", context_name])
        )
        if not isinstance(context, list) or not context or not isinstance(context[0], dict):
            raise ReplayValidationError("Docker context inspect 응답이 올바르지 않습니다.")
        endpoints = context[0].get("Endpoints") or {}
        endpoint = (endpoints.get("docker") or {}).get("Host")
        validate_local_docker_endpoint(endpoint)
        inspected = json.loads(subprocess.check_output(["docker", "inspect", container]))
    except (OSError, subprocess.CalledProcessError, json.JSONDecodeError) as exc:
        raise ReplayValidationError("로컬 재현 컨테이너를 확인할 수 없습니다: " + str(exc))
    if not isinstance(inspected, list) or not inspected or not isinstance(inspected[0], dict):
        raise ReplayValidationError("로컬 재현 컨테이너 inspect 응답이 올바르지 않습니다.")
    validate_container_state(inspected[0])


def _container_suffix(container):
    for suffix in ("-20260926-v2", "-20260926-v1", "-20260914-v1", "-v5", "-v4", "-v3"):
        if container.endswith(suffix):
            return suffix
    return ""


def _relative_to_root(path, root=ROOT):
    try:
        return str(Path(path).resolve().relative_to(Path(root).resolve()))
    except ValueError:
        return str(path)


def make_dry_run_report(manifest, manifest_path, sources, root=ROOT):
    unresolved = manifest.get("unresolved_migrations", [])
    report = {
        "mode": "dry-run",
        "manifest": _relative_to_root(manifest_path, root=root),
        "manifest_sha256": hashlib.sha256(Path(manifest_path).read_bytes()).hexdigest(),
        "container": manifest.get("allowed_container"),
        "database": resolve_database_name(manifest),
        "network": "none",
        "candidate_sql_count": len(sources),
        "verified_candidate_hashes": len(sources),
        "review_artifact_count": len(manifest.get("review_artifacts", [])),
        "verified_review_artifact_hashes": len(manifest.get("review_artifacts", [])),
        "prerequisite_count": len(manifest.get("prerequisites", [])),
        "verified_prerequisite_hashes": len(manifest.get("prerequisites", [])),
        "prerequisites": manifest.get("prerequisites", []),
        "execution_ready": manifest.get("execution_ready"),
        "unresolved_migration_count": len(unresolved),
        "unresolved_migrations": unresolved,
        "execution_blockers": manifest.get("execution_blockers", []),
        "missing_supporting_file_count": len(manifest.get("missing_supporting_files", [])),
        "missing_supporting_files": manifest.get("missing_supporting_files", []),
        "unverified_filename_alternatives": manifest.get(
            "unverified_filename_alternatives", []
        ),
        "sql_execution_performed": False,
        "database_accessed": False,
        "sequence_basis": manifest.get("sequence_basis"),
        "candidates": [
            {
                "order": entry["order"],
                "version": entry.get("version"),
                "migration_name": entry.get("migration_name"),
                "path": entry["path"],
                "sha256": entry["sha256"],
            }
            for entry, _ in sources
        ],
    }
    return report


def _replay_log_paths(container, manifest_path, root):
    suffix = _container_suffix(container)
    if Path(manifest_path).resolve() == (root / LATEST_LOCAL_REPLAY_MANIFEST).resolve():
        logs_dir = root / ".local-backups/2026-09-26/person-replay-local-chain-logs"
        evidence = root / ".local-backups/2026-09-26/person-replay-local-chain-progress.json"
        return logs_dir, evidence
    if Path(manifest_path).resolve() == (root / LATEST_LOCAL_REPLAY_121_MANIFEST).resolve():
        logs_dir = root / ".local-backups/2026-09-26/person-replay-local-chain-121-logs"
        evidence = root / ".local-backups/2026-09-26/person-replay-local-chain-121-progress.json"
        return logs_dir, evidence
    if Path(manifest_path).resolve() == (root / LOCAL_REPLAY_MANIFEST).resolve():
        logs_dir = root / ".local-backups/2026-09-14/person-replay-local-chain-logs"
        evidence = root / ".local-backups/2026-09-14/person-replay-local-chain-progress.json"
        return logs_dir, evidence
    if Path(manifest_path).resolve() == (root / DEFAULT_MANIFEST).resolve():
        logs_dir = root / (".local-backups/2026-09-07/person-replay-logs" + suffix)
        evidence = root / ("docs/release/evidence/person-candidate-replay-20260908" + suffix + ".json")
    else:
        logs_dir = root / (".local-backups/2026-09-07/" + Path(manifest_path).stem + "-logs" + suffix)
        evidence = root / ("docs/release/evidence/" + Path(manifest_path).stem + "-replay" + suffix + ".json")
    return logs_dir, evidence


def summarize_sql_output(output, exit_code):
    if exit_code == 0:
        return "SQL 출력 생략; 종료 코드 0"

    text = output.decode("utf-8", errors="replace") if isinstance(output, bytes) else str(output)
    lowered = text.lower()
    classes = [
        ("테이블·뷰 의존성 누락", "relation " in lowered and "does not exist" in lowered),
        ("함수 의존성 누락", "function " in lowered and "does not exist" in lowered),
        ("열 의존성 누락", "column " in lowered and "does not exist" in lowered),
        ("스키마 의존성 누락", "schema " in lowered and "does not exist" in lowered),
        ("객체 이름 충돌", "already exists" in lowered),
        ("권한 또는 소유권 부족", "permission denied" in lowered or "must be owner" in lowered),
        ("검사 제약 위반", "violates check constraint" in lowered),
        ("유일 제약 위반", "duplicate key value violates unique constraint" in lowered),
        ("SQL 구문 오류", "syntax error" in lowered),
        ("확장 의존성 오류", "extension" in lowered and ("does not exist" in lowered or "cannot" in lowered)),
    ]
    matched = [label for label, found in classes if found]
    if matched:
        return " / ".join(matched)
    return "SQL 실행 실패; 오류 원문은 개인정보 보호를 위해 생략"


def replay_sources(
    manifest,
    manifest_path,
    sources,
    root=ROOT,
    start_order=None,
    end_order=None,
):
    container = manifest["allowed_container"]
    database = resolve_database_name(manifest)
    selected_sources = select_source_range(sources, start_order, end_order)
    start = selected_sources[0][0]["order"]
    end = selected_sources[-1][0]["order"]
    logs_dir, evidence = _replay_log_paths(container, manifest_path, root)
    logs_dir.mkdir(parents=True, exist_ok=True)
    manifest_sha256 = hashlib.sha256(Path(manifest_path).read_bytes()).hexdigest()
    result = {
        "container": container,
        "database": database,
        "manifest_sha256": manifest_sha256,
        "network": "none",
        "planned_candidate_count": len(sources),
        "results": [],
        "complete": False,
    }
    if evidence.exists():
        try:
            previous = json.loads(evidence.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as exc:
            raise ReplayValidationError("기존 재현 진행 기록을 읽을 수 없습니다: " + str(exc))
        if previous.get("results"):
            if (
                previous.get("manifest_sha256") != manifest_sha256
                or previous.get("container") != container
                or previous.get("database") != database
            ):
                raise ReplayValidationError(
                    "다른 매니페스트로 이미 실행한 DB입니다. 변경 순서는 새 백업 복원에서 시작해야 합니다."
                )
            result = previous

    recorded = {item["order"]: item for item in result.get("results", [])}
    successful = {
        order for order, item in recorded.items() if item.get("exit_code") == 0
    }
    failed = {order for order, item in recorded.items() if item.get("exit_code") != 0}
    missing_prior = [
        entry["order"]
        for entry, _ in sources
        if entry["order"] < start and entry["order"] not in successful
    ]
    if missing_prior:
        raise ReplayValidationError(
            "선행 후보가 완료되지 않아 지정 구간을 실행하지 않습니다. 시작 order="
            + str(start)
        )
    if failed.intersection(entry["order"] for entry, _ in selected_sources):
        raise ReplayValidationError(
            "이전 실행에서 실패한 후보가 포함되어 있습니다. 부분 적용 여부를 확인하고 새 백업 복원에서 재시도해야 합니다."
        )
    result["last_run"] = {
        "start_order": start,
        "end_order": end,
        "selected_candidate_count": len(selected_sources),
        "range_complete": False,
    }
    evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    for entry, data in selected_sources:
        if entry["order"] in successful:
            print(entry["order"], Path(entry["path"]).name, "0 (이미 검증됨)", flush=True)
            continue
        process = subprocess.run(
            [
                "docker",
                "exec",
                "-i",
                container,
                "sh",
                "-c",
                'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 -U supabase_admin -d '
                + database
                + ' -X -q -v ON_ERROR_STOP=1',
            ],
            input=data,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        log_path = logs_dir / (
            str(entry["order"]).zfill(2) + "-" + Path(entry["path"]).stem + ".log"
        )
        error_summary = summarize_sql_output(process.stdout, process.returncode)
        log_path.write_text(error_summary + "\n", encoding="utf-8")
        record = {
            "order": entry["order"],
            "path": entry["path"],
            "exit_code": process.returncode,
            "error_summary": error_summary if process.returncode else None,
        }
        result["results"].append(record)
        recorded[entry["order"]] = record
        evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(entry["order"], Path(entry["path"]).name, process.returncode, flush=True)
        if process.returncode:
            raise ReplayValidationError(
                "재현 중단: " + error_summary + ". 이후 후보는 실행하지 않았습니다."
            )
    successful.update(
        order for order, item in recorded.items() if item.get("exit_code") == 0
    )
    result["last_run"]["range_complete"] = all(
        order in successful for order in range(start, end + 1)
    )
    result["complete"] = all(
        entry["order"] in successful for entry, _ in sources
    )
    evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def main(argv=None):
    parser = argparse.ArgumentParser(description="전용 로컬 컨테이너에서 후보 SQL 재현")
    parser.add_argument(
        "--manifest",
        default=str(DEFAULT_MANIFEST),
        help="supabase/candidates 아래의 JSON 매니페스트 경로 (기본: 기존 42단계 매니페스트)",
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--dry-run",
        action="store_true",
        help="후보 경로·SHA-256·전용 컨테이너 상태만 검사하고 SQL은 실행하지 않음",
    )
    mode.add_argument(
        "--execute-local-replay",
        action="store_true",
        help="명시적으로 승인된 로컬 복원 매니페스트만 실행",
    )
    parser.add_argument(
        "--start-order",
        type=int,
        help="로컬 재현 시작 order (기본: 첫 후보)",
    )
    parser.add_argument(
        "--end-order",
        type=int,
        help="로컬 재현 끝 order (기본: 마지막 후보)",
    )
    args = parser.parse_args(argv)

    try:
        if (args.start_order is not None or args.end_order is not None) and not args.execute_local_replay:
            raise ReplayValidationError("order 구간 실행은 승인된 전체 로컬 재현에서만 허용됩니다.")
        manifest_path = resolve_manifest_path(args.manifest)
        manifest = load_manifest(manifest_path)
        if args.execute_local_replay:
            validate_local_replay_authorization(manifest, manifest_path, True)
        if manifest.get("execution_ready") is False and not (args.dry_run or args.execute_local_replay):
            raise ReplayValidationError(
                "이 매니페스트는 inventory-only입니다. SQL 실행은 차단되며 --dry-run만 허용합니다."
            )
        sources = validate_manifest_candidates(manifest)
        validate_manifest_prerequisites(manifest)
        validate_manifest_review_artifacts(manifest)
        container = manifest.get("allowed_container")
        if not isinstance(container, str):
            raise ReplayValidationError("allowed_container가 없습니다.")
        inspect_allowed_container(container)

        if args.dry_run:
            print(
                json.dumps(
                    make_dry_run_report(manifest, manifest_path, sources),
                    ensure_ascii=False,
                    indent=2,
                )
            )
            return 0

        replay_sources(
            manifest,
            manifest_path,
            sources,
            start_order=args.start_order,
            end_order=args.end_order,
        )
        return 0
    except ReplayValidationError as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
