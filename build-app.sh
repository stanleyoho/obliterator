#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/release-common.sh
source "$project/scripts/release-common.sh"
parse_build_options "$@"

if [ "$(uname -m)" != arm64 ]; then
    printf '%s\n' "Obliterator requires an arm64 build host." >&2
    exit 1
fi

source "$project/runtime/python.env"
read -r expected_sha256 locked_tarball < "$project/runtime/python.sha256"
if [[ "$locked_tarball" != "$PYTHON_TARBALL" || ! "$expected_sha256" =~ ^[a-f0-9]{64}$ ]]; then
    printf '%s\n' "Invalid Python runtime sha256 lock." >&2
    exit 1
fi

verify_runtime() {
    local checksum
    checksum="$(/usr/bin/shasum -a 256 < "$1")" || return 1
    if [ "${checksum%% *}" != "$expected_sha256" ]; then
        printf 'Python runtime sha256 mismatch: %s\n' "$1" >&2
        return 1
    fi
}

cache="${OBLITERATOR_RUNTIME_CACHE:-$HOME/Library/Caches/obliterator-build}"
archive="$cache/$PYTHON_TARBALL"
download=""
scratch=""
cleanup() {
    if [ -n "$download" ]; then
        rm -f -- "$download"
    fi
    if [ -n "$scratch" ]; then
        rm -rf -- "$scratch"
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [ -L "$archive" ]; then
    printf 'Python runtime cache entry is a symbolic link: %s\n' "$archive" >&2
    exit 1
elif [ -f "$archive" ]; then
    verify_runtime "$archive"
elif [ -e "$archive" ]; then
    printf 'Python runtime cache entry is not a regular file: %s\n' "$archive" >&2
    exit 1
else
    mkdir -p -- "$cache"
    download="$(mktemp "$cache/.$PYTHON_TARBALL.XXXXXX")"
    /usr/bin/curl --disable --fail --location --silent --show-error --output "$download" \
        "${OBLITERATOR_RUNTIME_URL:-$PYTHON_URL}"
    verify_runtime "$download"
    mv -- "$download" "$archive"
    download=""
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/file-cleaner-build.XXXXXX")"
export TMPDIR="$scratch"
bundle="$scratch/Obliterator.app"
dist="$project/dist"
resources="$bundle/Contents/Resources"
binaries="$bundle/Contents/MacOS"
swift_cache="$scratch/SwiftCache"
target="arm64-apple-macosx14.0"
python_minor="${PYTHON_VERSION%.*}"
python_path="Resources/python/bin/python$python_minor"
interpreter="$bundle/Contents/$python_path"

mkdir -p "$resources" "$binaries" "$swift_cache"
# Select the interpreter and standard library, excluding the SDK and other tools.
tar -xzf "$archive" -C "$resources" "python/bin/python$python_minor" "python/lib/python$python_minor"
stdlib="$resources/python/lib/python$python_minor"
rm -rf -- "$stdlib"/{ensurepip,idlelib,tkinter,turtle.py,turtledemo,site-packages} \
    "$stdlib"/config-* "$stdlib"/lib-dynload/_tkinter*.so

# Populate portable bytecode before signing, including for direct CLI invocations.
"$interpreter" -I -B -m compileall -q -f -s "$stdlib" "$stdlib"

plist="$bundle/Contents/Info.plist"
cp "$project/app/Info.plist" "$plist"
if [ -n "$version" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version%%-rc.*}" "$plist"
fi
if [ -n "$build" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build" "$plist"
fi
cp -R "$project"/app/*.lproj "$resources/"
/usr/libexec/PlistBuddy -c "Add :ObliteratorPythonPath string $python_path" "$plist"
cp "$project/THIRD-PARTY-NOTICES.md" "$resources/"
cp "$project/cleaner.py" "$project/ai_audit.py" "$project/app_engine.py" "$resources/"
/usr/bin/clang -target "$target" -fobjc-arc -Wall -Wextra -Werror \
    -framework Foundation "$project/trash.m" -o "$binaries/file-cleaner-trash"
/usr/bin/swiftc -target "$target" -swift-version 6 -O -module-cache-path "$swift_cache" \
    "$project"/app/*.swift -o "$binaries/FileCleaner"

/usr/bin/swiftc -target "$target" -module-cache-path "$swift_cache" \
    "$project/app/assets/MakeIcon.swift" -o "$scratch/make-icon"
"$scratch/make-icon" "$scratch/icon.png"
# ICNS stores the 1024 x 1024 PNG in its standard ic10 representation.
"$interpreter" -I -B - "$scratch/icon.png" "$resources/ObliteratorIris.icns" <<'PYICON'
from pathlib import Path
import struct
import sys

png = Path(sys.argv[1]).read_bytes()
image = struct.pack(">4sI", b"ic10", len(png) + 8) + png
Path(sys.argv[2]).write_bytes(struct.pack(">4sI", b"icns", len(image) + 8) + image)
PYICON
/usr/bin/codesign --force --sign - "$interpreter"
for extension in "$stdlib"/lib-dynload/*.so; do
    /usr/bin/codesign --force --sign - "$extension"
done
/usr/bin/codesign --force --sign - "$binaries/FileCleaner"
/usr/bin/codesign --force --sign - --identifier com.stanley.file-cleaner.trash "$binaries/file-cleaner-trash"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict --deep "$bundle"

mkdir -p "$dist"
output="$dist/Obliterator.app"
# Replace the bundle rather than merging stale resources into the release.
previous="$scratch/previous.app"
if [ -e "$output" ]; then
    mv "$output" "$previous"
fi
if ! mv "$bundle" "$output"; then
    if [ -e "$previous" ]; then
        mv "$previous" "$output"
    fi
    exit 1
fi
/usr/bin/codesign --verify --strict --deep "$output"
printf '%s\n' "$output"
