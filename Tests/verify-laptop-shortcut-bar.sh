#!/bin/bash
# Laptop Mode Trackpad + Shortcut Bar layout, and Direct Touch vs Trackpad input mode.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swiftc -parse-as-library "$ROOT/Sources/LaptopMode.swift" "$ROOT/Sources/LaptopDeckView.swift" "$ROOT/Tests/LaptopShortcutBarTests.swift" -o "$TMP/LaptopShortcutBarTests"
"$TMP/LaptopShortcutBarTests"

R="$ROOT/Sources/RemoteViewController.swift"
D="$ROOT/Sources/LaptopDeckView.swift"
# Wiring: persisted input mode loaded at start, saved on explicit choice, menu labels.
grep -q 'private var trackpad = RemoteInputMode.load().isTrackpad' "$R"
grep -q 'RemoteInputMode.save(mode)' "$R"
grep -q 'UIAction(title: "Direct Touch"' "$R"
grep -q 'UIAction(title: "Trackpad"' "$R"
# Deck layout persisted through the owner and reachable from deck + laptop menu.
grep -q 'LaptopDeckLayout.save(layout)' "$R"
grep -q 'laptopDeckDidRequestLayout' "$D"
grep -q 'Bottom half' "$R"
# Existing behaviour kept: laptop deck ignores stream gestures; external display forces trackpad.
grep -q 'v.isDescendant(of: laptopDeck) { return false }' "$R"
grep -q 'restoreTouchOnUnplug' "$R"
# Half-fold auto-enter untouched.
grep -q 'hinge == .partiallyOpen' "$ROOT/Sources/LaptopMode.swift"
echo "verify-laptop-shortcut-bar: OK"
