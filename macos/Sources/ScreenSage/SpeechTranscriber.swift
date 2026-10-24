@preconcurrency import AVFoundation
@preconcurrency import Speech

@MainActor
final class SpeechTranscriber {
    enum TranscriptionError: LocalizedError {
        case microphoneDenied
        case speechDenied
        case speechUnavailable
        case audioUnavailable

        var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                "Allow microphone access in System Settings, then try again."
            case .speechDenied:
                "Allow speech recognition in System Settings, then try again."
            case .speechUnavailable:
                "Speech recognition is unavailable right now."
            case .audioUnavailable:
                "ScreenSage could not start the microphone."
            }
        }
    }

    private let recognizer = SFSpeechRecognizer(locale: .current)
    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var finishTask: Task<Void, Never>?
    private var continuation: CheckedContinuation<String, Never>?
    private var transcript = ""
    private var hasInputTap = false

    private(set) var isRecording = false

    func start(
        onAudioPower: @escaping @MainActor @Sendable (CGFloat) -> Void,
        onTranscript: @escaping @MainActor @Sendable (String) -> Void
    ) async throws {
        cancel()
        try await authorize()
        guard let recognizer, recognizer.isAvailable else {
            throw TranscriptionError.speechUnavailable
        }

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw TranscriptionError.audioUnavailable
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        transcript = ""

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinished = result?.isFinal == true || error != nil
            Task { @MainActor in
                if let text { onTranscript(text) }
                self?.receive(text: text, isFinished: isFinished)
            }
        }

        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
            request.append(buffer)
            let level = Self.audioPower(in: buffer)
            Task { @MainActor in onAudioPower(level) }
        }
        hasInputTap = true

        do {
            audioEngine.prepare()
            try audioEngine.start()
            isRecording = true
        } catch {
            cancel()
            throw TranscriptionError.audioUnavailable
        }
    }

    func stop() async -> String {
        guard request != nil else { return transcript.trimmingCharacters(in: .whitespacesAndNewlines) }
        stopAudio()
        request?.endAudio()

        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            finishTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        }
    }

    func cancel() {
        stopAudio()
        finishTask?.cancel()
        finishTask = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        continuation?.resume(returning: "")
        continuation = nil
        transcript = ""
    }

    nonisolated private static func audioPower(in buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count {
            sum += samples[index] * samples[index]
        }
        let rootMeanSquare = sqrt(sum / Float(count))
        return CGFloat(min(max(rootMeanSquare * 10.2, 0), 1))
    }

    private func authorize() async throws {
        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speechStatus == .authorized else {
            throw TranscriptionError.speechDenied
        }

        let microphoneAllowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphoneAllowed = true
        case .notDetermined:
            microphoneAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        default:
            microphoneAllowed = false
        }
        guard microphoneAllowed else {
            throw TranscriptionError.microphoneDenied
        }
    }

    private func receive(text: String?, isFinished: Bool) {
        if let text { transcript = text }
        if isFinished, continuation != nil { finish() }
    }

    private func stopAudio() {
        if audioEngine.isRunning { audioEngine.stop() }
        if hasInputTap {
            audioEngine.inputNode.removeTap(onBus: 0)
            hasInputTap = false
        }
        isRecording = false
    }

    private func finish() {
        guard let continuation else { return }
        self.continuation = nil
        finishTask?.cancel()
        finishTask = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        request = nil
        let result = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = ""
        continuation.resume(returning: result)
    }
}
