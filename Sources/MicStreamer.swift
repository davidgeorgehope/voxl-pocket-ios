import Foundation
#if os(iOS)
import AVFoundation
#endif

/// Wire-protocol helpers for iPhone -> Mac live microphone streaming
/// (text control `mc,1`/`mc,0`, binary frame `[0x03, seq_hi, seq_lo, ...opus_payload]`).
enum MicProtocol {
    static let binaryTag: UInt8 = 0x03
    static let defaultCodec = "opus"
    static let defaultRate = 48000
    static let defaultChannels = 1
    static let frameSamples = 960 // 20 ms at 48 kHz mono

    struct Capability: Equatable {
        let available: Bool
        let codec: String
        let rate: Int
        let channels: Int
        let device: String?
    }

    static func parseHello(_ json: [String: Any]) -> Capability {
        let available = json["mic"] as? Bool ?? false
        let rawCodec = (json["micCodec"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let codec = (rawCodec?.isEmpty == false) ? rawCodec! : defaultCodec
        let rate = (json["micRate"] as? Int).flatMap { $0 > 0 ? $0 : nil } ?? defaultRate
        let channels = (json["micChannels"] as? Int).flatMap { (1...2).contains($0) ? $0 : nil } ?? defaultChannels
        let rawDevice = (json["micDevice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let device = (rawDevice?.isEmpty == false) ? rawDevice : nil
        return Capability(available: available, codec: codec, rate: rate, channels: channels, device: device)
    }

    static func controlMessage(enabled: Bool) -> String {
        enabled ? "mc,1" : "mc,0"
    }

    /// Encodes a client -> server mic Opus frame: 1-byte tag `0x03` + 2-byte big-endian sequence + payload.
    static func encodeFrame(sequence: UInt16, payload: Data) -> Data {
        var out = Data(capacity: 3 + payload.count)
        out.append(binaryTag)
        out.append(UInt8((sequence >> 8) & 0xff))
        out.append(UInt8(sequence & 0xff))
        out.append(payload)
        return out
    }

    /// Decodes a client -> server mic Opus frame, returning `nil` if tag/length is invalid.
    static func decodeFrame(_ frame: Data) -> (sequence: UInt16, payload: Data)? {
        guard frame.count > 3, frame.first == binaryTag else { return nil }
        let idx1 = frame.index(after: frame.startIndex)
        let idx2 = frame.index(after: idx1)
        let seq = (UInt16(frame[idx1]) << 8) | UInt16(frame[idx2])
        let payload = Data(frame.dropFirst(3))
        return (seq, payload)
    }
}

#if os(iOS)
/// Live iPhone -> Mac microphone streamer.
/// Captures the iPhone mic via AVAudioEngine (.playAndRecord + .voiceChat echo cancellation),
/// resamples to 48 kHz mono, encodes 20 ms frames to Opus via AudioToolbox/AVAudioConverter,
/// and emits framed 0x03 binary WebSocket packets.
final class MicStreamer {
    private let engine = AVAudioEngine()
    private let q = DispatchQueue(label: "voxl.mic")
    private var pcmFormat: AVAudioFormat
    private var opusFormat: AVAudioFormat
    private var resampleConverter: AVAudioConverter?
    private var opusConverter: AVAudioConverter?
    private var pendingSamples: [Float] = []
    private var sequence: UInt16 = 0
    private var tapInstalled = false
    private var observers: [NSObjectProtocol] = []
    private(set) var isActive = false

    /// Called on the main queue with framed `0x03` binary packets ready for WebSocket send.
    var onFrame: ((Data) -> Void)?
    /// Called on the main queue whenever streaming starts or stops.
    var onStateChange: ((Bool) -> Void)?
    /// Called on the main queue with a user-readable error if start fails.
    var onError: ((String) -> Void)?

    init() {
        self.pcmFormat = AVAudioFormat(standardFormatWithSampleRate: Double(MicProtocol.defaultRate),
                                       channels: AVAudioChannelCount(MicProtocol.defaultChannels))!
        self.opusFormat = MicStreamer.makeOpusFormat(rate: Double(MicProtocol.defaultRate),
                                                     channels: UInt32(MicProtocol.defaultChannels))
        self.opusConverter = AVAudioConverter(from: self.pcmFormat, to: self.opusFormat)
        installObservers()
    }

    deinit {
        let nc = NotificationCenter.default
        observers.forEach { nc.removeObserver($0) }
    }

    private static func makeOpusFormat(rate: Double, channels: UInt32) -> AVAudioFormat {
        var d = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(MicProtocol.frameSamples),
            mBytesPerFrame: 0,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        return AVAudioFormat(streamDescription: &d)!
    }

    private func installObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw),
                  type == .began else { return }
            DispatchQueue.main.async {
                if self.isActive { self.stop() }
            }
        })
    }

