import ast
from contextlib import nullcontext
import io
import json
import os
import pwd
import re
from string import Formatter
import tokenize
import unicodedata
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import cleaner


HAN = re.compile(r"[㐀-鿿]")


def assert_cli_languages(test, script, arguments, english, chinese, *, json_arguments):
    env = {key: value for key, value in os.environ.items()
           if key not in {"LC_ALL", "LC_MESSAGES", "LANG"}}

    def run(options=(), overrides=None, *, args=arguments):
        return subprocess.run(
            [sys.executable, "-B", str(script), *options, *args],
            env={**env, **(overrides or {})}, text=True, capture_output=True,
        )

    cases = [
        (("zh-Hant",), {"LANG": "C"}, chinese),
        (("en",), {"LANG": "zh_TW.UTF-8"}, english),
        ((), {"LANG": "zh_TW.UTF-8"}, chinese),
        ((), {"LANG": "zh_HK.UTF-8"}, chinese),
        ((), {"LANG": "zh_MO.UTF-8"}, chinese),
        ((), {"LANG": "zh-Hant"}, chinese),
        ((), {"LANG": "zh_Hant"}, chinese),
        ((), {"LANG": "en_US.UTF-8"}, english),
        ((), {"LANG": "zh_CN.UTF-8"}, english),
        ((), {}, english),
        ((), {"LC_ALL": "en_US.UTF-8", "LANG": "zh_TW.UTF-8"}, english),
        ((), {"LC_ALL": "", "LC_MESSAGES": "zh_TW.UTF-8", "LANG": "C"}, chinese),
    ]
    for options, locale, expected in cases:
        with test.subTest(options=options, locale=locale):
            result = run(("--lang", *options) if options else (), locale)
            test.assertEqual(result.returncode, 0, result.stderr)
            test.assertIn(expected, result.stdout)
    test.assertEqual(run(("--lang", "ja")).returncode, 2)
    help_result = run(("--lang", "zh-Hant", "--help"), args=())
    test.assertEqual(help_result.returncode, 0, help_result.stderr)
    test.assertIn("usage:", help_result.stdout)
    test.assertNotRegex(help_result.stdout, HAN)
    documents = []
    for lang in ("en", "zh-Hant"):
        result = run(("--lang", lang), args=json_arguments)
        test.assertEqual(result.returncode, 0, result.stderr)
        documents.append(json.loads(result.stdout))
    test.assertEqual(documents[0].keys(), documents[1].keys())
    return documents


class MessageTests(unittest.TestCase):
    def test_han_only_in_zh_hant_table(self):
        for name in ("cleaner.py", "app_engine.py", "ai_audit.py"):
            path = Path(__file__).with_name(name)
            code = path.read_text(encoding="utf-8")
            tree = ast.parse(code)
            allowed = set()
            if name == "cleaner.py":
                for node in tree.body:
                    if (isinstance(node, ast.Assign)
                            and any(isinstance(target, ast.Name) and target.id == "ZH_HANT"
                                    for target in node.targets)):
                        self.assertIsInstance(node.value, ast.Dict)
                        allowed.update(node.value.values)
            for node in ast.walk(tree):
                if isinstance(node, ast.Constant) and isinstance(node.value, str) and node not in allowed:
                    self.assertNotRegex(node.value, HAN, f"{name}:{node.lineno}")
            allowed_lines = {line for node in allowed for line in range(node.lineno, node.end_lineno + 1)}
            for token in tokenize.generate_tokens(io.StringIO(code).readline):
                if token.type == tokenize.COMMENT or token.start[0] not in allowed_lines:
                    self.assertNotRegex(token.string, HAN, f"{name}:{token.start[0]}")

    def test_translation_tables_match(self):
        self.assertTrue(hasattr(cleaner, "EN") and hasattr(cleaner, "ZH_HANT"))
        self.assertTrue(cleaner.EN)
        self.assertEqual(cleaner.EN.keys(), cleaner.ZH_HANT.keys())
        # Formatting-only templates can use punctuation or spaces without any translated words.
        formatting_only = {
            "reason_separator": (" ", " · "),
            "warning_item": ("{path}: {reason}", "{path} · {reason}"),
            "list_separator": (", ", "，"),
            "root_separator": (", ", "、"),
            "ai_group_heading": ("## {label} ({count})", "## {label}（{count}）"),
        }
        formatter = Formatter()
        for key, english in cleaner.EN.items():
            with self.subTest(key=key):
                chinese = cleaner.ZH_HANT[key]
                self.assertRegex(key, r"^[a-z][a-z0-9_]*$")
                self.assertNotRegex(english, HAN)
                if key in formatting_only:
                    self.assertEqual((english, chinese), formatting_only[key])
                else:
                    self.assertTrue(english.strip() and chinese.strip())
                    self.assertRegex(chinese, HAN)
                fields = [{name for _, name, _, _ in formatter.parse(template) if name is not None}
                          for template in (english, chinese)]
                self.assertEqual(*fields)
                for name in fields[0]:
                    self.assertRegex(name, r"^[a-z][a-z0-9_]*$")

    def test_message_arguments_are_verbatim(self):
        self.assertTrue(callable(getattr(cleaner, "message", None)))
        formatter = Formatter()
        for key, english in cleaner.EN.items():
            fields = [(name, spec) for _, name, spec, _ in formatter.parse(english) if name is not None]
            if not fields:
                continue
            args = {name: 12345 if spec else name + "-{0}{name}%s}" for name, spec in fields}
            for lang in ("en", "zh-Hant"):
                with self.subTest(key=key, lang=lang):
                    rendered = cleaner.message(key, lang, **args)
                    for name, spec in fields:
                        self.assertIn(format(args[name], spec), rendered)


class CleanerTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.data = self.root / "data"
        self.data.mkdir()

    def write(self, name, content=b"duplicate"):
        path = self.data / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def audit(self, *protected):
        return cleaner.scan([self.data], list(protected))

    def test_cli_lang_option_and_environment(self):
        self.write("regular.txt")
        args = ("scan", str(self.data))
        assert_cli_languages(self, Path(cleaner.__file__), args,
                             "Read-only Mac File Audit", "Mac 檔案唯讀健檢",
                             json_arguments=(*args, "--format", "json"))

    def test_read_only_audit_groups_exact_copies_and_flags_old_installers(self):
        original = self.write("folder/same.txt")
        copy = self.write("copy.txt")
        different = self.write("other/same.txt", b"different")
        old = self.write("old.dmg")
        past = time.time() - 100 * 86400
        os.utime(old, (past, past))
        paths = [original, copy, different, old]
        before = [(p.read_bytes(), p.stat().st_mtime_ns) for p in paths]
        result = self.audit()
        self.assertEqual(result["duplicates"][0]["paths"], sorted(map(str, [original, copy, old])))
        self.assertEqual(result["old_installers"][0]["path"], str(old))
        self.assertEqual(before, [(p.read_bytes(), p.stat().st_mtime_ns) for p in paths])

    def test_symlinks_packages_sync_and_explicit_protection_are_skipped(self):
        hidden = self.write("OneDrive - Company/private.dmg")
        protected = self.write("locked/secret.dmg")
        self.write("Sample.app/Contents/executable")
        visible = self.write("regular.txt")
        (self.data / "alias").symlink_to(visible)
        self.assertEqual(set(self.audit(protected.parent)["files"]), {str(visible)})
        self.assertTrue(hidden.exists())
        shared = self.data / "metadata-alias.txt"
        os.link(visible, shared)
        self.assertEqual(self.audit(protected.parent)["duplicates"], [])

    def test_metadata_differences_are_kept_out_of_duplicate_groups(self):
        a = self.write("a.txt")
        b = self.write("b.txt")
        subprocess.run(["/usr/bin/xattr", "-w", "com.example.cleaner-test", "unique", str(a)], check=True)
        self.assertEqual(self.audit()["duplicates"], [])
        self.assertTrue(b.exists())

    def test_different_acl_is_a_metadata_variant(self):
        a = self.write("a.txt")
        self.write("b.txt")
        username = pwd.getpwuid(os.getuid()).pw_name
        subprocess.run(["/bin/chmod", "+a", f"{username} allow read", str(a)], check=True)
        result = self.audit()
        self.assertEqual(result["duplicates"], [])
        self.assertEqual(len(result["metadata_variants"]), 1)

    def test_unicode_alias_of_a_protected_folder_stays_protected(self):
        a = self.write("café/private.txt")
        alias = a.parent.with_name(unicodedata.normalize("NFD", a.parent.name))
        self.assertEqual(self.audit(alias)["files"], {})
        self.assertTrue(a.exists())

    def test_moving_changed_file_or_last_copy_is_refused(self):
        a = self.write("a.txt")
        b = self.write("b.txt")
        audit = self.audit()
        b.unlink()
        with self.assertRaisesRegex(ValueError, "remaining copy"):
            cleaner.check_selection(a, audit, [])
        a.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "File changed"):
            cleaner.check_selection(a, audit, [])

    def test_directory_alias_is_not_a_second_copy(self):
        a = self.write("Only.txt")
        alias = self.data.with_name("DATA")
        if not alias.exists():
            self.skipTest("The test volume is case-sensitive.")
        result = cleaner.scan([self.data, alias])
        self.assertEqual(result["files_scanned"], 1)
        self.assertEqual(result["duplicates"], [])
        self.assertEqual(a.read_bytes(), b"duplicate")

    def test_same_report_blocks_the_last_candidate_copy(self):
        a = self.write("a.zip")
        b = self.write("b.zip")
        report = self.audit()
        self.assertEqual(cleaner.check_selection(a, report, [], True), b)
        a.unlink()
        with self.assertRaisesRegex(ValueError, "remaining copy"):
            cleaner.check_selection(b, report, [], True)

    def test_cli_rejects_replacement_after_preview_even_in_candidate_mode(self):
        a = self.write("a.zip")
        report = self.root / "report.json"
        report.write_text(json.dumps(self.audit()))
        a.write_bytes(b"replacement")
        result = subprocess.run([
            sys.executable, "-B", str(Path(cleaner.__file__)), "--lang", "en", "trash",
            str(a), "--report", str(report), "--candidate"
        ], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("File changed", result.stderr)
        self.assertEqual(a.read_bytes(), b"replacement")

    def test_app_exclusions_and_extra_candidate_keep_existing_guards(self):
        safe = self.write("test-results/run.log", b"rebuildable")
        protected_folder = self.data / "credentials"
        self.write("credentials/session.zip", b"private")
        audit = cleaner.scan([self.data], exclude=lambda path: path == protected_folder)
        self.assertEqual(set(audit["files"]), {str(safe)})
        with self.assertRaises(ValueError):
            cleaner.check_selection(safe, audit, [], True)
        self.assertIsNone(cleaner.check_selection(safe, audit, [], True, additional_candidates={str(safe)}))
        safe.write_bytes(b"new output")
        with self.assertRaisesRegex(ValueError, "File changed"):
            cleaner.check_selection(safe, audit, [], True, additional_candidates={str(safe)})

    def test_moving_a_hard_link_is_refused(self):
        a = self.write("a.txt")
        os.link(a, self.data / "b.txt")
        with self.assertRaisesRegex(ValueError, "hard links"):
            cleaner.check_selection(a, self.audit(), [])

    def test_confirmation_requires_exact_input_from_a_terminal(self):
        class TerminalInput(io.StringIO):
            def isatty(self):
                return True

        a = self.write("a.txt")
        with patch("sys.stderr", io.StringIO()):
            for stream, accepted in (
                (io.StringIO("TRASH\n"), False),
                (TerminalInput("no\n"), False),
                (TerminalInput("TRASH\n"), True),
            ):
                with self.subTest(accepted=accepted, stream=type(stream).__name__):
                    with patch("sys.stdin", stream):
                        self.assertEqual(cleaner.confirm_move(a, 9, "test reason"), accepted)
        self.assertTrue(a.exists())

    def test_restore_moves_contents_and_refuses_to_overwrite(self):
        trash = self.root / "trash"
        trash.mkdir()
        trashed = trash / "myfile.txt"
        trashed.write_bytes(b"saved data")
        target = self.write("myfile.txt", b"new file")
        receipt = {"original": str(target), "trash": str(trashed),
                   "identity": cleaner.identity(trashed.stat())}
        with self.assertRaises(FileExistsError):
            cleaner.restore(receipt, trash)
        self.assertEqual(target.read_bytes(), b"new file")
        self.assertEqual(trashed.read_bytes(), b"saved data")
        target.unlink()
        cleaner.restore(receipt, trash)
        self.assertEqual(target.read_bytes(), b"saved data")
        self.assertFalse(trashed.exists())

    def test_restore_rejects_symlinked_trash_directory(self):
        trash = self.root / "trash"
        trash.symlink_to(self.data, target_is_directory=True)
        src = self.write("myfile.txt")
        target = self.data / "destination.txt"
        receipt = {"original": str(target), "trash": str(trash / src.name),
                   "identity": cleaner.identity(src.stat())}
        with self.assertRaises(ValueError):
            cleaner.restore(receipt, trash)
        self.assertTrue(src.exists())
        self.assertFalse(target.exists())

    def run_trash_command(self, target, trash, helper):
        report = self.root / "report.json"
        report.write_text(json.dumps(self.audit()), encoding="utf-8")
        helper = "#!/usr/bin/env python3\nimport os, sys\nfrom pathlib import Path\n" + helper
        binary = self.root / "trash-helper"
        binary.write_text(helper, encoding="utf-8")
        binary.chmod(0o700)
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.object(cleaner, "TRASH", trash), patch.object(cleaner, "confirm_move", return_value=True), \
                patch.object(cleaner, "trash_helper", return_value=nullcontext(binary)), \
                patch("sys.stdout", stdout), patch("sys.stderr", stderr):
            code = cleaner.main(["--lang", "en", "trash", str(target), "--report", str(report), "--candidate"])
        return code, stdout.getvalue(), stderr.getvalue()

    def test_cli_warns_when_peer_disappears_after_move(self):
        target, peer = self.write("file.zip"), self.write("peer.zip")
        trash = self.root / "trash"
        trash.mkdir()
        moved = trash / target.name
        code, stdout, stderr = self.run_trash_command(target, trash,
            f"Path(sys.argv[1]).rename({str(moved)!r})\n"
            f"Path({str(peer)!r}).unlink()\n"
            f"sys.stdout.buffer.write(os.fsencode({str(moved)!r}))\n")
        self.assertEqual(code, 3)
        self.assertIn("Restore command", stdout)
        self.assertIn("cleaner.py restore", stdout)
        self.assertIn("remaining copy", stderr)
        self.assertEqual(moved.read_bytes(), b"duplicate")
        self.assertFalse(peer.exists())

    def test_cli_moved_without_receipt_is_not_reported_as_failure(self):
        target = self.write("file.zip")
        trash = self.root / "trash"
        trash.mkdir()
        moved = trash / target.name
        code, stdout, stderr = self.run_trash_command(target, trash,
            f"Path(sys.argv[1]).rename({str(moved)!r})\n")
        self.assertEqual(code, 3)
        self.assertEqual(stdout, "")
        self.assertTrue(stderr.startswith("Moved to the Trash without a restore receipt."))
        self.assertIn("Finder", stderr)
        self.assertNotIn("Operation failed", stderr)
        self.assertEqual(moved.read_bytes(), b"duplicate")

    def test_trash_lock_path_ignores_tmpdir(self):
        darwin_temp = Path(os.fsdecode(subprocess.check_output(
            ["/usr/bin/getconf", "DARWIN_USER_TEMP_DIR"]).rstrip(b"\n")))
        with patch.dict(os.environ, {"TMPDIR": str(self.root)}):
            first = cleaner.trash_lock_path()
        with patch.dict(os.environ, {"TMPDIR": "/tmp"}):
            second = cleaner.trash_lock_path()
        self.assertEqual(first, second)
        self.assertEqual(first, darwin_temp / f"stanley-file-cleaner-{os.getuid()}.lock")
        with patch.object(cleaner.LIBC, "confstr", return_value=0):
            with self.assertRaisesRegex(ValueError, "Could not safely lock the cleanup operation"):
                cleaner.trash_lock_path()

    def test_symlinked_lock_file_is_refused(self):
        lock = self.root / "lock"
        existing = self.write("existing", b"original")
        absent = self.root / "absent"
        with patch.object(cleaner, "trash_lock_path", return_value=lock):
            for target in (existing, absent):
                with self.subTest(target=target):
                    lock.symlink_to(target)
                    try:
                        with self.assertRaises((ValueError, OSError)):
                            with cleaner.trash_lock():
                                self.fail("entered a lock backed by a symlink")
                    finally:
                        lock.unlink()
        self.assertEqual(existing.read_bytes(), b"original")
        self.assertFalse(absent.exists())

    def test_cli_report_covers_multiple_roots_and_exports_json(self):
        self.write("one.txt")
        second_root = self.root / "second"
        second_root.mkdir()
        (second_root / "two.txt").write_bytes(b"duplicate")
        output = subprocess.check_output([
            sys.executable, str(Path(cleaner.__file__)), "scan",
            str(self.data), str(second_root), "--format", "json"
        ])
        result = json.loads(output)
        self.assertEqual(result["files_scanned"], 2)
        self.assertEqual(result["duplicate_logical_bytes"], 9)
        self.assertEqual(len(result["duplicates"]), 1)


if __name__ == "__main__":
    unittest.main()
