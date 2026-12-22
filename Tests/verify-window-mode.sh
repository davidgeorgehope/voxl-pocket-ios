#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -parse-as-library "$ROOT/Sources/WindowMode.swift" "$ROOT/Tests/WindowModeTests.swift" -o "$TMP/WindowModeTests"
"$TMP/WindowModeTests"
