#!/bin/bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
# shellcheck source=scripts/release-common.sh
source scripts/release-common.sh
parse_build_options "$@"
[ -n "$version" ] || release_error "--version is required"

plist_buddy=/usr/libexec/PlistBuddy
if [ -z "$build" ]; then
    build="$("$plist_buddy" -c 'Print :CFBundleVersion' app/Info.plist)"
    [[ "$build" =~ ^[1-9][0-9]{0,8}$ ]] ||
        release_error "CFBundleVersion requires a positive integer of up to 9 digits"
fi

# Build distributable permissions regardless of the caller's umask.
umask 022
mkdir -p dist
rm -f -- dist/Obliterator-*.dmg dist/Obliterator-*.dmg.sha256
./build-app.sh --version "$version" --build "$build"

app=dist/Obliterator.app
plist="$app/Contents/Info.plist"
[ "$("$plist_buddy" -c 'Print :CFBundleShortVersionString' "$plist")" = "${version%%-rc.*}" ] ||
    release_error "unexpected bundled CFBundleShortVersionString"
[ "$("$plist_buddy" -c 'Print :CFBundleVersion' "$plist")" = "$build" ] ||
    release_error "unexpected bundled CFBundleVersion"
[ "$(lipo -archs "$app/Contents/MacOS/FileCleaner")" = arm64 ] ||
    release_error "FileCleaner must contain exactly the arm64 architecture"
codesign --verify --deep --strict "$app"

dmg="Obliterator-$version.dmg"
scratch="$(mktemp -d dist/.package.XXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
stage="$scratch/image"
mkdir "$stage"
ditto "$app" "$stage/Obliterator.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname Obliterator -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$scratch/$dmg"
(
    cd "$scratch"
    shasum -a 256 "$dmg" > "$dmg.sha256"
)
mv -- "$scratch/$dmg" "dist/$dmg"
if ! mv -- "$scratch/$dmg.sha256" "dist/$dmg.sha256"; then
    rm -f -- "dist/$dmg"
    exit 1
fi
printf 'Packaged dist/%s and dist/%s.sha256\n' "$dmg" "$dmg"
