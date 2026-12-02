#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM

total=0
passed=0
stdout="$scratch/stdout"
stderr="$scratch/stderr"
changelog="$scratch/CHANGELOG.md"
export CHANGELOG_FILE="$changelog"

record() {
    total=$((total + 1))
    if [ "$2" -eq 0 ]; then
        passed=$((passed + 1))
    else
        printf 'FAIL: %s\n' "$1" >&2
        cat "$stdout" "$stderr" >&2
    fi
}

reject() {
    if "$@" > "$stdout" 2> "$stderr"; then
        return 1
    fi
    [ ! -s "$stdout" ] && [ -s "$stderr" ]
}

expect_rejection() {
    local name="$1" result=0
    shift
    reject "$@" || result=1
    record "$name" "$result"
}

expect_notes() {
    local name="$1" version="$2" expected="$3" notice="$4" result=0
    if ! scripts/release-notes.sh "$version" > "$stdout" 2> "$stderr" ||
        ! grep -Fxq -- "$expected" "$stdout" ||
        ! grep -Fq 'ad-hoc signed' "$stdout" ||
        ! grep -Fq 'https://github.com/stanleyoho/obliterator#first-launch' "$stdout" ||
        ! grep -Fq '.sha256' "$stdout" ||
        { [ "$notice" = rc ] && ! grep -Fq 'pre-release' "$stdout"; } ||
        { [ "$notice" = stable ] && grep -Fq 'pre-release' "$stdout"; }; then
        result=1
    fi
    record "$name" "$result"
}

expect_notes_boundary() {
    local name="$1" forbidden="$2" result=0
    if ! scripts/release-notes.sh v1.0.0 > "$stdout" 2> "$stderr" ||
        ! grep -Fxq -- '- This release.' "$stdout" ||
        grep -Fq -- "$forbidden" "$stdout"; then
        result=1
    fi
    record "$name" "$result"
}

expect_meta() {
    local tag="$1" run="$2" version="$3" prerelease="$4" latest="$5" build="$6" result=0
    printf 'version=%s\nprerelease=%s\nmake_latest=%s\nbuild=%s\n' \
        "$version" "$prerelease" "$latest" "$build" > "$scratch/expected"
    if ! scripts/release-meta.sh "$tag" "$run" > "$stdout" 2> "$stderr" ||
        ! cmp -s "$scratch/expected" "$stdout"; then
        result=1
    fi
    record "release-meta $tag $run" "$result"
}

dist_listing() {
    if [ -d dist ]; then
        LC_ALL=C ls -la dist
    else
        printf 'dist absent\n'
    fi
}

# Detect entry into the build even if bad input unexpectedly passes validation.
mkdir "$scratch/bin"
export BUILD_TEST_MARKER="$scratch/entered-build"
cat > "$scratch/bin/uname" <<'FAKE_UNAME'
#!/bin/bash
touch "$BUILD_TEST_MARKER"
exit 1
FAKE_UNAME
chmod +x "$scratch/bin/uname"

expect_bad_build_options() {
    local script="$1" name="$2" result=0
    shift 2
    dist_listing > "$scratch/before"
    rm -f -- "$BUILD_TEST_MARKER"
    if ! PATH="$scratch/bin:$PATH" reject "$script" "$@"; then
        result=1
    fi
    dist_listing > "$scratch/after"
    if [ -e "$BUILD_TEST_MARKER" ] || ! cmp -s "$scratch/before" "$scratch/after"; then
        result=1
    fi
    record "$script: $name" "$result"
}

