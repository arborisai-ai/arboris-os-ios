#if canImport(Speech) && canImport(AVFoundation)
import Foundation
import Speech
import AVFoundation

/// Ponte thread-safe para alimentar `SFSpeechAudioBufferRecognitionRequest` a partir da thread de áudio
/// em tempo real de `AVAudioEngine` sob Swift 6 Strict Concurrency.
private final class SpeechAudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private weak var request: SFSpeechAudioBufferRecognitionRequest?

    func attach(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let activeRequest = request
        lock.unlock()
        activeRequest?.append(buffer)
    }
}

/// Ponte de Voz Full-Duplex (pt-BR, on-device quando disponível) com captura contínua via
/// `AVAudioEngine` + `SFSpeechRecognizer` e resposta falada via `AVSpeechSynthesizer`
/// com **barge-in imediato** (interrompe a fala no instante em que o operador volta a falar ou toca na Gota-Mãe).
@MainActor
public final class VoiceIntentBridge: NSObject {
    public typealias TranscriptHandler = @MainActor (_ transcript: String, _ confidence: Float, _ isFinal: Bool) -> Void

    private let audioEngine = AVAudioEngine()
    private let speechRecognizer: SFSpeechRecognizer?
    private let synthesizer = AVSpeechSynthesizer()
    private let tapBridge = SpeechAudioTapBridge()

    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var isListening: Bool = false

    public var onTranscript: TranscriptHandler?

    public override init() {
        self.speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "pt-BR"))
        super.init()
    }

    /// Solicita autorização de reconhecimento de fala e inicia a escuta contínua se autorizado.
    public func requestAuthorizationAndStart() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            let isAuthorized = (status == .authorized)
            Task { @MainActor [weak self] in
                guard let self, isAuthorized else { return }
                self.startListening()
            }
        }
    }

    /// Inicia captura contínua de áudio em `pt-BR` priorizando reconhecimento on-device.
    public func startListening() {
        guard !isListening,
              let recognizer = speechRecognizer,
              recognizer.isAvailable else {
            return
        }

        stopListening()

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .defaultToSpeaker]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            return
        }
        #endif

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.recognitionRequest = request
        tapBridge.attach(request)

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.channelCount > 0 else {
            stopListening()
            return
        }

        let bridge = tapBridge
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            bridge.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            stopListening()
            return
        }

        isListening = true
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString ?? ""
            let isFinal = result?.isFinal ?? false
            let hasError = (error != nil)
            let segments = result?.bestTranscription.segments ?? []
            let confidence: Float = if segments.isEmpty {
                0.90
            } else {
                segments.map(\.confidence).reduce(0, +) / Float(segments.count)
            }

            Task { @MainActor [weak self] in
                self?.handleRecognitionUpdate(
                    transcript: text,
                    confidence: confidence,
                    isFinal: isFinal,
                    hasError: hasError
                )
            }
        }
    }

    /// Encerra a captura de voz e libera o tap de áudio com segurança.
    public func stopListening() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        tapBridge.attach(nil)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
    }

    /// Emite resposta falada curta em `pt-BR` (interrompível imediatamente via barge-in).
    public func speakShortResponse(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        interruptForBargeIn()

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    /// Barge-in imediato: silencia o sintetizador no instante em que o operador fala ou toca na Gota-Mãe.
    public func interruptForBargeIn() {
        if synthesizer.isSpeaking {
            _ = synthesizer.stopSpeaking(at: .immediate)
        }
    }

    private func handleRecognitionUpdate(
        transcript: String,
        confidence: Float,
        isFinal: Bool,
        hasError: Bool
    ) {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            // Barge-in automático assim que o operador começa a falar
            interruptForBargeIn()
            let normalizedConfidence = confidence > 0 ? min(1.0, max(0.0, confidence)) : 0.90
            onTranscript?(trimmed, normalizedConfidence, isFinal)
        }

        if hasError || isFinal {
            stopListening()
        }
    }
}
#endif
