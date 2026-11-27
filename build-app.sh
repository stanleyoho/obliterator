#!/bin/bash
set -euo pipefail

project="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
interpreter="${CLEANER_PYTHON:-$(command -v python3)}"
"$interpreter" -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else "Python 3.11+ is required")'
scratch="$(mktemp -d "${TMPDIR:-/tmp}/file-cleaner-build.XXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
bundle="$scratch/Obliterator.app"
dist="$project/dist"
resources="$bundle/Contents/Resources"
binaries="$bundle/Contents/MacOS"
swift_cache="$scratch/SwiftCache"
target="$(uname -m)-apple-macosx14.0"

mkdir -p "$resources" "$binaries" "$dist" "$swift_cache"
cp "$project/app/Info.plist" "$bundle/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CleanerPythonPath $interpreter" "$bundle/Contents/Info.plist"
cp "$project/cleaner.py" "$project/ai_audit.py" "$project/app_engine.py" "$resources/"
MACOSX_DEPLOYMENT_TARGET=14.0 /usr/bin/clang -fobjc-arc -Wall -Wextra -Werror \
    -framework Foundation "$project/trash.m" -o "$binaries/file-cleaner-trash"
/usr/bin/swiftc -target "$target" -swift-version 6 -O -module-cache-path "$swift_cache" \
    "$project"/app/*.swift -o "$binaries/FileCleaner"

/usr/bin/swiftc -target "$target" -module-cache-path "$swift_cache" \
    "$project/app/assets/MakeIcon.swift" -o "$scratch/make-icon"
"$scratch/make-icon" "$scratch/icon.png"
# ICNS stores the 1024 x 1024 PNG in its standard ic10 representation.
"$interpreter" -I - "$scratch/icon.png" "$resources/ObliteratorIris.icns" <<'PYICON'
from pathlib import Path
import struct
import sys

png = Path(sys.argv[1]).read_bytes()
image = struct.pack(">4sI", b"ic10", len(png) + 8) + png
Path(sys.argv[2]).write_bytes(struct.pack(">4sI", b"icns", len(image) + 8) + image)
PYICON
/usr/bin/codesign --force --sign - --identifier com.stanley.file-cleaner.trash "$binaries/file-cleaner-trash"
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict --deep "$bundle"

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