printf '## [1.0.0] - Unreleased\n\n- This release.\n' > "$changelog"
expect_notes "release-notes RC accepts Unreleased" v1.0.0-rc.1 '- This release.' rc
expect_rejection "release-notes stable rejects Unreleased" scripts/release-notes.sh v1.0.0
printf '## [1.0.0] - upcoming\n\n- This release.\n' > "$changelog"
expect_rejection "release-notes RC rejects invalid heading" scripts/release-notes.sh v1.0.0-rc.1
printf '## [1.0.0] - 2026-12-31\n\n- This release.\n' > "$changelog"
expect_notes "release-notes stable accepts dated heading" 1.0.0 '- This release.' stable
expect_notes "release-notes RC accepts dated heading" 1.0.0-rc.1 '- This release.' rc
release_notes="$PWD/scripts/release-notes.sh"
cp "$changelog" "$scratch/CL.md"
relative_notes_result=0
if ! (cd "$scratch" && CHANGELOG_FILE=CL.md "$release_notes" v1.0.0) > "$stdout" 2> "$stderr" ||
    ! grep -Fxq -- '- This release.' "$stdout"; then
    relative_notes_result=1
fi
record "release-notes resolves relative CHANGELOG_FILE from caller directory" "$relative_notes_result"

for version in 0.9.0 1.0.0.1 11.0.0; do
    printf '## [%s] - 2026-12-31\n\n- Different release.\n' "$version" > "$changelog"
    expect_rejection "release-notes does not match $version" scripts/release-notes.sh v1.0.0
done
printf '## [1.0.0] - 2026-12-31\n\n \t\n' > "$changelog"
expect_rejection "release-notes empty section" scripts/release-notes.sh v1.0.0
rm -- "$changelog"
expect_rejection "release-notes missing file" scripts/release-notes.sh v1.0.0
printf '## [1.0.0] - 2026-12-31\n\n- This release.\n' > "$changelog"
if [ "$EUID" -eq 0 ]; then
    printf 'SKIP: release-notes unreadable file (root can read mode 000)\n'
else
    chmod 000 "$changelog"
    expect_rejection "release-notes unreadable file" scripts/release-notes.sh v1.0.0
    chmod 600 "$changelog"
fi
printf '\n## [0.9.0] - 2026-11-01\n\n- Older release.\n' >> "$changelog"
expect_notes_boundary "release-notes ends before next section" '- Older release.'
printf '## [1.0.0] - 2026-12-31\n\n- This release.\n\n[1.0.0]: https://example.com/release\n' > "$changelog"
expect_notes_boundary "release-notes ends before link definitions" '[1.0.0]:'
for version in 1.0 v1.0.0-beta.1 1.0.0-rc. '' 'v1.0.0; rm -rf x'; do
    expect_rejection "release-notes invalid argument '$version'" scripts/release-notes.sh "$version"
done

expect_meta v1.0.0-rc.1 3 1.0.0-rc.1 true false 9
expect_meta v1.0.0 4 1.0.0 false true 10
expect_meta v1.0.0 0099 1.0.0 false true 105
expect_meta v1.0.0 999999993 1.0.0 false true 999999999
expect_rejection "release-meta rejects ten-digit build" scripts/release-meta.sh v1.0.0 999999994
for tag in 1.0.0 v1.0 v1.0.0-beta.1; do
    expect_rejection "release-meta invalid tag '$tag'" scripts/release-meta.sh "$tag" 4
done
for run in 0 -1 abc ''; do
    expect_rejection "release-meta invalid run '$run'" scripts/release-meta.sh v1.0.0 "$run"
done

for script in ./build-app.sh scripts/package.sh; do
    expect_bad_build_options "$script" 'invalid version' --version 1.0
    expect_bad_build_options "$script" 'invalid build' --version 1.0.0 --build 0
    expect_bad_build_options "$script" 'missing version value' --version
    expect_bad_build_options "$script" 'missing build value' --version 1.0.0 --build
    expect_bad_build_options "$script" 'unknown argument' --version 1.0.0 --bogus
done
expect_bad_build_options scripts/package.sh 'required version omitted' --build 7

printf '%s/%s release script cases passed\n' "$passed" "$total"
[ "$passed" -eq "$total" ]
