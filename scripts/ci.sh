#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
./build-app.sh
app="$PWD/dist/Obliterator.app"
python_path="$(/usr/libexec/PlistBuddy -c 'Print :ObliteratorPythonPath' "$app/Contents/Info.plist")"
PY="$app/Contents/$python_path"
"$PY" -B -m unittest discover -s .

scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

swiftc -swift-version 6 app/MemoryUsage.swift app/LineOptimizer.swift app/tests/LineTests.swift -o "$scratch/LineTests"
"$scratch/LineTests"

swiftc -swift-version 6 app/MemoryUsage.swift app/LineOptimizer.swift app/tests/MemoryUsageTests.swift -o "$scratch/MemoryUsageTests"
"$scratch/MemoryUsageTests"

swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/HistoryTests.swift -o "$scratch/HistoryTests"
"$scratch/HistoryTests"

swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/EnginePrivacyTests.swift -o "$scratch/EnginePrivacyTests"
"$scratch/EnginePrivacyTests"

swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/LocalizationTests.swift -o "$scratch/LocalizationTests"
"$scratch/LocalizationTests"
printf 'LocalizationTests OK\n'

swiftc -swift-version 6 app/UpdateChecker.swift app/tests/UpdateCheckerTests.swift -o "$scratch/UpdateCheckerTests"
"$scratch/UpdateCheckerTests"

swiftc -swift-version 6 app/SelectionState.swift app/EngineClient.swift app/tests/SelectionTests.swift -o "$scratch/SelectionTests"
"$scratch/SelectionTests"

swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/EngineSmoke.swift -o "$scratch/EngineSmoke"
"$scratch/EngineSmoke" "$PY" "$PWD/app_engine.py"

swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/BundledEngineSmoke.swift -o "$scratch/BundledEngineSmoke"
"$scratch/BundledEngineSmoke" dist/Obliterator.app

"$PY" -B app/tests/check_localization.py
"$PY" -B app/tests/check_localization_selftest.py
scripts/test-release-scripts.sh

status="$(git status --short)"
if [ -n "$status" ]; then
    printf 'CI requires a clean worktree:\n%s\n' "$status" >&2
    exit 1
fi
