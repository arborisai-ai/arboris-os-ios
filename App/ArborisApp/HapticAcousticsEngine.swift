import Foundation
import SpatialUI
#if canImport(CoreHaptics)
import CoreHaptics
#endif

/// Padrões táteis físicos mapeados às transições cinéticas da Gota-Mãe (ST0–ST8).
public enum MotherDropHapticPattern: Sendable, Equatable {
    case meniscusAwaken      // ST0 -> ST1
    case radialMenuBloom     // ST2
    case metrologyCompass    // ST3
    case zenSilence          // ST4
    case lidarUltraScan      // ST7
    case powersOfTenDetent   // ST8
    case returnToRest        // -> ST0
}

/// Motor háptico e acústico tátil para a Gota-Mãe (CoreHaptics no iOS com fallback seguro).
@MainActor
public final class HapticAcousticsEngine {
    #if canImport(CoreHaptics)
    private var engine: CHHapticEngine?
    #endif
    private var isEngineRunning: Bool = false

    public init() {}

    /// Prepara o motor `CHHapticEngine` caso o hardware iOS ofereça suporte a háptica avançada.
    public func prepareEngineIfSupported() {
        #if canImport(CoreHaptics)
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            return
        }
        do {
            let hapticEngine = try CHHapticEngine()
            hapticEngine.playsHapticsOnly = true
            Self.installLifecycleHandlers(on: hapticEngine, owner: self)
            try hapticEngine.start()
            self.engine = hapticEngine
            self.isEngineRunning = true
        } catch {
            self.engine = nil
            self.isEngineRunning = false
        }
        #endif
    }

    /// Dispara o padrão háptico correspondente à transição para um estado da FSM ST0–ST8.
    public func playTransition(to state: MotherDropState) {
        switch state {
        case .st0Quiescent:
            play(.returnToRest)
        case .st1FovealMeniscus:
            play(.meniscusAwaken)
        case .st2RadialMenu:
            play(.radialMenuBloom)
        case .st3MetrologyCompass:
            play(.metrologyCompass)
        case .st4ZenSilence:
            play(.zenSilence)
        case .st5SecondBrain, .st6ActiveCapsule:
            play(.radialMenuBloom)
        case .st7UltraScan:
            play(.lidarUltraScan)
        case .st8PowersOfTen:
            play(.powersOfTenDetent)
        }
    }

    /// Executa um padrão tátil explícito; opera em modo no-op seguro se CoreHaptics não estiver disponível.
    public func play(_ pattern: MotherDropHapticPattern) {
        #if canImport(CoreHaptics)
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            return
        }
        if !isEngineRunning {
            if engine == nil {
                prepareEngineIfSupported()
            } else {
                restartEngine()
            }
        }
        guard let engine else { return }

        let events = makeEvents(for: pattern)
        guard !events.isEmpty else { return }
        do {
            let hapticPattern = try CHHapticPattern(events: events, parameters: [])
            let player = try engine.makePlayer(with: hapticPattern)
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Falha silenciosa segura: nunca interrompe o loop de 120 FPS da viewport 3D.
        }
        #else
        _ = pattern
        #endif
    }

    private func markEngineStopped() {
        isEngineRunning = false
    }

    #if canImport(CoreHaptics)
    /// Instala callbacks de ciclo de vida do `CHHapticEngine` fora do isolamento `@MainActor`
    /// para evitar `_swift_task_checkIsolatedSwift` na fila XPC background do CoreHaptics.
    nonisolated private static func installLifecycleHandlers(
        on hapticEngine: CHHapticEngine,
        owner: HapticAcousticsEngine
    ) {
        hapticEngine.resetHandler = { [weak owner] in
            Task { @MainActor [weak owner] in
                owner?.restartEngine()
            }
        }
        hapticEngine.stoppedHandler = { [weak owner] _ in
            Task { @MainActor [weak owner] in
                owner?.markEngineStopped()
            }
        }
    }
    #endif

    private func restartEngine() {
        #if canImport(CoreHaptics)
        guard let engine else { return }
        do {
            try engine.start()
            isEngineRunning = true
        } catch {
            isEngineRunning = false
        }
        #endif
    }

    #if canImport(CoreHaptics)
    private func makeEvents(for pattern: MotherDropHapticPattern) -> [CHHapticEvent] {
        switch pattern {
        case .meniscusAwaken:
            return [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.35),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.25)
                    ],
                    relativeTime: 0.0
                )
            ]
        case .radialMenuBloom:
            return [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55)
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.45),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.70)
                    ],
                    relativeTime: 0.055
                )
            ]
        case .metrologyCompass:
            return [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.50),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.40)
                    ],
                    relativeTime: 0.0,
                    duration: 0.08
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.85),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                    ],
                    relativeTime: 0.09
                )
            ]
        case .lidarUltraScan:
            return [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.75),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65)
                    ],
                    relativeTime: 0.0,
                    duration: 0.14
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.92),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.80)
                    ],
                    relativeTime: 0.15
                )
            ]
        case .powersOfTenDetent:
            return [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.55),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.90)
                    ],
                    relativeTime: 0.0
                )
            ]
        case .zenSilence, .returnToRest:
            return [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.25),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.15)
                    ],
                    relativeTime: 0.0
                )
            ]
        }
    }
    #endif
}
