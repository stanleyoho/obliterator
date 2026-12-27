#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ui-check.XXXXXX")
pid=
cleanup() {
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    rm -rf "$scratch"
}
trap 'cleanup' EXIT
trap 'exit 1' INT TERM HUP
export TMPDIR="$scratch/tmp"
mkdir "$TMPDIR"
tool="$PWD/scripts/ui-check/ui-check.sh"
failed=0
record() { echo "AC$1 rc=$2 ${*:3}"; if [[ $2 != 0 ]]; then failed=1; fi; }
rc=0
scripts/ci.sh || rc=$?
shellcheck scripts/ui-check/*.sh || rc=$?
record 1 "$rc"
rc=0
"$tool" selftest > "$scratch/selftest.log" 2>&1 || rc=$?
cat "$scratch/selftest.log"
if grep -q 'GUI 13/13 passed' "$scratch/selftest.log"; then record 2 0 '13/13 passed'; else record 2 1 "$rc"; fi
if grep -q 'COMPARE 12/12 passed' "$scratch/selftest.log"; then record 3 0 '12/12 passed'; else record 3 1 "$rc"; fi
export UI_CHECK_OUT="$scratch/output" UI_CHECK_BASELINE="$scratch/base.json"
expect() {
    local name=$1 wanted=$2
    shift 2
    local status=0
    "$@" > "$scratch/parameters.log" 2>&1 || status=$?
    cat "$scratch/parameters.log"
    if [[ $status == "$wanted" ]]; then record 4 0 "$name status=$status"; else record 4 1 "$name status=$status"; fi
}
expect no-command 2 "$tool"
expect unknown 2 "$tool" nope
expect missing-out 2 env -u UI_CHECK_OUT "$tool" check
expect missing-base 2 env -u UI_CHECK_BASELINE "$tool" check
echo original > "$UI_CHECK_BASELINE"
before=$(md5 -q "$UI_CHECK_BASELINE")
expect existing 1 "$tool" baseline e94feb7
[[ $(md5 -q "$UI_CHECK_BASELINE") == "$before" ]] || record 4 1 changed
rm "$UI_CHECK_BASELINE"
ln -s "$scratch/missing" "$UI_CHECK_BASELINE"
expect dangling 1 "$tool" baseline e94feb7
[[ -L $UI_CHECK_BASELINE && ! -e $UI_CHECK_BASELINE ]] || record 4 1 changed
rm "$UI_CHECK_BASELINE"
expect invalid-sha 1 "$tool" baseline 0000000000000000000000000000000000000000
cp /bin/sleep "$scratch/FileCleaner"
codesign --force --sign - "$scratch/FileCleaner"
"$scratch/FileCleaner" 120 &
pid=$!
for _ in {1..30}; do
    if pgrep -x FileCleaner >/dev/null; then break; fi
    sleep 0.1
done
concurrent_out="$scratch/concurrent-output"
expect concurrent 1 env UI_CHECK_OUT="$concurrent_out" "$tool" check
if [[ ! -e $concurrent_out && ! -L $concurrent_out ]]; then record 4 0 out_created=0; else record 4 1 out_created=1; fi
if kill -0 "$pid" && grep -q 'FileCleaner 已在執行' "$scratch/parameters.log"; then record 4 0 concurrent-alive; else record 4 1 concurrent-alive; fi
kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
pid=
/usr/bin/python3 -I -B - "$tool" "$TMPDIR" <<'PY' || failed=1
import os, signal, subprocess, sys, time
from pathlib import Path
tool, tmp = sys.argv[1:]
with subprocess.Popen([tool, "check"], start_new_session=True) as process:
    deadline = time.monotonic() + 180
    sent = False
    while time.monotonic() < deadline and process.poll() is None:
        if subprocess.run(["pgrep", "-x", "FileCleaner"], stdout=subprocess.DEVNULL).returncode == 0:
            process.send_signal(signal.SIGINT)
            sent = True
            break
        time.sleep(.25)
    try:
        rc = process.wait(timeout=15)
    except subprocess.TimeoutExpired:
        process.terminate()
        rc = process.wait()
    alive = subprocess.run(["pgrep", "-x", "FileCleaner"], stdout=subprocess.DEVNULL).returncode == 0
    remaining = len(list(Path(tmp).iterdir()))
    ok = sent and rc != 0 and not alive and remaining == 0
    print(f"AC4 rc={int(not ok)} interrupt status={rc} alive={alive} remaining={remaining} sent={sent}")
    sys.exit(not ok)
PY
rc=0
"$tool" baseline e94feb7 > "$scratch/baseline.log" 2>&1 || rc=$?
cat "$scratch/baseline.log"
record 5 "$rc" baseline
if [[ $rc == 0 ]]; then
    rc=0
    "$tool" check > "$scratch/check.log" 2>&1 || rc=$?
    cat "$scratch/check.log"
    record 5 "$rc" check
    /usr/bin/python3 -I -B - "$scratch" <<'PY' || failed=1
import json, os, re, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
out = Path(os.environ["UI_CHECK_OUT"])
base = json.loads(Path(os.environ["UI_CHECK_BASELINE"]).read_text())
data = json.loads((out / "ui-check.json").read_text())
rows = data["results"]
line = [r for r in rows if r["route"] == "line"]
other = [r for r in rows if r["route"] != "line"]
missing = size_mismatch = 0
for row in other:
    image = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(out / row["screenshot"])], capture_output=True, text=True)
    pixels = re.findall(r"pixel(?:Width|Height): (\d+)", image.stdout)
    if image.returncode != 0 or len(pixels) != 2:
        missing += 1
        continue
    width, height = map(int, row["actual"].split("x"))
    pixel_width, pixel_height = map(int, pixels)
    scale = round(pixel_width / width)
    if scale < 1 or abs(pixel_width - width * scale) > 2 or abs(pixel_height - height * scale) > 2:
        size_mismatch += 1
line_png = sum("line" in p.name.lower() for p in root.rglob("*.png"))
line_text = 0
segments = 0
for log in ("baseline.log", "check.log"):
    active = False
    for entry in (root / log).read_text().splitlines():
        if entry == "line measurement begin":
            active = True
            segments += 1
        elif entry == "line measurement end":
            active = False
        elif active:
            line_text += 1
ok = (len(rows) == 19 and len(line) == 3 and missing == size_mismatch == line_png == line_text == data["new_violations"] == 0 and segments == 6
      and all(r["actual"] for r in rows) and all(r["screenshot"] is None and not r["violations"] and not r["candidates"] and len(r["counts"]) == 4 for r in line)
      and sum(r["route"] == "history" for r in rows) == 3 and sum(r["route"] == "settings" and bool(r["actual"]) and bool(r["screenshot"]) for r in rows) == 1 and base["head_sha"] == subprocess.check_output(["git","rev-parse","e94feb7"],text=True).strip()
      and data["viewports"] == ["950x580","1160x760","1440x900"] and "建立基準" in (root / "baseline.log").read_text())
print(f"AC5 rc={int(not ok)} results={len(rows)} new_violations={data['new_violations']} missing_png={missing} line_png={line_png} line_text={line_text} size_mismatch={size_mismatch}")
sys.exit(not ok)
PY
    mkdir "$scratch/variant"
    git archive HEAD | tar -xf - -C "$scratch/variant"
    /usr/bin/python3 -I -B - "$scratch/variant/app/ContentView.swift" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
old = 'Text((model.category ?? .all).title).font(.title.bold())'
new = 'Text((model.category ?? .all).title).font(.system(size: 11))'
print("AC6 before", s.count(old))
assert s.count(old) == 1
s = s.replace(old, new)
print("AC6 after", s.count(new))
p.write_text(s)
PY
    rc=0
    UI_CHECK_HEAD_SHA="$(git rev-parse HEAD)" UI_CHECK_OUT="$scratch/mutated" "$scratch/variant/scripts/ui-check/ui-check.sh" check > "$scratch/variant.log" 2>&1 || rc=$?
    cat "$scratch/variant.log"
    if [[ $rc == 1 ]]; then
        /usr/bin/python3 -I -B - "$scratch/mutated/ui-check.json" "$scratch/variant.log" <<'PY' || failed=1
import json, sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text())
log = Path(sys.argv[2]).read_text()
issues = [(r, i) for r in data["results"] for i in r["violations"] if i["new"]]
ok = bool(issues) and len(issues) == data["new_violations"] and all(r["route"] in ("home","scan") and i["rule"] == "font-size" and i["value"] == "11pt" and i["selector"] in log for r,i in issues)
print(f"AC6 rc={int(not ok)} new_violations={data['new_violations']}")
sys.exit(not ok)
PY
    else record 6 1 "status=$rc"; fi
else record 6 1 'missing baseline'; fi
rc=0
scripts/ui-check/mutants.sh || rc=$?
record 7 "$rc"
rc=0
/usr/bin/python3 -I -B - "$tool" "$scratch" <<'PY2' || rc=$?
import os, shutil, subprocess, sys, time
from pathlib import Path
tool, scratch = sys.argv[1:]
root = Path(scratch)
screenshot = root / "launch-scan.png"
log = root / "launch.log"
with log.open("w") as stream:
    process = subprocess.Popen([tool, "launch", "en"], stdout=stream, stderr=subprocess.STDOUT, start_new_session=True)
    home = None
    try:
        deadline = time.monotonic() + 180
        while time.monotonic() < deadline and process.poll() is None:
            for entry in log.read_text().splitlines():
                if entry.endswith("/home") and Path(entry).is_dir():
                    home = Path(entry)
                    break
            if home is not None:
                break
            time.sleep(.25)
        assert home is not None, log.read_text()
        child = ""
        while time.monotonic() < deadline:
            found = subprocess.run(["pgrep", "-P", str(process.pid), "-x", "FileCleaner"], capture_output=True, text=True)
            if found.returncode == 0 and found.stdout.strip():
                child = found.stdout.strip()
                break
            time.sleep(.25)
        assert child, "FileCleaner PID not ready"
        probe = str(home.parent / "probe")
        def action(name, *args):
            subprocess.run([probe, name, child, *args], check=True)
        action("press", "start-scan")
        action("press", "pick-sample-footage.mov")
        action("press", "pick-sample-installer.dmg")
        (root / "ui-check").mkdir(exist_ok=True)
        action("measure", "scan", "en", "1160x760", str(root / "walk.json"), str(root))
        shutil.copyfile(root / "ui-check/scan-en-1160x760.png", screenshot)
        action("quit")
        assert process.wait(timeout=15) == 0
        assert not home.exists()
        if os.environ.get("UI_CHECK_WALK_OUT"):
            walk_out = Path(os.environ["UI_CHECK_WALK_OUT"])
            walk_out.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(screenshot, walk_out / screenshot.name)
            screenshot = walk_out / screenshot.name
        print(f"AC9 rc=0 Start Scan; sample-footage.mov; sample-installer.dmg; screenshot={screenshot}; home_exists={home.exists()}")
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=15)
PY2
if [[ $rc != 0 ]]; then record 9 "$rc" 'launch walkthrough failed'; fi
if [[ $failed == 0 ]]; then echo "verify: ok"; else echo "verify: fail"; fi
cleanup
trap - EXIT
exit "$failed"
