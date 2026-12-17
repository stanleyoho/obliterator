# Contributing to Obliterator

Issues and pull requests are welcome.

## Build and test

Requires an Apple silicon (arm64) Mac with macOS 14 or later, a Swift 6 toolchain with `clang` (Xcode or the Apple Command Line Tools; check with `swiftc --version`, it must report Swift 6 or later) and Python 3.11 or later. The `/usr/bin/python3` that ships with macOS (3.9) is too old for the tests.

Run everything (build, Python tests, the 8 Swift test programs, localization checks and release script self-tests) with:

```zsh
scripts/ci.sh
```

To build only the app (`dist/Obliterator.app`):

```zsh
./build-app.sh
```

### Individual checks

Run these from the repository root.

Python tests:

```zsh
python3 -B -m unittest discover -s .
```

Swift test programs. Each line compiles one test program into your temporary folder and runs it:

```zsh
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/MemoryUsage.swift app/LineOptimizer.swift app/tests/LineTests.swift -o "$T/ob-line-tests" && "$T/ob-line-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/MemoryUsage.swift app/LineOptimizer.swift app/tests/MemoryUsageTests.swift -o "$T/ob-memory-tests" && "$T/ob-memory-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/HistoryTests.swift -o "$T/ob-history-tests" && "$T/ob-history-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/EnginePrivacyTests.swift -o "$T/ob-privacy-tests" && "$T/ob-privacy-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/LocalizationTests.swift -o "$T/ob-localization-tests" && "$T/ob-localization-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/SelectionState.swift app/EngineClient.swift app/tests/SelectionTests.swift -o "$T/ob-selection-tests" && "$T/ob-selection-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/EngineSmoke.swift -o "$T/ob-engine-smoke" && "$T/ob-engine-smoke" "$(command -v python3)" "$PWD/app_engine.py"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/BundledEngineSmoke.swift -o "$T/ob-bundled-smoke" && "$T/ob-bundled-smoke" dist/Obliterator.app
```

`EngineSmoke` runs the engine with the `python3` on your `PATH`, which must be 3.11 or later. `BundledEngineSmoke` checks the built app, so run `./build-app.sh` first.

Localization checks:

```zsh
python3 -B app/tests/check_localization.py
python3 -B app/tests/check_localization_selftest.py
```

Release script self-tests:

```zsh
scripts/test-release-scripts.sh
```

## Rules

- **Never test on your real files.** Tests must create synthetic samples in a temporary folder. Tests that write history must set `FILE_CLEANER_HISTORY_DIR` to a temporary folder, so they never touch `~/Library/Application Support/MacFileCleaner/`.
- **Localize every new interface string.** English is the source language: the key in the Swift code is the English text. Add the Traditional Chinese translation to `app/zh-Hant.lproj/Localizable.strings` in the same change, then run the localization checks above. Engine and command-line messages need both an English and a Traditional Chinese entry.
- Add or update tests with your change, and keep `scripts/ci.sh` passing.
- Do not commit `dist/`, scan reports (`--format json` output) or anything that contains your own file paths.
- Open pull requests against `main`. Keep each one focused, and describe what changed and why.

## Releasing

Releases are built by GitHub Actions when you push a tag. The build number is set by the workflow. Test with a release candidate first.

1. Write the release notes in `CHANGELOG.md` under `## [X.Y.Z] - Unreleased`, and merge them to `main`.
2. Push a release candidate tag from `main`: `git tag vX.Y.Z-rc.1 && git push origin vX.Y.Z-rc.1`. The workflow publishes a GitHub pre-release with `Obliterator-X.Y.Z-rc.1.dmg` and its `.sha256` file.
3. Download the pre-release DMG and its `.sha256` file, run `shasum -a 256 -c Obliterator-X.Y.Z-rc.1.dmg.sha256` (it must print `OK`), install it and do the first launch as the README describes. If the test finds a problem, fix it and push `-rc.2`.
4. Set the date: change the heading to `## [X.Y.Z] - YYYY-MM-DD` and merge it. An official release fails on an undated heading.
5. Push the official tag from `main`: `git tag vX.Y.Z && git push origin vX.Y.Z`.

`scripts/release-notes.sh <tag>` prints the notes the workflow uses, so you can check the CHANGELOG section before you push a tag.

## Reporting security problems

Do not use public issues. See [SECURITY.md](SECURITY.md).
