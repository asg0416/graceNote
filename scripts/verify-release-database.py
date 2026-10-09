#!/usr/bin/env python3
"""최종 person 스키마의 핵심 기능을 격리된 로컬 DB에서 검증한다."""
import argparse
import hashlib
import json
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TESTS = (
    "weekly_joint_without_directory",
    "personal_devotion",
    "canonical_graduation_account_erasure",
    "account_admin_scopes",
    "release_department_transfers",
    "release_private_media_erasure_local",
    "release_anon_access_boundary",
    "new_feature_erasure_guards",
    "canonical_record_relationship_integrity",
    "release_verified_person_claim",
    "canonical_lifecycle_direct_membership",
)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--container", default="groo-release-replay-20260926-v2")
    parser.add_argument("--database", default="postgres")
    args = parser.parse_args()
    if not re.fullmatch(r"groo-release-[a-z0-9-]+", args.container):
        parser.error("출시 검증용 로컬 컨테이너 이름만 허용합니다.")
    if not re.fullmatch(r"postgres|groo_release_recovery_[0-9]+", args.database):
        parser.error("검증용 로컬 데이터베이스만 허용합니다.")
    info = json.loads(subprocess.check_output(["docker", "inspect", args.container]))[0]
    if info["HostConfig"]["NetworkMode"] != "none" or info["HostConfig"].get("PortBindings"):
        parser.error("network=none 및 외부 포트 없음이 필요합니다.")
    if not info["State"]["Running"]:
        parser.error("검증 컨테이너가 실행 중이어야 합니다.")

    results = []
    for name in TESTS:
        path = ROOT / "supabase/tests" / f"{name}.sql"
        source = path.read_bytes()
        text = source.decode()
        # Final-state tests must not reinstall earlier migration candidates.
        if re.search(r"(?m)^\s*\\(?:i|ir|include)\s", text):
            raise ValueError(f"Historical SQL include prohibited: {name}")
        if not re.search(r"(?im)^\s*BEGIN\s*;", text) or not re.search(r"(?im)^\s*ROLLBACK\s*;", text):
            raise ValueError(f"Transactional fixture required: {name}")
        command = (
            'PGPASSWORD="$POSTGRES_PASSWORD" psql -h 127.0.0.1 '
            f'-U supabase_admin -d {args.database} -X -q -v ON_ERROR_STOP=1'
        )
        run = subprocess.run(
            ["docker", "exec", "-i", args.container, "sh", "-c", command],
            input=source, capture_output=True, timeout=90,
        )
        # Store only the error headline, never SQL output containing row data.
        errors = [line for line in run.stderr.decode(errors="replace").splitlines()
                  if line.startswith("ERROR:")]
        result = {"test": name, "sha256": hashlib.sha256(source).hexdigest(),
                  "passed": run.returncode == 0, "errors": errors}
        results.append(result)
        print(name, "PASS" if result["passed"] else "FAIL", flush=True)
    evidence = {
        "verified_at": datetime.now(timezone.utc).isoformat(),
        "scope": "isolated local final schema; network=none; no remote access",
        "container": args.container, "database": args.database,
        "all_passed": all(row["passed"] for row in results), "results": results,
    }
    destination = ROOT / "docs/release/evidence/release-core-sql-20260927.json"
    destination.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
    return 0 if evidence["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
