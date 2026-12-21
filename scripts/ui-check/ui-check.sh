#!/bin/bash
set -euo pipefail
umask 077
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
project=$(cd "$here/../.." && pwd)
usage() { echo "usage: ui-check.sh check | baseline <sha> | selftest | launch [en|zh-Hant]" >&2; exit 2; }
command=${1:-}
case "$command" in
    check) [[ $# == 1 && -n ${UI_CHECK_OUT:-} && -n ${UI_CHECK_BASELINE:-} ]] || usage ;;
    baseline) [[ $# == 2 && -n ${UI_CHECK_BASELINE:-} ]] || usage ;;
    selftest) [[ $# == 1 ]] || usage ;;
    launch) [[ $# -le 2 && ${2:-en} =~ ^(en|zh-Hant)$ ]] || usage ;;
    *) usage ;;
esac
start=$(date +%s)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ui-check.XXXXXX")
pid=
child=
stop() {
    if [[ -n $pid ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        pid=
    fi
}
cleanup() {
    if [[ -n $child ]]; then
        kill -TERM "$child" 2>/dev/null || true
        wait "$child" 2>/dev/null || true
    fi
    stop
    rm -rf "$scratch"
}
trap 'cleanup' EXIT
trap 'exit 1' INT TERM HUP
export TMPDIR="$scratch"
if [[ $command == baseline ]]; then
    [[ ! -e $UI_CHECK_BASELINE && ! -L $UI_CHECK_BASELINE ]] || { echo "基準已存在: $UI_CHECK_BASELINE" >&2; exit 1; }
    sha=$(git -C "$project" rev-parse --verify "$2^{commit}") || { echo "找不到 commit: $2" >&2; exit 1; }
    mkdir "$scratch/archive"
    git -C "$project" archive "$sha" | tar -xf - -C "$scratch/archive"
    mkdir -p "$scratch/archive/scripts/ui-check"
    cp -R "$here/." "$scratch/archive/scripts/ui-check/"
    UI_CHECK_HEAD_SHA="$sha" UI_CHECK_OUT="$scratch/output" "$scratch/archive/scripts/ui-check/ui-check.sh" check &
    child=$!
    wait "$child"
    child=
    exit 0
fi
if pgrep -x FileCleaner >/dev/null || pgrep -x UICheckFixture >/dev/null; then
    echo "FileCleaner 已在執行" >&2
    exit 1
fi
swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/cache" "$here/Probe.swift" -o "$scratch/probe"
"$scratch/probe" permissions
if [[ $command == check ]]; then
    /usr/bin/python3 -I -B "$here/compare.py" paths
    UI_CHECK_HEAD_SHA=${UI_CHECK_HEAD_SHA:-$(git -C "$project" rev-parse HEAD)}
    export UI_CHECK_HEAD_SHA
fi
if [[ $command == selftest ]]; then
    swiftc -swift-version 6 -warnings-as-errors -module-cache-path "$scratch/cache" "$here/Fixture.swift" -o "$scratch/UICheckFixture"
    /usr/bin/python3 -I -B "$here/selftest.py" "$scratch" &
    child=$!
    wait "$child"
    child=
    exit 0
fi
(cd "$project" && ./build-app.sh)
home="$scratch/home"
mkdir -p "$home/Downloads"
mkfile -n 320m "$home/Downloads/sample-footage.mov"
mkfile -n 42m "$home/Downloads/sample-installer.dmg"
touch -t 202001010000 "$home/Downloads/sample-installer.dmg"
launch() {
    locale=$1
    env CFFIXED_USER_HOME="$home" HOME="$home" "$project/dist/Obliterator.app/Contents/MacOS/FileCleaner" --scan-root "$home/Downloads" -AppleLanguages "($locale)" -AppleShowScrollBars Always -checkForUpdates NO > "$scratch/app.log" 2>&1 &
    pid=$!
}
if [[ $command == launch ]]; then
    launch "${2:-en}"
    echo "$home"
    wait "$pid"
    pid=
    exit 0
fi
mkdir -p "$UI_CHECK_OUT/ui-check"
results=()
dimensions=(950x580 1160x760 1440x900)
probe() {
    local status=0
    "$scratch/probe" "$1" "$pid" "${@:2}" &
    child=$!
    wait "$child" || status=$?
    child=
    return "$status"
}
screen() {
    local route=$1 viewport=$2 result="$scratch/$1-$locale-$2.json"
    if [[ $route == line ]]; then echo "line measurement begin"; fi
    if [[ $route == confirm ]]; then
        probe measure "$route" "$locale" "$viewport" "$result" "$UI_CHECK_OUT" "$scratch/confirm-window"
    else
        probe measure "$route" "$locale" "$viewport" "$result" "$UI_CHECK_OUT"
    fi
    if [[ $route == line ]]; then echo "line measurement end"; fi
    results+=("$result")
}
perform_scan() {
    probe press start-scan scan "$locale" "$viewport"
    probe press pick-sample-footage.mov scan "$locale" "$viewport"
    probe press pick-sample-installer.dmg scan "$locale" "$viewport"
}
launch en
for viewport in "${dimensions[@]}"; do
    probe resize "$viewport" home "$locale"
    screen home "$viewport"
done
perform_scan
for viewport in "${dimensions[@]}"; do
    probe resize "$viewport" scan "$locale"
    screen scan "$viewport"
done
for viewport in "${dimensions[@]}"; do
    probe resize "$viewport" confirm "$locale"
    probe snapshot "$scratch/confirm-window" confirm "$locale" "$viewport"
    probe press review-selection confirm "$locale" "$viewport"
    screen confirm "$viewport"
    probe cancel confirm "$locale" "$viewport"
done
for route in history line; do
    probe select "category-$route" "$route" "$locale" "$viewport"
    for viewport in "${dimensions[@]}"; do
        probe resize "$viewport" "$route" "$locale"
        screen "$route" "$viewport"
    done
done
stop
launch en
viewport=1160x760
probe resize "$viewport" settings en
probe settings settings en 1160x760
screen settings 1160x760
stop
launch zh-Hant
perform_scan
for viewport in "${dimensions[@]}"; do
    probe resize "$viewport" scan "$locale"
    screen scan "$viewport"
done
stop
rc=0
/usr/bin/python3 -I -B "$here/compare.py" "${results[@]}" || rc=$?
echo "ui-check seconds=$(($(date +%s)-start))"
cleanup
trap - EXIT
exit "$rc"
