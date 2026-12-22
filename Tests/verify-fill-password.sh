#!/bin/bash
# Fill Password checks: base64 encoding, line-break stripping, protocol formatting,
# and NSFaceIDUsageDescription in the app's Info.plist.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/main.swift" <<'SWIFT'
import Foundation
var failures = 0
func check(_ ok: Bool, _ what: String) { if !ok { failures += 1; print("FAIL: \(what)") } }

check(FillPasswordProtocol.encode("hunter2") == "aHVudGVyMg==", "base64 of hunter2")
check(FillPasswordProtocol.encode("pässwörd") == Data("pässwörd".utf8).base64EncodedString(), "base64 of UTF-8")
check(FillPasswordProtocol.stripLineBreaks("pw\n") == "pw", "strip LF")
check(FillPasswordProtocol.stripLineBreaks("pw\r\n") == "pw", "strip CRLF")
check(FillPasswordProtocol.stripLineBreaks("a\rb\nc") == "abc", "strip inner breaks")
check(FillPasswordProtocol.encode("pw\n") == FillPasswordProtocol.encode("pw"), "encoded form has no newline")
check(FillPasswordProtocol.message("pw\r\n") == "fp,cHc=", "message format")
check(FillPasswordProtocol.message("hunter2") == "fp,aHVudGVyMg==", "message prefix")
check(FillPasswordProtocol.message("\n") == nil, "only line breaks -> nothing to send")
check(FillPasswordProtocol.message("") == nil, "empty -> nothing to send")
if let m = FillPasswordProtocol.message("a,b"), let d = Data(base64Encoded: String(m.dropFirst(3))) {
    check(String(decoding: d, as: UTF8.self) == "a,b", "comma in password survives base64")
} else { check(false, "comma password decodes") }
if failures == 0 { print("fill-password protocol checks passed") }
exit(failures == 0 ? 0 : 1)
SWIFT

swiftc -parse-as-library "$ROOT/Sources/FaceIDPasswordStore.swift" "$TMP/main.swift" -o "$TMP/FillPasswordTests" 2>/dev/null \
  || swiftc "$ROOT/Sources/FaceIDPasswordStore.swift" "$TMP/main.swift" -o "$TMP/FillPasswordTests"
"$TMP/FillPasswordTests"

for plist in "$ROOT/Sources/Info.plist" "$@"; do
  if /usr/libexec/PlistBuddy -c 'Print :NSFaceIDUsageDescription' "$plist" >/dev/null 2>&1 \
     || python3 -c 'import plistlib,sys; d=plistlib.load(open(sys.argv[1],"rb")); sys.exit(0 if d.get("NSFaceIDUsageDescription") else 1)' "$plist"; then
    echo "NSFaceIDUsageDescription present in $plist"
  else
    echo "FAIL: NSFaceIDUsageDescription missing in $plist"; exit 1
  fi
done
grep -q 'kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly' "$ROOT/Sources/FaceIDPasswordStore.swift"
grep -q 'biometryCurrentSet' "$ROOT/Sources/FaceIDPasswordStore.swift"
echo "verify-fill-password: OK"
