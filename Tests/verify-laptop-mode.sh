#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -parse-as-library "$ROOT/Sources/LaptopMode.swift" "$ROOT/Sources/LaptopDeckView.swift" "$ROOT/Tests/LaptopModeTests.swift" -o "$TMP/LaptopModeTests"
"$TMP/LaptopModeTests"
