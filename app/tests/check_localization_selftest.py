#!/usr/bin/env python3
"""Self-test for check_localization.py. Run: python3 -B app/tests/check_localization_selftest.py

Every case copies app/ into its own temporary folder, changes one thing, runs the checker with
--root on the copy, and asserts the exit code and that the output names the expected text.
Only folders created here are written. Exit code is 0 only when every case behaves as expected.
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
CHECKER = os.path.join(HERE, "check_localization.py")
ZH = os.path.join("zh-Hant.lproj", "Localizable.strings")
PLIST_STRINGS = os.path.join("zh-Hant.lproj", "InfoPlist.strings")
SWIFT_HEADER = "\nimport SwiftUI\n"


def replace_in(path, old, new):
    def change(root):
        full = os.path.join(root, path)
        text = open(full, encoding="utf-8").read()
        assert old in text, f"{old!r} not found in {path}"
        open(full, "w", encoding="utf-8").write(text.replace(old, new, 1))
    return change


def append_swift(code):
    def change(root):
        with open(os.path.join(root, "App.swift"), "a", encoding="utf-8") as handle:
            handle.write(SWIFT_HEADER + code + "\n")
    return change


def append_text(path, text):
    def change(root):
        with open(os.path.join(root, path), "a", encoding="utf-8") as handle:
            handle.write(text)
    return change


# (name, change, expected rc is zero?, text the output must contain)
CASES = [
    ("baseline is clean", lambda root: None, True, "OK:"),
    # spec AC7
    ("untranslated Text key", append_swift('struct ZzProbe: View { var body: some View { Text("Zz untranslated probe") } }'),
     False, "Zz untranslated probe"),
    ("%lld translated as %@", replace_in(ZH, '"%@：%lld 項"', '"%@：%@ 項"'), False, "%@: %lld"),
    # round 1
    ("arguments swapped without position markers", replace_in(ZH, '"%@：%lld 項"', '"%lld 項：%@"'), False, "%@: %lld"),
    ("%lld changed to %d", replace_in(ZH, '"未知（%lld）"', '"未知（%d）"'), False, "Unknown (%lld)"),
    ("arguments swapped with position markers", replace_in(ZH, '"%@：%lld 項"', '"%2$lld 項：%1$@"'), True, "OK:"),
    ("self.help with missing key",
     append_swift('struct ZzP: View { var body: some View { Text(verbatim: "x").self.help("Missing tooltip probe") } }'),
     False, "Missing tooltip probe"),
    ("view.accessibilityLabel with missing key",
     append_swift('struct ZzQ: View { var body: some View { let view = Text(verbatim: "x"); return view.accessibilityLabel("Missing a11y probe") } }'),
     False, "Missing a11y probe"),
    # round 2
    ("trailing %s added", replace_in(ZH, '"完成"', '"完成%s"'), False, "Done"),
    ("trailing %% added (literal percent)", replace_in(ZH, '"完成"', '"完成%%"'), True, "OK:"),
    ("%lld changed to %5lld", replace_in(ZH, '"未知（%lld）"', '"未知（%5lld）"'), False, "Unknown (%lld)"),
    ("argument used twice with different types", replace_in(ZH, '"未知（%lld）"', '"未知（%1$lld %1$@）"'), False, "Unknown (%lld)"),
    ("argument not used by translation", replace_in(ZH, '"未知（%lld）"', '"未知"'), False, "Unknown (%lld)"),
    ("unparsable percent", replace_in(ZH, '"完成"', '"完成%"'), False, "Done"),
    ("raw string key", append_swift('struct ZzR: View { var body: some View { Text(#"Choose a "favorite" folder"#) } }'),
     False, "unsupported string literal"),
    ("multi-line string key", append_swift('struct ZzM: View { var body: some View { Text("""\nmulti\n""") } }'),
     False, "multi-line"),
    # other rules of the checker
    ("unused key in translation table", append_text(ZH, '"Zz unused key" = "未使用";\n'), False, "Zz unused key"),
    ("Chinese text in Swift source", append_swift('let zzChinese = "中文"'), False, "Chinese text"),
    ("usage description missing from InfoPlist.strings",
     replace_in(PLIST_STRINGS, '"NSAppDataUsageDescription"', '"NSZzOther"'), False, "NSAppDataUsageDescription"),
]


def main():
    failures = 0
    for name, change, expect_ok, needle in CASES:
        work = tempfile.mkdtemp(prefix="check-localization-selftest-")
        try:
            root = os.path.join(work, "app")
            shutil.copytree(APP, root, ignore=shutil.ignore_patterns("__pycache__"))
            change(root)
            run = subprocess.run([sys.executable, "-B", CHECKER, "--root", root],
                                 capture_output=True, text=True)
            output = run.stdout + run.stderr
            ok = (run.returncode == 0) == expect_ok and needle in output
            print(f"{'PASS' if ok else 'FAIL'}: {name} (rc={run.returncode})")
            if not ok:
                failures += 1
                print(f"  expected rc {'0' if expect_ok else 'non-zero'} and output containing {needle!r}; got:\n"
                      + "\n".join("  | " + line for line in output.splitlines()))
        finally:
            shutil.rmtree(work, ignore_errors=True)
    print(f"{len(CASES) - failures}/{len(CASES)} cases passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
