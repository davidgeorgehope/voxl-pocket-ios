import Foundation
#if os(iOS)
import AVFoundation
#endif

/// Wire-protocol helpers for Mac -> iPhone system audio (binary tag `0x02`, `au,1`/`au,0`).
enum SystemAudioProtocol {
    static let binaryTag: UInt8 = 0x02
    static let defaultCodec = "opus"
    static let defaultRate = 48000
    static let defaultChannels = 2

    struct Capability: Equatable {
        let available: Bool
        let codec: String
        let rate: Int
        let channels: Int
    }

    static func parseHello(_ json: [String: Any]) -> Capability {
        let available = json["audio"] as? Bool ?? false
        let rawCodec = (json["audioCodec"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let codec = (rawCodec?.isEmpty == false) ? rawCodec! : defaultCodec
        let rate = (json["audioRate"] as? Int).flatMap { $0 > 0 ? $0 : nil } ?? defaultRate
        let channels = (json["audioChannels"] as? Int).flatMap { (1...2).contains($0) ? $0 : nil } ?? defaultChannels
        return Capability(available: available, codec: codec, rate: rate, channels: channels)
    }

    static func subscriptionMessage(enabled: Bool) -> String {
        enabled ? "au,1" : "au,0"
    }

    /// Extracts the encoded audio payload from a binary WebSocket frame if it carries
    /// the audio tag (`0x02`) and a non-empty payload; returns `nil` for video (`0x01`),
    /// cursor (`0x03`), clipboard (`0x04`), or malformed/empty frames.
    static func extractPayload(from frame: Data) -> Data? {
        guard frame.count > 1, frame.first == binaryTag else { return nil }
        return Data(frame.dropFirst())
    }
}

/// Low-latency jitter-queue budget for scheduled PCM frames.
/// Caps queued audio at ~90 ms (4320 frames at 48 kHz) by flushing oldest queued audio
/// whenever a new buffer would exceed the budget, so audio never drifts behind video.
struct AudioJitterBudget {
    let maxQueuedFrames: Int
    private(set) var queuedFrames: Int = 0
    private(set) var generation: UInt64 = 1
    private(set) var packets: Int = 0
    private(set) var dropped: Int = 0
    private(set) var flushes: Int = 0

    /// Default cap: 90 ms at 48 kHz = 4320 frames (within 80-100 ms low-latency target).
    init(sampleRate: Int = SystemAudioProtocol.defaultRate, maxLatencyMs: Int = 90) {
        self.maxQueuedFrames = max(480, sampleRate * maxLatencyMs / 1000)
    }

    /// Returns `true` if scheduling `incomingFrames` would exceed `maxQueuedFrames`,
    /// meaning the player should drop oldest queued audio before scheduling the new buffer.
    mutating func shouldFlushBeforeScheduling(incomingFrames: Int) -> Bool {
        packets += 1
        if queuedFrames + incomingFrames > maxQueuedFrames {
            dropped += 1
            flushes += 1
            queuedFrames = 0
            generation &+= 1
            return true
        }
        return false
    }

    mutating func recordScheduled(frames: Int) -> UInt64 {
        queuedFrames += max(0, frames)
        return generation
    }

    mutating func recordCompleted(frames: Int, generation: UInt64) {
        guard generation == self.generation else { return }
        queuedFrames = max(0, queuedFrames - max(0, frames))
    }

    mutating func reset() {
        queuedFrames = 0
        generation &+= 1
    }
}

#if os(iOS)
/// Desktop audio: the host's Opus packets (48 kHz stereo, 10 ms each, message 0x02)
/// decoded with AudioToolbox's Opus decoder and played through AVAudioEngine.
/// Bounded ~90 ms drop-oldest jitter queue keeps audio tightly synced with video and
/// recovers cleanly across audio interruptions and route changes.
final class AudioPlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var sampleRate: Double = 48000
    private var channelCount: AVAudioChannelCount = 2
    private var codec: String = SystemAudioProtocol.defaultCodec
    private var pcm: AVAudioFormat
    private var opus: AVAudioFormat
    private var converter: AVAudioConverter?
    private let q = DispatchQueue(label: "voxl.audio")
    private var jitter = AudioJitterBudget()
    private var wantRunning = false
    private var running = false
    private var observers: [NSObjectProtocol] = []
    private(set) var failed = 0

    var packets: Int { q.sync { jitter.packets } }
    var dropped: Int { q.sync { jitter.dropped } }

    init() {
        let pcmFmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        self.pcm = pcmFmt
        self.opus = AudioPlayer.makeOpusFormat(rate: 48000, channels: 2)
        self.converter = AVAudioConverter(from: self.opus, to: pcmFmt)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: pcmFmt)
        installObservers()
    }