    func start() {
        guard !isActive else { return }
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.onError?("Microphone permission is required for live mic.")
                    self.onStateChange?(false)
                    return
                }
                self.beginCapture()
            }
        }
    }

    func stop() {
        let wasActive = isActive
        isActive = false
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning {
            engine.stop()
        }
        q.async { [self] in
            pendingSamples.removeAll(keepingCapacity: true)
            sequence = 0
            resampleConverter?.reset()
            opusConverter?.reset()
        }
        if wasActive {
            onStateChange?(false)
        }
    }

    private func beginCapture() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setPreferredSampleRate(Double(MicProtocol.defaultRate))
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            onError?("Could not activate audio session for live mic: \(error.localizedDescription)")
            onStateChange?(false)
            return
        }

        let inputNode = engine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            onError?("No microphone input available.")
            onStateChange?(false)
            return
        }

        q.sync {
            pendingSamples.removeAll(keepingCapacity: true)
            sequence = 0
            resampleConverter = (hwFormat.sampleRate == pcmFormat.sampleRate && hwFormat.channelCount == pcmFormat.channelCount)
                ? nil
                : AVAudioConverter(from: hwFormat, to: pcmFormat)
            opusConverter = AVAudioConverter(from: pcmFormat, to: opusFormat)
            opusConverter?.bitRate = 32000
        }

        if tapInstalled {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        inputNode.installTap(onBus: 0, bufferSize: 960, format: hwFormat) { [weak self] buffer, _ in
            self?.handleInputBuffer(buffer)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            onError?("Could not start live microphone capture: \(error.localizedDescription)")
            return
        }

        isActive = true
        onStateChange?(true)
    }

    private func handleInputBuffer(_ buffer: AVAudioPCMBuffer) {
        // Copy buffer data quickly before dispatching off the real-time audio thread.
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
        copy.frameLength = buffer.frameLength
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            let channels = Int(buffer.format.channelCount)
            let count = Int(buffer.frameLength)
            for ch in 0..<channels {
                dst[ch].update(from: src[ch], count: count)
            }
        }
        q.async { [weak self] in
            self?.processOnQueue(copy)
        }
    }

    private func processOnQueue(_ input: AVAudioPCMBuffer) {
        let mono48k: AVAudioPCMBuffer
        if let resampler = resampleConverter {
            let ratio = pcmFormat.sampleRate / input.format.sampleRate
            let outFrames = AVAudioFrameCount(max(1, Int(ceil(Double(input.frameLength) * ratio)) + 16))
            guard let converted = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: outFrames) else { return }
            var fed = false
            var err: NSError?
            let status = resampler.convert(to: converted, error: &err) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return input
            }
            guard status != .error, err == nil, converted.frameLength > 0 else { return }
            mono48k = converted
        } else {
            mono48k = input
        }

        guard let ch0 = mono48k.floatChannelData?[0] else { return }
        let count = Int(mono48k.frameLength)
        pendingSamples.append(contentsOf: UnsafeBufferPointer(start: ch0, count: count))

        let frameLen = MicProtocol.frameSamples
        while pendingSamples.count >= frameLen {
            guard let frameBuf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frameLen)),
                  let dst = frameBuf.floatChannelData?[0] else { break }
            frameBuf.frameLength = AVAudioFrameCount(frameLen)
            for i in 0..<frameLen {
                dst[i] = pendingSamples[i]
            }
            pendingSamples.removeFirst(frameLen)
            encodeAndEmit(frameBuf)
        }
    }

    private func encodeAndEmit(_ pcmFrame: AVAudioPCMBuffer) {
        guard let opusConverter else { return }
        let out = AVAudioCompressedBuffer(format: opusFormat, packetCapacity: 1, maximumPacketSize: 1275)
        var fed = false
        var err: NSError?
        let status = opusConverter.convert(to: out, error: &err) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return pcmFrame
        }
        guard status != .error, err == nil, out.byteLength > 0 else { return }
        let payload = Data(bytes: out.data, count: Int(out.byteLength))
        let seq = sequence
        sequence &+= 1
        let framed = MicProtocol.encodeFrame(sequence: seq, payload: payload)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            self.onFrame?(framed)
        }
    }
}
#endif
