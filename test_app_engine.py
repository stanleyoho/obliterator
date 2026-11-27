import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import app_engine
import cleaner


class AppEngineTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.base = Path(workspace.name).resolve()
        self.root = self.base / "files"
        self.root.mkdir()
        self.destination = self.base / "trash"
        self.destination.mkdir()

    def write(self, name, data=b"same content"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def audit(self):
        return app_engine.scan_request({"roots": [str(self.root)]})

    def move(self, audit, *paths):
        request = {"paths": [str(p) for p in paths], "snapshot": audit["snapshot"]}
        return app_engine.move_request(request)["results"]

    def fake_trash(self, path, audit, protected, candidate, **kwargs):
        cleaner.check_selection(path, audit, protected, candidate,
                                additional_candidates=kwargs.get("additional_candidates", ()))
        trashed = self.destination / path.name
        path.rename(trashed)
        return {"original": str(path), "trash": str(trashed),
                "identity": cleaner.current_identity(trashed)}

    def test_scan_shows_group_and_ai_protection(self):
        a = self.write("a.zip")
        b = self.write("b.zip")
        policy = self.write("AGENTS.md", b"project rules")
        temporary = self.write("test-results/replay.log", b"recorded run")
        hidden = self.write(".playwright-mcp/replay.log", b"hidden run")
        secret = self.write("test-results/storageState.json", b"private")
        scoped_alias = self.root / "symlink"
        scoped_alias.symlink_to(temporary)
        output = self.audit()
        rows = {row["path"]: row for row in output["rows"]}
        self.assertEqual(rows[str(a)]["group"], rows[str(b)]["group"])
        self.assertTrue(rows[str(a)]["selectable"])
        self.assertTrue(rows[str(temporary)]["selectable"])
        self.assertFalse(rows[str(policy)]["selectable"])
        self.assertFalse(rows[str(hidden)]["selectable"])
        self.assertNotIn(str(secret), rows)
        self.assertNotIn(str(scoped_alias), rows)

    def test_overselected_group_is_rejected_as_a_whole(self):
        a, b = self.write("a.zip"), self.write("b.zip")
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash) as mover:
            results = self.move(self.audit(), a, b)
        mover.assert_not_called()
        self.assertEqual([r["status"] for r in results], ["skipped", "skipped"])
        self.assertTrue(a.exists() and b.exists())

    def test_selected_duplicates_move_while_unselected_peer_remains(self):
        a, b, survivor = [self.write(f"{letter}.zip") for letter in "abc"]
        audit = self.audit()
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash):
            moved = self.move(audit, a, b)
            last = self.move(audit, survivor)
        self.assertEqual([r["status"] for r in moved], ["moved", "moved"])
        self.assertEqual(last[0]["status"], "skipped")
        self.assertFalse(a.exists() or b.exists())
        self.assertEqual(survivor.read_bytes(), b"same content")

    def test_missing_unselected_peer_blocks_every_selected_member(self):
        a, b, c = [self.write(f"{letter}.zip") for letter in "abc"]
        audit = self.audit()
        c.unlink()
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash):
            results = self.move(audit, a, b)
        self.assertEqual([r["status"] for r in results], ["skipped", "skipped"])
        self.assertTrue(a.exists() and b.exists())

    def test_changed_and_eligible_files_return_individual_results(self):
        a = self.write("old.zip", b"old contents")
        b = self.write("test-results/replay.log", b"original log contents")
        audit = self.audit()
        a.write_bytes(b"replacement")
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash):
            result_a, result_b = self.move(audit, a, b)
        self.assertEqual([result_a["status"], result_b["status"]], ["skipped", "moved"])
        self.assertEqual(a.read_bytes(), b"replacement")
        self.assertFalse(b.exists())
        self.assertEqual(self.destination.joinpath(b.name).read_bytes(), b"original log contents")
        self.assertEqual(result_b["receipt"]["original"], str(b))

    def test_expired_snapshot_does_not_call_trash(self):
        target = self.write("old.zip")
        audit = self.audit()
        audit["snapshot"]["scanned_at"] = 0
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash) as mover:
            results = self.move(audit, target)
        self.assertEqual(results[0]["status"], "skipped")
        self.assertIn("過期", results[0]["message"])
        self.assertTrue(target.exists())
        mover.assert_not_called()

    def test_incomplete_scan_is_read_only(self):
        target = self.write("old.zip")
        audit = app_engine.scan_request({"roots": [str(self.root), str(self.root / "missing")]})
        self.assertTrue(audit["warnings"])
        with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash) as mover:
            results = self.move(audit, target)
        mover.assert_not_called()
        self.assertEqual(results[0]["status"], "skipped")
        self.assertTrue(target.exists())

    def test_receipt_restore_never_overwrites(self):
        target = self.root / "restore.txt"
        trashed = self.destination / target.name
        trashed.write_bytes(b"saved")
        target.write_bytes(b"new")
        receipt = {"original": str(target), "trash": str(trashed),
                   "identity": cleaner.current_identity(trashed)}
        with patch.object(cleaner, "TRASH", self.destination):
            result = app_engine.restore_request({"receipt": receipt})["results"][0]
        self.assertEqual(result["status"], "failed")
        self.assertEqual(target.read_bytes(), b"new")
        target.unlink()
        with patch.object(cleaner, "TRASH", self.destination):
            result = app_engine.restore_request({"receipt": receipt})["results"][0]
        self.assertEqual(result["status"], "restored")
        self.assertEqual(target.read_bytes(), b"saved")

    def test_successful_move_persists_an_owner_only_receipt_until_restored(self):
        target = self.write("ordinary.zip")
        history = self.base / "history"
        history.mkdir(mode=0o700)
        audit = self.audit()
        with patch.dict(os.environ, {"FILE_CLEANER_HISTORY_DIR": str(history)}):
            with patch.object(cleaner, "move_to_trash", side_effect=self.fake_trash):
                result = self.move(audit, target)[0]
            self.assertEqual(result["status"], "moved")
            records = list(history.glob("*.json"))
            self.assertEqual(len(records), 1)
            self.assertEqual(records[0].stat().st_mode & 0o777, 0o600)
            self.assertEqual(json.loads(records[0].read_text()), result["receipt"])
            with patch.object(cleaner, "TRASH", self.destination):
                restored = app_engine.restore_request({"receipt": result["receipt"]})["results"][0]
            self.assertEqual(restored["status"], "restored")
            self.assertEqual(list(history.iterdir()), [])
        self.assertTrue(target.exists())

    def test_move_without_verified_receipt_is_reported_as_already_moved(self):
        target = self.write("move.zip")
        audit = self.audit()

        def move_without_receipt(*args, **kwargs):
            self.fake_trash(*args, **kwargs)
            raise cleaner.MovedWithoutReceipt("已移動，請從 Finder 還原")

        with patch.object(cleaner, "move_to_trash", side_effect=move_without_receipt):
            result = self.move(audit, target)[0]
        self.assertEqual(result["status"], "moved")
        self.assertNotIn("receipt", result)
        self.assertIn("Finder", result["message"])
        self.assertFalse(target.exists())
        self.assertTrue((self.destination / target.name).exists())

    def test_engine_cli_stdout_is_one_json_object(self):
        target = self.write("ordinary.zip")
        result = subprocess.run([sys.executable, "-B", str(Path(app_engine.__file__)), "scan"],
                                input=json.dumps({"roots": [str(self.root)]}),
                                text=True, capture_output=True, check=True)
        body = json.loads(result.stdout)
        self.assertEqual(body["rows"][0]["path"], str(target))
        self.assertEqual(result.stderr, "")


if __name__ == "__main__":
    unittest.main()