    deinit {
        let nc = NotificationCenter.default
        observers.forEach { nc.removeObserver($0) }
    }

    private static func makeOpusFormat(rate: Double, channels: UInt32) -> AVAudioFormat {
        let frameSamples = UInt32(rate / 100.0) // 10 ms frame (480 at 48 kHz)
        var d = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: frameSamples,
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        return AVAudioFormat(streamDescription: &d)!
    }

    func configure(codec: String, rate: Int, channels: Int) {
        q.async { [self] in
            let normCodec = codec.lowercased()
            let normRate = Double(rate > 0 ? rate : SystemAudioProtocol.defaultRate)
            let normCh = AVAudioChannelCount((1...2).contains(channels) ? channels : SystemAudioProtocol.defaultChannels)
            guard normCodec != self.codec || normRate != self.sampleRate || normCh != self.channelCount else {
                return
            }
            let wasRunning = self.running
            if wasRunning {
                self.stopLocked(deactivateSession: false)
            }
            self.codec = normCodec
            self.sampleRate = normRate
            self.channelCount = normCh
            self.jitter = AudioJitterBudget(sampleRate: Int(normRate), maxLatencyMs: 90)
            if let newPcm = AVAudioFormat(standardFormatWithSampleRate: normRate, channels: normCh) {
                self.pcm = newPcm
                self.engine.disconnectNodeOutput(self.player)
                self.engine.connect(self.player, to: self.engine.mainMixerNode, format: newPcm)
                if normCodec == "opus" {
                    self.opus = AudioPlayer.makeOpusFormat(rate: normRate, channels: UInt32(normCh))
                    self.converter = AVAudioConverter(from: self.opus, to: newPcm)
                } else {
                    self.converter = nil
                }
            }
            if wasRunning && self.wantRunning {
                self.startLocked()
            }
        }
    }

    func start() {
        q.async { [self] in
            wantRunning = true
            startLocked()
        }
    }

    func stop() {
        q.async { [self] in
            wantRunning = false
            stopLocked(deactivateSession: true)
        }
    }

    private func startLocked() {
        guard !running else { return }
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try s.setPreferredIOBufferDuration(0.005)
            try s.setActive(true)
            converter?.reset()
            jitter.reset()
            if !engine.isRunning {
                try engine.start()
            }
            player.play()
            running = true
        } catch {
            NSLog("voxl audio start failed: \(error)")
        }
    }

    private func stopLocked(deactivateSession: Bool) {
        guard running || engine.isRunning else {
            jitter.reset()
            return
        }
        player.stop()
        engine.stop()
        converter?.reset()
        jitter.reset()
        running = false
        if deactivateSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            self.q.async {
                switch type {
                case .began:
                    self.stopLocked(deactivateSession: false)
                case .ended:
                    let optsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let opts = AVAudioSession.InterruptionOptions(rawValue: optsRaw)
                    if self.wantRunning && opts.contains(.shouldResume) {
                        self.startLocked()
                    }
                @unknown default:
                    break
                }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
            switch reason {
            case .newDeviceAvailable, .oldDeviceUnavailable, .override, .categoryChange:
                self.q.async {
                    guard self.wantRunning else { return }
                    self.stopLocked(deactivateSession: false)
                    self.startLocked()
                }
            default:
                break
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            guard let self else { return }
            self.q.async {
                guard self.wantRunning else { return }
                self.stopLocked(deactivateSession: false)
                self.startLocked()
            }
        })
    }

    /// One encoded audio packet from the host (payload after the 0x02 binary tag).
    func enqueue(_ packet: Data) {
        q.async { [self] in
            guard running, codec == "opus", !packet.isEmpty, let converter else { return }
            let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: max(packet.count, 1500))
            packet.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                input.data.copyMemory(from: base, byteCount: packet.count)
            }
            input.byteLength = UInt32(packet.count)
            input.packetCount = 1
            input.packetDescriptions![0] = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: 0,
                mDataByteSize: UInt32(packet.count)
            )
            guard let out = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 960) else { return }
            var fed = false
            var err: NSError?
            let st = converter.convert(to: out, error: &err) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return input
            }
            guard st != .error, out.frameLength > 0 else { failed += 1; return }
            let n = Int(out.frameLength)
            if jitter.shouldFlushBeforeScheduling(incomingFrames: n) {
                // Drop oldest queued audio so playback snaps back to live instead of drifting.
                player.stop()
                player.play()
            }
            let gen = jitter.recordScheduled(frames: n)
            player.scheduleBuffer(out) { [weak self] in
                guard let self else { return }
                self.q.async { self.jitter.recordCompleted(frames: n, generation: gen) }
            }
        }
    }
}
#endif
