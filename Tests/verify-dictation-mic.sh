#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_PLIST="${1:-}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/main.swift" <<'SWIFT'
import Foundation

var failures = 0
func check(_ cond: @autoclosure () -> Bool, _ msg: String) {
    if !cond() {
        fputs("FAIL: \(msg)\n", stderr)
        failures += 1
    }
}

// 1. DictationDeltaTracker incremental typing & partial revisions
var tracker = DictationDeltaTracker()
check(tracker.update(transcript: "Hello") == DictationDelta(backspaces: 0, insert: "Hello"), "initial partial")
check(tracker.update(transcript: "Hello") == DictationDelta(backspaces: 0, insert: ""), "identical partial is no-op")
check(tracker.update(transcript: "Hello world") == DictationDelta(backspaces: 0, insert: " world"), "append word")
check(tracker.update(transcript: "Hello word") == DictationDelta(backspaces: 2, insert: "d"), "partial revision backspaces minimal suffix")
check(tracker.update(transcript: "Hello, world!") == DictationDelta(backspaces: 5, insert: ", world!"), "punctuation revision")
let finalDelta = tracker.commitFinal(transcript: "Hello, world!")
check(finalDelta == DictationDelta(backspaces: 0, insert: ""), "final matching partial emits no duplicate text")
check(tracker.emittedText.isEmpty, "commitFinal resets tracker for next utterance")
check(tracker.update(transcript: "Next") == DictationDelta(backspaces: 0, insert: "Next"), "next utterance does not delete prior committed text")

// Unicode grapheme cluster handling
var uni = DictationDeltaTracker()
check(uni.update(transcript: "café 👋") == DictationDelta(backspaces: 0, insert: "café 👋"), "unicode insert")
check(uni.update(transcript: "café 🎉") == DictationDelta(backspaces: 1, insert: "🎉"), "unicode grapheme backspace count is 1")

// 2. MicProtocol hello parsing
let fullHello: [String: Any] = [
    "mic": true,
    "micCodec": "opus",
    "micRate": 48000,
    "micChannels": 1,
    "micDevice": "BlackHole 2ch",
]
let cap1 = MicProtocol.parseHello(fullHello)
check(cap1 == MicProtocol.Capability(available: true, codec: "opus", rate: 48000, channels: 1, device: "BlackHole 2ch"), "full hello parsed")

let defaultHello: [String: Any] = ["mic": false]
let cap2 = MicProtocol.parseHello(defaultHello)
check(cap2 == MicProtocol.Capability(available: false, codec: "opus", rate: 48000, channels: 1, device: nil), "defaults applied")

// 3. mc,1 / mc,0 formatting
check(MicProtocol.controlMessage(enabled: true) == "mc,1", "mic enable command")
check(MicProtocol.controlMessage(enabled: false) == "mc,0", "mic disable command")

// 4. Binary 0x03 framing with 2-byte big-endian sequence
for seq: UInt16 in [0, 1, 0x1234, UInt16.max] {
    let payload = Data([0xde, 0xad, 0xbe, 0xef])
    let framed = MicProtocol.encodeFrame(sequence: seq, payload: payload)
    check(framed.count == 7, "frame length = 3 + payload")
    check(framed[0] == 0x03, "tag is 0x03")
    check(framed[1] == UInt8((seq >> 8) & 0xff) && framed[2] == UInt8(seq & 0xff), "big-endian seq")
    let decoded = MicProtocol.decodeFrame(framed)
    check(decoded?.sequence == seq && decoded?.payload == payload, "decode roundtrip")
}
check(MicProtocol.decodeFrame(Data()) == nil, "empty frame rejected")
check(MicProtocol.decodeFrame(Data([0x03, 0x00, 0x01])) == nil, "empty payload rejected")
check(MicProtocol.decodeFrame(Data([0x02, 0x00, 0x01, 0xaa])) == nil, "wrong tag rejected")

if failures == 0 { print("dictation & mic protocol checks passed") }
exit(failures == 0 ? 0 : 1)
SWIFT

swiftc "$ROOT/Sources/DictationController.swift" "$ROOT/Sources/MicStreamer.swift" "$TMP/main.swift" -o "$TMP/DictationMicTests"
"$TMP/DictationMicTests"

# Check Info.plist usage descriptions (source + built app if provided)
check_plist() {
  local plist="$1"
  /usr/libexec/PlistBuddy -c "Print :NSSpeechRecognitionUsageDescription" "$plist" >/dev/null
  /usr/libexec/PlistBuddy -c "Print :NSMicrophoneUsageDescription" "$plist" >/dev/null
}

check_plist "$ROOT/Sources/Info.plist"
if [ -n "$APP_PLIST" ]; then
  check_plist "$APP_PLIST"
fi

# Check mutual exclusion and disconnect teardown wiring
grep -q 'stopMicIfActive()' "$ROOT/Sources/RemoteViewController.swift"
grep -q 'stopDictationIfActive()' "$ROOT/Sources/RemoteViewController.swift"
grep -q 'stopDictationAndMic()' "$ROOT/Sources/RemoteViewController.swift"
grep -q 'NSSpeechRecognitionUsageDescription' "$ROOT/project.yml"
grep -q 'NSMicrophoneUsageDescription' "$ROOT/project.yml"

echo "verify-dictation-mic: OK"
