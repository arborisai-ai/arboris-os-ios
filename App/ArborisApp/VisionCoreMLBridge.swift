#if canImport(Vision) && canImport(CoreVideo)
import Foundation
import Vision
import CoreVideo
import IntentAndResearch

/// Caixa `Sendable` somente leitura para transporte seguro de `CVPixelBuffer` (ARC) até a fila do Neural Engine.
private final class ReadOnlyPixelBufferBox: @unchecked Sendable {
    let pixelBuffer: CVPixelBuffer

    init(_ pixelBuffer: CVPixelBuffer) {
        self.pixelBuffer = pixelBuffer
    }
}

/// Ponte de Visão On-Device 100% offline usando `VNClassifyImageRequest` (Neural Engine da Apple, $0/mês),
/// com throttle térmico estrito (máximo 2 Hz / 500 ms) fora da thread principal e fora do loop de 120 FPS.
public final class VisionCoreMLBridge: @unchecked Sendable {
    /// Intervalo mínimo térmico entre inferências (500 ms = máximo 2 Hz).
    public static let minimumInferenceIntervalSeconds: TimeInterval = 0.50

    private let mapper: RuleBasedVisualMapper
    private let inferenceQueue = DispatchQueue(label: "ai.arboris.os.vision.ane", qos: .utility)
    private let lock = NSLock()
    private var lastInferenceUptime: TimeInterval = 0.0
    private var isInferring: Bool = false

    public init(mapper: RuleBasedVisualMapper = RuleBasedVisualMapper()) {
        self.mapper = mapper
    }

    /// Submete `ARFrame.capturedImage` respeitando throttle térmico <= 2 Hz.
    /// Retorna imediatamente em O(1) se ainda dentro da janela de 500 ms ou com inferência em andamento.
    public func submitFrameIfReady(
        pixelBuffer: CVPixelBuffer,
        onResult: @escaping @Sendable (VisualClassificationResult) -> Void
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let canStart = !isInferring && (now - lastInferenceUptime >= Self.minimumInferenceIntervalSeconds)
        if canStart {
            isInferring = true
            lastInferenceUptime = now
        }
        lock.unlock()

        guard canStart else { return }

        let box = ReadOnlyPixelBufferBox(pixelBuffer)
        let localMapper = mapper

        inferenceQueue.async { [weak self] in
            defer {
                self?.markInferenceFinished()
            }

            let request = VNClassifyImageRequest()
            let handler = VNImageRequestHandler(
                cvPixelBuffer: box.pixelBuffer,
                orientation: .right,
                options: [:]
            )
            do {
                try handler.perform([request])
                guard let topObservation = request.results?.first else {
                    return
                }
                let result = localMapper.classify(
                    rawIdentifier: topObservation.identifier,
                    confidence: topObservation.confidence
                )
                onResult(result)
            } catch {
                // Falha silenciosa segura: nunca interrompe a sessão ARKit/Metal em 120 FPS.
            }
        }
    }

    private func markInferenceFinished() {
        lock.lock()
        isInferring = false
        lock.unlock()
    }
}
#endif
