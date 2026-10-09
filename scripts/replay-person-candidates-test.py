#!/usr/bin/env python3
"""재현 매니페스트의 경로·해시 안전 검증."""

import importlib.util
import hashlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock


sys.dont_write_bytecode = True
SCRIPT = Path(__file__).with_name("replay-person-candidates.py")
SPEC = importlib.util.spec_from_file_location("replay_person_candidates", SCRIPT)
REPLAY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REPLAY)


class ReplayCandidateValidationTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.root = Path(self.temp_dir.name)
        self.candidate_dir = self.root / "supabase/candidates"
        self.candidate_dir.mkdir(parents=True)
        self.source = self.candidate_dir / "candidate.sql"
        self.source.write_bytes(b"select 1;\n")
        self.manifest = {
            "candidates": [
                {
                    "order": 1,
                    "path": "supabase/candidates/candidate.sql",
                    "sha256": hashlib.sha256(self.source.read_bytes()).hexdigest(),
                }
            ]
        }

    def tearDown(self):
        self.temp_dir.cleanup()

    def test_accepts_exact_candidate_hash(self):
        validated = REPLAY.validate_manifest_candidates(self.manifest, root=self.root)
        self.assertEqual(validated, [(self.manifest["candidates"][0], b"select 1;\n")])

    def test_rejects_candidate_file_mutation(self):
        self.source.write_bytes(b"select 2;\n")
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "SHA-256"):
            REPLAY.validate_manifest_candidates(self.manifest, root=self.root)

    def test_validates_prerequisite_file_hash(self):
        prerequisite = self.candidate_dir / "prerequisite.sql"
        prerequisite.write_bytes(b"select true;\n")
        self.manifest["prerequisites"] = [
            {
                "path": "supabase/candidates/prerequisite.sql",
                "sha256": hashlib.sha256(prerequisite.read_bytes()).hexdigest(),
            }
        ]
        validated = REPLAY.validate_manifest_prerequisites(self.manifest, root=self.root)
        self.assertEqual(validated, self.manifest["prerequisites"])

    def test_rejects_prerequisite_file_mutation(self):
        prerequisite = self.candidate_dir / "prerequisite.sql"
        prerequisite.write_bytes(b"select true;\n")
        self.manifest["prerequisites"] = [
            {
                "path": "supabase/candidates/prerequisite.sql",
                "sha256": hashlib.sha256(prerequisite.read_bytes()).hexdigest(),
            }
        ]
        prerequisite.write_bytes(b"select false;\n")
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "SHA-256"):
            REPLAY.validate_manifest_prerequisites(self.manifest, root=self.root)

    def test_rejects_prerequisite_path_traversal(self):
        outside = self.root / "supabase/outside.sql"
        outside.write_bytes(b"select true;\n")
        self.manifest["prerequisites"] = [
            {
                "path": "supabase/candidates/../outside.sql",
                "sha256": hashlib.sha256(outside.read_bytes()).hexdigest(),
            }
        ]
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "경로만 허용"):
            REPLAY.validate_manifest_prerequisites(self.manifest, root=self.root)

    def test_rejects_path_traversal_outside_candidates(self):
        outside = self.root / "supabase/outside.sql"
        outside.write_bytes(b"select 1;\n")
        traversal_manifest = {
            "candidates": [
                {
                    "order": 1,
                    "path": "supabase/candidates/../outside.sql",
                    "sha256": hashlib.sha256(outside.read_bytes()).hexdigest(),
                }
            ]
        }
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "경로만 허용"):
            REPLAY.validate_manifest_candidates(traversal_manifest, root=self.root)

    def test_rejects_non_isolated_or_port_mapped_container_state(self):
        state = {
            "State": {"Running": True},
            "HostConfig": {"NetworkMode": "bridge", "PortBindings": {}},
        }
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "외부 네트워크"):
            REPLAY.validate_container_state(state)

        state["HostConfig"] = {"NetworkMode": "none", "PortBindings": {"5432/tcp": []}}
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "외부 포트"):
            REPLAY.validate_container_state(state)

    def test_rejects_remote_docker_endpoint(self):
        REPLAY.validate_local_docker_endpoint("unix:///var/run/docker.sock")
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "로컬 Unix/npipe"):
            REPLAY.validate_local_docker_endpoint("ssh://docker.example.invalid")

    def test_keeps_legacy_default_and_allows_named_fresh_container(self):
        self.assertEqual(
            REPLAY.DEFAULT_MANIFEST,
            Path("supabase/candidates/person-replay-manifest.json"),
        )
        self.assertIn("groo-person-replay-20260914-v1", REPLAY.ALLOWED_CONTAINERS)
        self.assertIn(REPLAY.LATEST_LOCAL_REPLAY_121_CONTAINER, REPLAY.ALLOWED_CONTAINERS)
        self.assertNotIn("groo-person-replay-20260914-v2", REPLAY.ALLOWED_CONTAINERS)

    def test_local_replay_requires_its_exact_manifest_and_container(self):
        manifest = {
            "local_replay_authorized": True,
            "allowed_container": REPLAY.LOCAL_REPLAY_CONTAINER,
            "database": "postgres",
        }
        path = self.root / REPLAY.LOCAL_REPLAY_MANIFEST
        REPLAY.validate_local_replay_authorization(
            manifest, path, True, root=self.root
        )
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "승인된 전체 로컬"):
            REPLAY.validate_local_replay_authorization(
                manifest, self.candidate_dir / "other.json", True, root=self.root
            )
        manifest["allowed_container"] = "groo-person-replay-20260908-v5"
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "컨테이너가 일치"):
            REPLAY.validate_local_replay_authorization(
                manifest, path, True, root=self.root
            )

    def test_latest_local_replay_requires_its_exact_manifest_and_container(self):
        manifest = {
            "local_replay_authorized": True,
            "allowed_container": REPLAY.LATEST_LOCAL_REPLAY_CONTAINER,
            "database": "postgres",
            "network_mode": "none",
            "port_bindings": "none",
        }
        path = self.root / REPLAY.LATEST_LOCAL_REPLAY_MANIFEST
        REPLAY.validate_local_replay_authorization(
            manifest, path, True, root=self.root
        )
        manifest["allowed_container"] = REPLAY.LOCAL_REPLAY_CONTAINER
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "컨테이너가 일치"):
            REPLAY.validate_local_replay_authorization(
                manifest, path, True, root=self.root
            )
        manifest["allowed_container"] = REPLAY.LATEST_LOCAL_REPLAY_CONTAINER
        manifest["network_mode"] = "bridge"
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "network_mode=none"):
            REPLAY.validate_local_replay_authorization(
                manifest, path, True, root=self.root
            )

    def test_latest_121_local_replay_requires_its_exact_manifest_and_container(self):
        manifest = {
            "local_replay_authorized": True,
            "allowed_container": REPLAY.LATEST_LOCAL_REPLAY_121_CONTAINER,
            "database": "postgres",
            "network_mode": "none",
            "port_bindings": "none",
        }
        path = self.root / REPLAY.LATEST_LOCAL_REPLAY_121_MANIFEST
        REPLAY.validate_local_replay_authorization(
            manifest, path, True, root=self.root
        )
        manifest["allowed_container"] = REPLAY.LATEST_LOCAL_REPLAY_CONTAINER
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "컨테이너가 일치"):
            REPLAY.validate_local_replay_authorization(
                manifest, path, True, root=self.root
            )

    def test_allows_only_the_three_pinned_notification_migrations(self):
        migration_dir = self.root / "supabase/migrations"
        migration_dir.mkdir(parents=True)
        migration = migration_dir / "20260925145354_notification_prayer_entry_dedup.sql"
        migration.write_bytes(b"select 1;\n")
        allowed = REPLAY.resolve_candidate_path(
            "supabase/migrations/20260925145354_notification_prayer_entry_dedup.sql",
            root=self.root,
        )
        self.assertEqual(allowed, migration.resolve())

        latest = migration_dir / "20260926133345_optimize_directory_read_permissions.sql"
        latest.write_bytes(b"select 3;\n")
        allowed_latest = REPLAY.resolve_candidate_path(
            "supabase/migrations/20260926133345_optimize_directory_read_permissions.sql",
            root=self.root,
        )
        self.assertEqual(allowed_latest, latest.resolve())

        other = migration_dir / "20260926000000_unreviewed.sql"
        other.write_bytes(b"select 2;\n")
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "검토된 후보"):
            REPLAY.resolve_candidate_path(
                "supabase/migrations/20260926000000_unreviewed.sql",
                root=self.root,
            )

    def test_local_replay_database_name_is_a_safe_identifier(self):
        self.assertEqual(REPLAY.resolve_database_name({}), "postgres")
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "안전한 PostgreSQL"):
            REPLAY.resolve_database_name({"database": "postgres; DROP DATABASE"})

    def test_selects_only_a_contiguous_requested_order_range(self):
        sources = [
            ({"order": order, "path": f"{order}.sql"}, b"select 1;\n")
            for order in range(1, 5)
        ]
        selected = REPLAY.select_source_range(sources, 2, 3)
        self.assertEqual([entry["order"] for entry, _ in selected], [2, 3])

        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "order가 연속되지"):
            REPLAY.select_source_range([sources[0], sources[2]], 1, 3)
        with self.assertRaisesRegex(REPLAY.ReplayValidationError, "시작·끝 order"):
            REPLAY.select_source_range(sources, 2, 5)

    def test_order_ranges_require_explicit_local_replay_mode(self):
        with (
            mock.patch("sys.stderr", io.StringIO()) as stderr,
            mock.patch.object(REPLAY, "resolve_manifest_path") as resolve_path,
            mock.patch.object(REPLAY, "replay_sources") as replay_sources,
        ):
            result = REPLAY.main(["--start-order", "1", "--end-order", "2"])

        self.assertEqual(result, 1)
        self.assertIn("승인된 전체 로컬 재현", stderr.getvalue())
        resolve_path.assert_not_called()
        replay_sources.assert_not_called()

    def test_failure_summary_does_not_emit_quoted_or_detail_values(self):
        summary = REPLAY.summarize_sql_output(
            b'ERROR: relation "private_email_records" does not exist\n'
            b'DETAIL: Key (email)=(private@example.invalid) was not found\n',
            1,
        )
        self.assertEqual(summary, "테이블·뷰 의존성 누락")
        self.assertNotIn("private@example.invalid", summary)

    def test_dry_run_inventory_never_calls_sql_replay(self):
        manifest = {"allowed_container": "groo-person-replay-20260908-v5"}
        source = self.manifest["candidates"][0]
        output = io.StringIO()
        with (
            mock.patch.object(REPLAY, "resolve_manifest_path", return_value=self.root / "manifest.json"),
            mock.patch.object(REPLAY, "load_manifest", return_value=manifest),
            mock.patch.object(REPLAY, "validate_manifest_candidates", return_value=[(source, b"select 1;\n")]),
            mock.patch.object(REPLAY, "inspect_allowed_container"),
            mock.patch.object(REPLAY, "make_dry_run_report", return_value={"sql_execution_performed": False}),
            mock.patch.object(REPLAY, "replay_sources") as replay_sources,
            mock.patch("sys.stdout", output),
        ):
            result = REPLAY.main(["--manifest", "ignored.json", "--dry-run"])

        self.assertEqual(result, 0)
        self.assertIn('"sql_execution_performed": false', output.getvalue())
        replay_sources.assert_not_called()

    def test_refuses_normal_run_for_inventory_only_manifest(self):
        manifest = {"execution_ready": False}
        with (
            mock.patch.object(REPLAY, "resolve_manifest_path", return_value=self.root / "manifest.json"),
            mock.patch.object(REPLAY, "load_manifest", return_value=manifest),
            mock.patch.object(REPLAY, "replay_sources") as replay_sources,
            mock.patch("sys.stderr", io.StringIO()),
        ):
            result = REPLAY.main(["--manifest", "ignored.json"])

        self.assertEqual(result, 1)
        replay_sources.assert_not_called()


if __name__ == "__main__":
    unittest.main()
