#!/bin/bash
set -euo pipefail

case "${CHANGELOG_FILE:-}" in
    '') changelog=CHANGELOG.md ;;
    /*) changelog="$CHANGELOG_FILE" ;;
    *) changelog="$PWD/$CHANGELOG_FILE" ;;
esac

cd -- "$(dirname -- "$0")/.."
# shellcheck source=scripts/release-common.sh
source scripts/release-common.sh
[ "$#" -eq 1 ] || release_error "expected one release version (optional v prefix)"
version="${1#v}"
valid_release_version "$version" || release_error "expected X.Y.Z or X.Y.Z-rc.N, got '$1'"

[ -f "$changelog" ] && [ -r "$changelog" ] ||
    release_error "cannot read CHANGELOG file: $changelog"

base="${version%%-rc.*}"
marker="## [$base]"
section="$(awk -v marker="$marker" '
    { sub(/\r$/, "") }
    found && (/^## \[/ || /^\[[^]]+\]: https?:\/\//) { exit }
    found {
        if ($0 ~ /^[[:space:]]*$/) {
            if (started) blanks = blanks $0 "\n"
        } else {
            printf "%s%s\n", blanks, $0
            started = 1
            blanks = ""
        }
        next
    }
    $0 == marker || index($0, marker " ") == 1 {
        print
        found = 1
    }
' < "$changelog")" || release_error "cannot read CHANGELOG file: $changelog"
[ -n "$section" ] || release_error "missing CHANGELOG section for $base"

heading="${section%%$'\n'*}"
date_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
date="${heading#"$marker - "}"
if ! [[ "$date" =~ $date_pattern ]] &&
    ! { [ "$version" != "$base" ] && [ "$date" = Unreleased ]; }; then
    release_error "invalid CHANGELOG heading for $base: $heading"
fi

[ "$section" != "$heading" ] || release_error "empty CHANGELOG section for $base"
printf '%s\n' "${section#*$'\n'}"
if [ "$version" != "$base" ]; then
    printf '\n**This is a pre-release build for testing.** For everyday use, download the latest stable release.\n'
fi
cat <<'NOTICE'

---

This app is ad-hoc signed and has not been notarized by Apple. See [First launch](https://github.com/stanleyoho/obliterator#first-launch) for opening it the first time. Verify your download with the accompanying .sha256 file.
NOTICE
