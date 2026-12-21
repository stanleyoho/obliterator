#!/bin/bash
set -euo pipefail
project=$(cd "$(dirname "$0")/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ui-check.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
for mutant in m1 m2 m3 m4 m5 m6; do
    mkdir "$scratch/$mutant"
    git -C "$project" archive HEAD scripts/ui-check | tar -xf - -C "$scratch/$mutant"
    dir="$scratch/$mutant/scripts/ui-check"
    /usr/bin/python3 -I -B - "$dir" "$mutant" <<'PY'
import sys
from pathlib import Path
directory, mutant = Path(sys.argv[1]), sys.argv[2]
file, old, new = {
    "m1": ("Probe.swift", "points < 12", "points < 11"),
    "m2": ("Probe.swift", "!exceptions.contains(where: { abs($0 - points) <= 0.01 })", "exceptions.count >= 0"),
    "m3": ("Probe.swift", "if scroll == nil {", "if true {"),
    "m4": ("compare.py", 'issue["rule"], issue["selector"]', 'issue["rule"], issue["selector"], issue["value"]'),
    "m5": ("compare.py", "candidates += 1", "violations += 1"),
    "m6": ("compare.py", 'max(0, result["counts"][rule] - old[key]["counts"][rule])', 'abs(result["counts"][rule] - old[key]["counts"][rule])'),
}[mutant]
path = directory / file
source = path.read_text()
assert source.count(old) > 0
print(mutant, "before", source.count(old))
source = source.replace(old, new)
print(mutant, "after", source.count(old))
path.write_text(source)
PY
    mode=compare
    if [[ $mutant =~ ^m[123]$ ]]; then
        mode=gui
        swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/cache" "$dir/Probe.swift" -o "$dir/probe"
        swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/cache" "$dir/Fixture.swift" -o "$dir/UICheckFixture"
    fi
    if /usr/bin/python3 -I -B "$dir/selftest.py" "$dir" "$mode"; then
        echo "$mutant caught=False"
        exit 1
    else
        echo "$mutant caught=True"
    fi
done
