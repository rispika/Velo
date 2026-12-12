#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

fail() { echo "Version check failed: $*" >&2; exit 1; }

version=$(cat VERSION)
number='(0|[1-9][0-9]*)'
[[ "$version" =~ ^$number\.$number\.$number$ ]] &&
    cmp -s VERSION <(printf '%s\n' "$version") ||
    fail "VERSION must contain one X.Y.Z line without leading zeros"

check_bundle() {
    local plist=$1
    [[ $(plutil -extract CFBundleShortVersionString raw "$plist") == "$version" ]] ||
        fail "$plist must declare version $version"
    [[ $(plutil -extract CFBundleVersion raw "$plist") == "$build" ]] ||
        fail "$plist must declare build $build"
}

build=$(plutil -extract CFBundleVersion raw Info.plist)
[[ "$build" =~ ^[1-9][0-9]*$ ]] || fail "Expected a positive integer build number"
check_bundle Info.plist
if [[ $# -gt 0 ]]; then check_bundle "$1"; fi

heading=$(awk '/^## / && $0 != "## [Unreleased]" {print; exit}' CHANGELOG.md)
date_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
prefix="## [$version] - "
[[ "$heading" == "$prefix"* && ${heading#"$prefix"} =~ $date_pattern ]] ||
    fail "Expected first release heading: ${prefix}YYYY-MM-DD"
echo "Velo $version (build $build)"
