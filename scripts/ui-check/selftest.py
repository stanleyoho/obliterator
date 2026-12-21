import copy
import contextlib
import io
import json
import os
import signal
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from compare import compare, HARD, SOFT

scratch = Path(sys.argv[1])


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


signal.signal(signal.SIGTERM, interrupted)
signal.signal(signal.SIGINT, interrupted)


def gui():
    cases = {
        "11pt": ["11pt"], "12pt": [], "11.5pt": ["11.5pt"],
        "caption": [], "child run": ["11pt"], "offscreen": [], "icon": [],
        "identical siblings": ["11pt", "11pt"], "row overflow": [],
        "vertical overflow": [], "scroll area": [], "candidates only": [], "not ready": []
    }
    passed = 0
    for name, expected in cases.items():
        app = subprocess.Popen([str(scratch / "UICheckFixture"), name])
        try:
            def measure(identifier="ready", size="480x600"):
                target = scratch / "fixture.json"
                command = [str(scratch / "probe"), "measure", str(app.pid), "fixture", "en", size, str(target), str(scratch), identifier]
                completed = subprocess.run(command, capture_output=True, text=True, env=dict(os.environ, UI_CHECK_TIMEOUT="2" if identifier != "ready" else "20"))
                if identifier != "ready":
                    assert completed.returncode != 0 and "畫面未就緒" in completed.stderr, completed.stderr
                    print(completed.stderr.strip())
                    return None
                if completed.returncode != 0:
                    raise RuntimeError(completed.stderr)
                return json.loads(target.read_text())
            if name == "not ready":
                measure("absent")
            else:
                result = measure()
                issues = result["violations"]
                assert sorted(i["value"] for i in issues if i["rule"] == "font-size") == expected, issues
                overflow = [i for i in issues if i["rule"] == "page-overflow"]
                if name == "row overflow":
                    assert overflow, issues
                    subprocess.run([str(scratch / "probe"), "resize", str(app.pid), "900x600"], check=True)
                    assert not measure(size="900x600")["violations"]
                elif name == "vertical overflow":
                    assert any(i["value"].startswith(("top", "bottom")) for i in overflow), issues
                else:
                    assert not overflow, issues
                if name == "identical siblings":
                    selectors = [i["selector"] for i in issues]
                    assert len(set(selectors)) == 2
                    assert selectors == [i["selector"] for i in measure()["violations"]]
                if name == "candidates only":
                    assert set(i["rule"] for i in result["candidates"]) == set(SOFT), result
                    root = scratch / "candidate-only"
                    root.mkdir()
                    prior = copy.deepcopy(result)
                    prior["candidates"] = []
                    baseline = root / "base.json"
                    baseline.write_text(json.dumps({"head_sha": "base", "results": [prior]}))
                    report = {"head_sha": "head", "results": [result]}
                    assert compare(report, root / "out", baseline) == 0
                    assert report["new_violations"] == 0
            print("PASS", name, flush=True)
            passed += 1
        except AssertionError as error:
            print("FAIL", name, error, flush=True)
        finally:
            app.terminate()
            app.wait()
    print(f"GUI {passed}/13 passed", flush=True)
    return passed == 13


def report():
    issue = {"rule": "font-size", "selector": "AXStaticText[0]", "text": "test", "value": "11pt", "new": False}
    return {"head_sha": "head", "results": [
        {"route": "home", "locale": "en", "viewport": "950x580", "actual": "950x632", "violations": [issue], "candidates": []},
        {"route": "line", "locale": "en", "viewport": "950x580", "actual": "950x632", "violations": [], "candidates": [], "counts": dict.fromkeys(HARD + SOFT, 0)}
    ]}


def comparisons():
    passed = 0
    names = ["missing baseline creates one", "invalid baseline is an error", "dangling baseline link is an error", "baseline directory is an error", "stale baseline is an error", "screen set mismatch is an error", "actual size mismatch is an error", "baseline is output file", "out is a file", "marks only new violations", "line counts", "candidates not counted"]
    for number, name in enumerate(names):
        root = scratch / f"comparison-{number}"
        root.mkdir()
        out, base = root / "out", root / "base.json"
        current = report()
        previous = copy.deepcopy(current)

        def run(expected=None):
            return compare(current, out, base, expected)

        def error(message=""):
            try:
                run("wrong" if number == 4 else None)
            except (ValueError, OSError) as exc:
                assert message in str(exc), str(exc)
            else:
                raise AssertionError("expected error")

        try:
            if number == 0:
                stdout = io.StringIO()
                with contextlib.redirect_stdout(stdout):
                    status = run()
                print(stdout.getvalue(), end="")
                assert status == 0 and base.exists() and current["new_violations"] == 0
                assert "建立基準" in stdout.getvalue() and current["new_candidates"] == 0
            elif number == 1:
                invalid_type = report()
                invalid_type["results"][0]["viewport"] = 1
                for invalid in ("{", '{"head_sha":"x"}', '{"head_sha":"x","results":{}}', json.dumps(invalid_type)):
                    base.write_text(invalid)
                    error(str(base))
                    assert base.read_text() == invalid
            elif number == 2:
                base.symlink_to(root / "missing")
                error()
                assert base.is_symlink() and not base.exists()
            elif number == 3:
                base.mkdir()
                error()
            elif number in (4, 5, 6):
                if number == 5:
                    previous["results"].pop()
                if number == 6:
                    previous["results"][0]["actual"] = "10x10"
                base.write_text(json.dumps(previous))
                error({4: "基準過期", 5: "基準畫面不同", 6: "基準環境不同"}[number])
            elif number == 7:
                out.mkdir()
                alias = root / "alias"
                alias.symlink_to(out)
                base = alias / "ui-check.json"
                error("基準不得是輸出檔")
            elif number == 8:
                out.write_text("file")
                error()
            elif number == 9:
                base.write_text(json.dumps(previous))
                current["results"][0]["violations"][0]["value"] = "11.5pt"
                current["results"][0]["violations"].append(dict(previous["results"][0]["violations"][0], selector="AXStaticText[1]"))
                assert run() == 1 and current["new_violations"] == 1
                assert [i["new"] for i in current["results"][0]["violations"]] == [False, True]
            elif number == 10:
                previous["results"][1]["counts"]["font-size"] = 2
                base.write_text(json.dumps(previous))
                current["results"][1]["counts"]["font-size"] = 3
                assert run() == 1 and current["new_violations"] == 1
                current["results"][1]["counts"]["font-size"] = 1
                assert run() == 0 and current["new_violations"] == 0
                assert "selector" not in json.dumps(current["results"][1]) and "text" not in json.dumps(current["results"][1])
            elif number == 11:
                base.write_text(json.dumps(previous))
                current["results"][0]["candidates"] = [dict(previous["results"][0]["violations"][0], rule=rule) for rule in SOFT]
                assert run() == 0 and current["new_candidates"] == 2 and current["new_violations"] == 0
            print("PASS", name, flush=True)
            passed += 1
        except AssertionError as exc:
            print("FAIL", name, exc, flush=True)
    print(f"COMPARE {passed}/12 passed", flush=True)
    return passed == 12


if __name__ == "__main__":
    mode = sys.argv[2] if len(sys.argv) > 2 else "all"
    gui_ok = gui() if mode != "compare" else True
    compare_ok = comparisons() if mode != "gui" else True
    sys.exit(not (gui_ok and compare_ok))
