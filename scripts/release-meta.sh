#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
# shellcheck source=scripts/release-common.sh
source scripts/release-common.sh
[ "$#" -eq 2 ] || release_error "expected a tag and run number"
version="${1#v}"
if [[ "$1" != v* ]] || ! valid_release_version "$version"; then
    release_error "tag requires vX.Y.Z or vX.Y.Z-rc.N"
fi
[[ "$2" =~ ^[0-9]*[1-9][0-9]*$ ]] || release_error "run number must be a positive integer"

# Add the offset in decimal without interpreting leading zeros as octal or overflowing.
digits="${2#"${2%%[!0]*}"}"
carry=6
suffix=""
while [ "$carry" -ne 0 ] && [ -n "$digits" ]; do
    digit="${digits: -1}"
    digits="${digits%?}"
    sum=$((digit + carry))
    suffix="$((sum % 10))$suffix"
    carry=$((sum / 10))
done
if [ "$carry" -ne 0 ]; then
    suffix="$carry$suffix"
fi
build="$digits$suffix"
[[ "$build" =~ ^[1-9][0-9]{0,8}$ ]] ||
    release_error "build number exceeds 9 digits after adding the run offset"

prerelease=false
make_latest=true
if [[ "$version" == *-rc.* ]]; then
    prerelease=true
    make_latest=false
fi
printf 'version=%s\nprerelease=%s\nmake_latest=%s\nbuild=%s\n' \
    "$version" "$prerelease" "$make_latest" "$build"
