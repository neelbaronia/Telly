#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
run_suite() {
    local name=$1
    shift
    xcrun swiftc -swift-version 5 -warnings-as-errors -parse-as-library ios/Remote/TVSocket.swift \
        "$@" "Tests/${name}Tests.swift" -o "$work/$name"
    "$work/$name"
}
run_suite Core ios/Remote/TV{Library,Discovery,Messages}.swift
for remote in LG Samsung Vizio Philips Panasonic; do
    run_suite "$remote" "ios/Remote/${remote}Remote.swift"
done
