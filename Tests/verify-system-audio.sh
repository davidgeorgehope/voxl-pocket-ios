#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/main.swift" <<'SWIFT'
import Foundation

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        failures += 1
    }
}

// 1. hello capability parsing
let capDefault = SystemAudioProtocol.parseHello([:])
check(capDefault.available == false, "audio defaults to unavailable")
check(capDefault.codec == "opus", "default codec is opus")
check(capDefault.rate == 48000, "default rate is 48000")
check(capDefault.channels == 2, "default channels is 2")

let capEnabled = SystemAudioProtocol.parseHello([
    "audio": true,
    "audioCodec": "OPUS",
    "audioRate": 48000,
    "audioChannels": 2
])
check(capEnabled == SystemAudioProtocol.Capability(available: true, codec: "opus", rate: 48000, channels: 2), "parses enabled opus hello")

let capInvalid = SystemAudioProtocol.parseHello([
    "audio": true,
    "audioCodec": "",
    "audioRate": -1,
    "audioChannels": 9
])
check(capInvalid.codec == "opus" && capInvalid.rate == 48000 && capInvalid.channels == 2, "falls back on invalid audio params")

// 2. au,1 / au,0 formatting
check(SystemAudioProtocol.subscriptionMessage(enabled: true) == "au,1", "subscribe command is au,1")
check(SystemAudioProtocol.subscriptionMessage(enabled: false) == "au,0", "unsubscribe command is au,0")

// 3. Binary packet parsing (0x02 only; never collides with 0x01 video, 0x03 cursor, 0x04 clipboard)
check(SystemAudioProtocol.extractPayload(from: Data()) == nil, "empty data rejected")
check(SystemAudioProtocol.extractPayload(from: Data([0x02])) == nil, "tag-only 0x02 rejected")
check(SystemAudioProtocol.extractPayload(from: Data([0x01, 0x10, 0x20])) == nil, "0x01 video not treated as audio")
check(SystemAudioProtocol.extractPayload(from: Data([0x03, 0x10, 0x20])) == nil, "0x03 cursor not treated as audio")
check(SystemAudioProtocol.extractPayload(from: Data([0x04, 0x10, 0x20])) == nil, "0x04 clipboard not treated as audio")
check(SystemAudioProtocol.extractPayload(from: Data([0x02, 0xde, 0xad, 0xbe, 0xef])) == Data([0xde, 0xad, 0xbe, 0xef]), "0x02 payload extracted cleanly")

// 4. Jitter buffer bounding (~90 ms = 4320 frames at 48 kHz) and generation tracking
var jitter = AudioJitterBudget(sampleRate: 48000, maxLatencyMs: 90)
check(jitter.maxQueuedFrames == 4320, "90 ms at 48 kHz == 4320 frames")
var gen1: UInt64 = 0
for _ in 0..<9 {
    check(!jitter.shouldFlushBeforeScheduling(incomingFrames: 480), "within 90 ms budget does not flush")
    gen1 = jitter.recordScheduled(frames: 480)
}
check(jitter.queuedFrames == 4320, "9 x 480 == 4320 frames queued")
// 10th packet pushes over 90 ms -> flushes oldest audio
check(jitter.shouldFlushBeforeScheduling(incomingFrames: 480), "10th packet triggers drop-oldest flush")
check(jitter.flushes == 1 && jitter.dropped == 1, "flush and drop counters incremented")
let gen2 = jitter.recordScheduled(frames: 480)
check(gen2 != gen1, "generation advanced on flush")
check(jitter.queuedFrames == 480, "only fresh packet remains queued")
// Stale completion from gen1 must NOT reduce gen2's queuedFrames
jitter.recordCompleted(frames: 480, generation: gen1)
check(jitter.queuedFrames == 480, "stale generation completion ignored")
// Current generation completion reduces queuedFrames
jitter.recordCompleted(frames: 480, generation: gen2)
check(jitter.queuedFrames == 0, "current generation completion drains queue")

if failures == 0 { print("system-audio protocol & jitter checks passed") }
exit(failures == 0 ? 0 : 1)
SWIFT

swiftc "$ROOT/Sources/Audio.swift" "$TMP/main.swift" -o "$TMP/SystemAudioTests"
"$TMP/SystemAudioTests"

grep -q 'interruptionNotification' "$ROOT/Sources/Audio.swift"
grep -q 'routeChangeNotification' "$ROOT/Sources/Audio.swift"
grep -q 'AVAudioEngineConfigurationChange' "$ROOT/Sources/Audio.swift"
grep -q 'UserDefaults.standard.bool(forKey: "audioEnabled")' "$ROOT/Sources/Session.swift"
echo "verify-system-audio: OK"
