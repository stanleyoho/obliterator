#!/bin/bash

release_error() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

valid_release_version() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]]
}

# The callers read version and build after invoking this function.
# shellcheck disable=SC2034
parse_build_options() {
    version=""
    build=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --version)
                if [ "$#" -lt 2 ] || ! valid_release_version "$2"; then
                    release_error "--version requires X.Y.Z or X.Y.Z-rc.N"
                fi
                version="$2"
                ;;
            --build)
                if [ "$#" -lt 2 ] || ! [[ "$2" =~ ^[1-9][0-9]{0,8}$ ]]; then
                    release_error "--build requires a positive integer of up to 9 digits"
                fi
                build="$2"
                ;;
            *) release_error "unknown argument '$1'" ;;
        esac
        shift 2
    done
}
