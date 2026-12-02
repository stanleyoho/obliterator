import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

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
        for patcher in (
            patch.object(cleaner, "trash_lock_path", return_value=self.base / "lock"),
            patch.dict(os.environ, {"FILE_CLEANER_HISTORY_DIR": ""}),
        ):
            patcher.start()
            self.addCleanup(patcher.stop)

    def write(self, name, data=b"same content"):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def audit(self):
        return app_engine.scan_request({"roots": [str(self.root)]})

    def move(self, audit, *paths, **fields):
        request = {"paths": [str(p) for p in paths], "snapshot": audit["snapshot"], **fields}
        return app_engine.move_request(request)["results"]

    def fake_trash(self, path, audit, protected, candidate, **kwargs):
        cleaner.check_selection(path, audit, protected, candidate,
                                additional_candidates=kwargs.get("additional_candidates", ()))
        trashed = self.destination / path.name
        path.rename(trashed)
        return {"original": str(path), "trash": str(trashed),
                "identity": cleaner.current_identity(trashed)}

    def install_trash_helper(self, *, before_move="", after_move=""):
        helper = self.base / "trash-helper"
        helper.write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "from pathlib import Path\n"
            "target = Path(sys.argv[1])\n"
            f"{before_move}\n"
            f"moved = Path({str(self.destination)!r}) / target.name\n"
            "target.rename(moved)\n"
            f"{after_move}\n"
            "sys.stdout.buffer.write(os.fsencode(moved))\n",
            encoding="utf-8",
        )
        helper.chmod(0o700)
        for module, name, value in (
            (app_engine, "BUNDLE_HELPER", helper),
            (cleaner, "TRASH", self.destination),
        ):
            patcher = patch.object(module, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def test_engine_messages_follow_request_lang(self):
        target = self.write("target.zip")
        self.write("peer.zip")
        ai_output = self.write("test-results/replay.log", b"rebuildable")
        policy = self.write("AGENTS.md", b"project rules")
        self.install_trash_helper()
        roots = [str(self.root)]
        missing = str(self.root / "missing")
        scan_request = {"roots": [*roots, missing]}
        scans = {lang: app_engine.scan_request({**scan_request, "lang": lang})
                 for lang in ("en", "zh-Hant")}
        ready = app_engine.scan_request({"roots": roots})
        target.write_bytes(b"written after scan")
        restore_path = self.root / "gone" / "restore.zip"
        trashed = self.destination / restore_path.name
        trashed.write_bytes(b"saved")
        receipt = {"original": str(restore_path), "trash": str(trashed),
                   "identity": cleaner.current_identity(trashed)}
        shapes = []
        for lang, scan in scans.items():
            with self.subTest(lang=lang):
                rows = {row["path"]: row for row in scan["rows"]}
                self.assertIn("duplicate", rows[str(target)]["categories"])
                self.assertIn("ai", rows[str(ai_output)]["categories"])
                self.assertIn("protected", rows[str(policy)]["categories"])
                self.assertTrue(scan["warnings"])
                self.assertTrue(any(missing in warning for warning in scan["warnings"]))
                moved = self.move(ready, target, lang=lang)[0]
                restored = app_engine.restore_request({"receipt": receipt, "lang": lang})["results"][0]
                self.assertEqual((moved["status"], restored["status"]), ("skipped", "failed"))
                shapes.append((set(scan), [{key: value for key, value in row.items() if key != "reason"}
                                          for row in scan["rows"]], set(moved), set(restored)))
                if lang == "en":
                    for row in rows.values():
                        self.assertNotIn(". ·", row["reason"])
                        self.assertNotIn("·", row["reason"])
                    self.assertIn("compressed archive. Contents and attributes match.", rows[str(target)]["reason"])
                    self.assertIn(f"{missing}: The file or folder no longer exists.", scan["warnings"])
                else:
                    self.assertIn("此檔案是壓縮封存檔 · 內容與檔案屬性相同", rows[str(target)]["reason"])
                    self.assertIn(f"{missing} · 檔案或資料夾已不存在", scan["warnings"])
                fatal = subprocess.run(
                    [sys.executable, "-B", str(Path(app_engine.__file__)), "scan"],
                    input=json.dumps({"roots": [], "lang": lang}),
                    text=True, capture_output=True,
                )
                self.assertEqual(fatal.returncode, 1)
                self.assertEqual(fatal.stdout, "")
                messages = [*scan["warnings"], moved["message"], restored["message"], fatal.stderr,
                            *(row["reason"] for row in rows.values())]
                for value in messages:
                    self.assertEqual(bool(re.search(r"[㐀-鿿]", value)), lang == "zh-Hant", value)
        self.assertEqual(shapes[0], shapes[1])

    def test_engine_lang_fallback_is_english(self):
        target = self.write("target.zip")
        scan = self.audit()
        scan["snapshot"]["scanned_at"] = 0
        english = self.move(scan, target, lang="en")
        self.assertEqual(english[0]["status"], "skipped")
        self.assertIn("expired", english[0]["message"])
        trashed = self.destination / "restore.zip"
        trashed.write_bytes(b"saved")
        receipt = {"original": str(self.root / "missing" / trashed.name), "trash": str(trashed),
                   "identity": cleaner.current_identity(trashed)}
        roots = [str(self.root)]
        english_rows = app_engine.scan_request({"roots": roots, "lang": "en"})["rows"]
        variants = [{}, *({"lang": value} for value in (
            None, "", 5, ["zh-Hant"], {}, "ja", "zh-Hans", "zh-TW", "EN",
        ))]
        with patch.object(cleaner, "TRASH", self.destination):
            english_restore = app_engine.restore_request({"receipt": receipt, "lang": "en"})
            for fields in variants:
                with self.subTest(fields=fields):
                    self.assertEqual(self.move(scan, target, **fields), english)
                    self.assertEqual(app_engine.scan_request({"roots": roots, **fields})["rows"], english_rows)
                    self.assertEqual(app_engine.restore_request({"receipt": receipt, **fields}), english_restore)

    def test_combined_warning_has_single_punctuation(self):
        history = self.base / "bad-history"
        history.mkdir(mode=0o755)
        for lang, backup, survivor in (("en", "Backup receipt", "remaining copy"),
                                       ("zh-Hant", "備援紀錄未儲存", "保留副本")):
            with self.subTest(lang=lang):
                target = self.write(f"{lang}.zip")
                peer = self.write(f"{lang}-peer.zip")
                self.install_trash_helper(after_move=f"Path({str(peer)!r}).unlink()")
                with patch.dict(os.environ, {"FILE_CLEANER_HISTORY_DIR": str(history)}):
                    result = self.move(self.audit(), target, lang=lang)[0]
                self.assertEqual(result["status"], "moved")
                self.assertIn(survivor, result["message"])
                self.assertIn(backup, result["message"])
                self.assertNotRegex(result["message"], r"。。|\.\.|[.!?。！？]{2}$")
                self.assertTrue((self.destination / target.name).exists())
                self.assertFalse(target.exists() or peer.exists())

    def test_source_path_problem_is_not_reported_as_trash_failure(self):
        self.install_trash_helper()
        for lang, symlink, trash_failure in (
            ("en", "source path contains a symbolic link", "Trash operation failed"),
            ("zh-Hant", "來源路徑包含符號連結", "垃圾桶操作失敗"),
        ):
            with self.subTest(lang=lang):
                target = self.write(f"{lang}/file.zip")
                audit = self.audit()
                original_folder = target.parent.with_name(f"{lang}-original")
                target.parent.rename(original_folder)
                replacement = self.write(f"{lang}-replacement/file.zip", b"replacement")
                target.parent.symlink_to(replacement.parent, target_is_directory=True)
                result = self.move(audit, target, lang=lang)[0]
                self.assertEqual(result["status"], "skipped")
                self.assertIn(symlink, result["message"])
                self.assertNotIn(trash_failure, result["message"])
                self.assertEqual((original_folder / target.name).read_bytes(), b"same content")
                self.assertEqual(replacement.read_bytes(), b"replacement")
        self.assertEqual(list(self.destination.iterdir()), [])

    def test_restore_reports_item_missing_from_trash(self):
        target = self.root / "gone.zip"
        trashed = self.destination / target.name
        trashed.write_bytes(b"saved")
        receipt = {"original": str(target), "trash": str(trashed),
                   "identity": cleaner.current_identity(trashed)}
        trashed.unlink()
        with patch.object(cleaner, "TRASH", self.destination):
            for lang, expected in (("en", "no longer in the Trash"), ("zh-Hant", "垃圾桶中已找不到這個檔案")):
                with self.subTest(lang=lang):
                    result = app_engine.restore_request({"receipt": receipt, "lang": lang})["results"][0]
                    self.assertEqual(result["status"], "failed")
                    self.assertIn(expected, result["message"])
                    self.assertFalse(target.exists())
        self.assertEqual(list(self.root.iterdir()), [])

    def test_helper_changed_message_follows_lang(self):
        target = self.write("file.zip")
        self.install_trash_helper(before_move='sys.exit("changed")')
        scan = self.audit()
        for lang, expected in (("en", "File changed. Rescan"), ("zh-Hant", "檔案已變更，請重新掃描")):
            with self.subTest(lang=lang):
                result = self.move(scan, target, lang=lang)[0]
                self.assertEqual(result["status"], "failed")
                self.assertIn(expected, result["message"])
                self.assertEqual(target.read_bytes(), b"same content")
        self.assertEqual(list(self.destination.iterdir()), [])

    def test_receipt_keys_unchanged_by_lang(self):
        self.install_trash_helper()
        for lang in ("en", "zh-Hant"):
            with self.subTest(lang=lang):
                target = self.write("file.zip")
                result = self.move(self.audit(), target, lang=lang)[0]
                self.assertEqual(result["status"], "moved")
                receipt = json.loads(json.dumps(result["receipt"]))
                self.assertEqual(set(receipt), {"original", "trash", "identity"})
                restored = app_engine.restore_request({"receipt": receipt})["results"][0]
                self.assertEqual(restored["status"], "restored")
                self.assertEqual(target.read_bytes(), b"same content")

    def test_missing_peer_after_helper_warns_with_restore_guidance(self):
        target, peer = self.write("file.zip"), self.write("peer.zip")
        self.install_trash_helper(after_move=f"Path({str(peer)!r}).unlink()")
        result = self.move(self.audit(), target)[0]
        self.assertEqual(result["status"], "moved")
        self.assertEqual(set(result["receipt"]), {"original", "trash", "identity"})
        self.assertIn("remaining copy", result["message"])
        self.assertIn("Restore", result["message"])
        self.assertFalse(peer.exists())
        self.assertEqual((self.destination / target.name).read_bytes(), b"same content")

    def test_unwritable_backup_still_reports_moved_with_receipt(self):
        target = self.write("file.zip")
        self.install_trash_helper()
        history = self.base / "history"
        history.mkdir(mode=0o500)
        with patch.dict(os.environ, {"FILE_CLEANER_HISTORY_DIR": str(history)}):
            result = self.move(self.audit(), target)[0]
        self.assertEqual(result["status"], "moved")
        self.assertIn("receipt", result)
        self.assertIn("Backup receipt could not be saved", result["message"])
        self.assertEqual(list(history.iterdir()), [])
        self.assertEqual((self.destination / target.name).read_bytes(), b"same content")

    def test_batch_continues_after_one_item_fails(self):
        paths = [self.write(f"{name}.zip", name.encode()) for name in ("z", "fail", "a")]
        system_detail = "測試垃圾桶元件拒絕此檔案"
        self.install_trash_helper(
            before_move=f'if target.name == "fail.zip": sys.exit({system_detail!r})',
        )
        results = self.move(self.audit(), *paths)
        self.assertEqual([result["path"] for result in results], list(map(str, paths)))
        self.assertEqual([result["status"] for result in results], ["moved", "failed", "moved"])
        self.assertEqual(results[1]["message"], system_detail)
        self.assertEqual(paths[1].read_bytes(), b"fail")
        self.assertEqual({item.name for item in self.destination.iterdir()}, {"z.zip", "a.zip"})

    def test_restore_reports_missing_original_folder(self):
        target = self.root / "gone" / "file.zip"
        trashed = self.destination / target.name
        trashed.write_bytes(b"saved")
        receipt = {"original": str(target), "trash": str(trashed),
                   "identity": cleaner.current_identity(trashed)}
        with patch.object(cleaner, "TRASH", self.destination):
            result = app_engine.restore_request({"receipt": receipt})["results"][0]
        self.assertEqual(result["status"], "failed")
        self.assertIn("original folder no longer exists", result["message"])
        self.assertNotIn("Errno", result["message"])
        self.assertEqual(trashed.read_bytes(), b"saved")
        self.assertFalse(target.parent.exists())

    def test_symlinked_ancestor_after_scan_is_refused(self):
        target = self.write("folder/file.zip")
        self.install_trash_helper()
        audit = self.audit()
        original_folder = target.parent.with_name("original-folder")
        target.parent.rename(original_folder)
        replacement = self.write("replacement/file.zip", b"replacement")
        target.parent.symlink_to(replacement.parent, target_is_directory=True)
        with patch.object(subprocess, "check_output") as helper_call:
            result = self.move(audit, target)[0]
        self.assertNotEqual(result["status"], "moved")
        self.assertIn("symbolic link", result["message"])
        self.assertEqual((original_folder / target.name).read_bytes(), b"same content")
        self.assertEqual(replacement.read_bytes(), b"replacement")
        helper_call.assert_not_called()
        self.assertEqual(list(self.destination.iterdir()), [])

    def test_other_volume_file_is_refused(self):
        target = self.write("file.zip")
        self.install_trash_helper()
        audit = self.audit()
        other_home = Mock()
        other_home.stat.return_value.st_dev = target.stat().st_dev + 1
        with patch.object(cleaner, "HOME", other_home), patch.object(subprocess, "check_output") as helper_call:
            result = self.move(audit, target)[0]
        self.assertEqual(result["status"], "skipped")
        self.assertIn("volume", result["message"])
        self.assertEqual(target.read_bytes(), b"same content")
        helper_call.assert_not_called()

    def test_move_and_restore_under_home_with_space_and_unicode(self):
        home = self.base / "測試 家目錄"
        home.mkdir()
        self.root = home / "files"
        self.destination = home / ".Trash"
        self.destination.mkdir()
        target = self.write("資料 副本.zip")
        history = home / "操作 紀錄"
        history.mkdir(mode=0o700)
        self.install_trash_helper()
        with patch.object(cleaner, "HOME", home), patch.dict(
                os.environ, {"FILE_CLEANER_HISTORY_DIR": str(history)}):
            moved = self.move(self.audit(), target)[0]
            self.assertEqual(moved["status"], "moved")
            self.assertFalse(target.exists())
            self.assertEqual((self.destination / target.name).read_bytes(), b"same content")
            self.assertEqual(len(list(history.iterdir())), 1)
            restored = app_engine.restore_request({"receipt": moved["receipt"]})["results"][0]
        self.assertEqual(restored["status"], "restored")
        self.assertEqual(target.read_bytes(), b"same content")
        self.assertEqual(list(self.destination.iterdir()), [])
        self.assertEqual(list(history.iterdir()), [])

    def test_unopenable_trash_is_refused_with_clear_message(self):
        target = self.write("file.zip")
        self.install_trash_helper()
        missing = self.base / "missing-trash"
        with patch.object(cleaner, "TRASH", missing), patch.object(subprocess, "check_output") as helper_call:
            result = self.move(self.audit(), target)[0]
        self.assertNotEqual(result["status"], "moved")
        self.assertIn("Trash", result["message"])
        self.assertIn("Cannot open", result["message"])
        self.assertNotIn("Errno", result["message"])
        self.assertEqual(target.read_bytes(), b"same content")
        self.assertFalse(missing.exists())
        helper_call.assert_not_called()

    def test_permission_denied_at_move_leaves_file_and_explains(self):
        target = self.write("folder/file.zip")
        self.install_trash_helper()
        audit = self.audit()
        mode = target.parent.stat().st_mode & 0o777
        target.parent.chmod(0o000)
        try:
            with patch.object(subprocess, "check_output") as helper_call:
                result = self.move(audit, target)[0]
        finally:
            target.parent.chmod(mode)
        self.assertEqual(result["status"], "skipped")
        self.assertIn("Permission denied", result["message"])
        self.assertNotIn("Trash operation failed", result["message"])
        self.assertNotIn("Errno", result["message"])
        self.assertEqual(target.read_bytes(), b"same content")
        helper_call.assert_not_called()

    def test_empty_move_request_returns_no_results(self):
        with patch.object(cleaner, "move_to_trash") as mover:
            self.assertEqual(app_engine.move_request({"paths": []}), {"results": []})
        mover.assert_not_called()

    def test_missing_bundle_helper_does_not_invoke_clang(self):
        targets = [self.write("a.zip"), self.write("b.zip", b"other")]
        audit = self.audit()
        contents = self.base / "Obliterator.app" / "Contents"
        engine = contents / "Resources" / "app_engine.py"
        helper = contents / "MacOS" / "file-cleaner-trash"
        with patch.object(app_engine, "__file__", str(engine)), \
                patch.object(app_engine, "BUNDLE_HELPER", helper), \
                patch.object(subprocess, "run", side_effect=OSError("unexpected subprocess")) as run, \
                patch.object(subprocess, "check_output") as check_output:
            results = self.move(audit, *targets)
        self.assertEqual([result["status"] for result in results], ["failed", "failed"])
        for call in run.call_args_list + check_output.call_args_list:
            self.assertNotIn("clang", str(call.args))
        for result in results:
            self.assertIn("Trash helper", result["message"])
        check_output.assert_not_called()
        self.assertEqual([target.read_bytes() for target in targets], [b"same content", b"other"])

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
        self.assertIn("expired", results[0]["message"])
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
            raise cleaner.MovedWithoutReceipt("Moved. Restore in Finder.")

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
