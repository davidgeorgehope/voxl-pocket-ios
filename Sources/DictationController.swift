import Foundation
#if os(iOS)
import AVFoundation
import Speech
#endif

/// Minimal edit to transform previously emitted dictation text into the latest transcript.
struct DictationDelta: Equatable {
    let backspaces: Int
    let insert: String

    var isEmpty: Bool { backspaces == 0 && insert.isEmpty }
}

/// Pure, unit-testable incremental delta tracker for SFSpeechRecognizer partial & final
/// transcriptions. Computes minimal backspace counts + suffix insertions on Character
/// (grapheme cluster) boundaries so dictated text types smoothly into the focused Mac app
/// without duplicating words.
struct DictationDeltaTracker {
    private(set) var emittedText: String = ""

    mutating func update(transcript: String) -> DictationDelta {
        if transcript == emittedText {
            return DictationDelta(backspaces: 0, insert: "")
        }
        let oldChars = Array(emittedText)
        let newChars = Array(transcript)
        var common = 0
        let limit = min(oldChars.count, newChars.count)
        while common < limit && oldChars[common] == newChars[common] {
            common += 1
        }
        let backspaces = oldChars.count - common
        let insert = String(newChars[common...])
        emittedText = transcript
        return DictationDelta(backspaces: backspaces, insert: insert)
    }

    /// Commits a final recognition result, emitting any remaining delta and resetting the
    /// utterance buffer so the next recognition task does not erase committed text.
    mutating func commitFinal(transcript: String) -> DictationDelta {
        let delta = update(transcript: transcript)
        emittedText = ""
        return delta
    }

    mutating func reset() {
        emittedText = ""
    }
}

#if os(iOS)
/// On-device iOS speech dictation controller (SFSpeechRecognizer + AVAudioEngine).
/// Prefers on-device recognition when supported and falls back gracefully otherwise.
final class DictationController {
    private let recognizer: SFSpeechRecognizer?
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var tracker = DictationDeltaTracker()
    private var tapInstalled = false
    private(set) var isActive = false

    /// Called on the main queue with incremental edits to type into the Mac.
    var onDelta: ((DictationDelta) -> Void)?
    /// Called on the main queue whenever dictation starts or stops.
    var onStateChange: ((Bool) -> Void)?
    /// Called on the main queue with a user-readable error if start/recognition fails.
    var onError: ((String) -> Void)?

    init(locale: Locale = .current) {
        self.recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    }

    func start() {
        guard !isActive else { return }
        requestPermissions { [weak self] granted, reason in
            guard let self else { return }
            guard granted else {
                self.onError?(reason ?? "Speech recognition or microphone permission denied.")
                self.onStateChange?(false)
                return
            }
            self.beginRecognition()
        }
    }

    func stop() {
        let wasActive = isActive
        isActive = false
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        tracker.reset()
        if wasActive {
            onStateChange?(false)
        }
    }

    private func requestPermissions(completion: @escaping (Bool, String?) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else {
                DispatchQueue.main.async {
                    completion(false, "Speech recognition permission is required for dictation.")
                }
                return
            }
            AVAudioApplication.requestRecordPermission { micGranted in
                DispatchQueue.main.async {
                    if micGranted {
                        completion(true, nil)
                    } else {
                        completion(false, "Microphone permission is required for dictation.")
                    }
                }
            }
        }
    }

    private func beginRecognition() {
        guard let recognizer, recognizer.isAvailable else {
            onError?("Speech recognizer is currently unavailable.")
            onStateChange?(false)
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            onError?("Could not activate audio session for dictation: \(error.localizedDescription)")
            onStateChange?(false)
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        recognitionRequest = request
        tracker.reset()

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        if tapInstalled {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak request] buffer, _ in
            request?.append(buffer)
        }
        tapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stop()
            onError?("Could not start microphone engine for dictation: \(error.localizedDescription)")
            return
        }

        isActive = true
        onStateChange?(true)

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self, self.isActive else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    let delta = result.isFinal
                        ? self.tracker.commitFinal(transcript: text)
                        : self.tracker.update(transcript: text)
                    if !delta.isEmpty {
                        self.onDelta?(delta)
                    }
                    if result.isFinal {
                        self.stop()
                        return
                    }
                }
                if error != nil {
                    self.stop()
                }
            }
        }
    }
}
#endif
