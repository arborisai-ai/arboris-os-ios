#if canImport(SwiftUI) && canImport(UIKit) && canImport(MetalKit)
import Foundation
import SwiftUI
import UIKit
import MetalKit

/// Entry point iOS 100% Viewport3D em tela cheia — 0% botões, barras ou overlays 2D.
/// Conecta `MetalLiveRenderer` (120 FPS), `VoiceIntentBridge` (full-duplex) e `GSDXShareCoordinator`.
@main
struct ArborisAppMain: App {
    private let orchestrator = SpatialSessionOrchestrator()

    var body: some Scene {
        WindowGroup {
            Viewport3DMetalHost(orchestrator: orchestrator)
                .ignoresSafeArea()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
                .onAppear {
                    orchestrator.startSession()
                }
                .onDisappear {
                    orchestrator.pauseSession()
                }
        }
    }
}

/// Host puro de `MTKView` em tela cheia conectado ao `MetalLiveRenderer` (120 FPS):
/// toques na zona do polegar dirigem exclusivamente a Gota-Mãe (`MotherDropController`),
/// e toques fora da zona do polegar disparam `SpatialRaycaster` sobre `CB-01..CB-06` e âncoras 3D.
private struct Viewport3DMetalHost: UIViewRepresentable {
    let orchestrator: SpatialSessionOrchestrator

    func makeCoordinator() -> Coordinator {
        Coordinator(orchestrator: orchestrator)
    }

    func makeUIView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let view = MTKView(frame: .zero, device: device)
        view.backgroundColor = .black
        view.isMultipleTouchEnabled = true
        if device != nil {
            orchestrator.attach(to: view)
        }

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleSingleTap(_:))
        )
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleUltraScanLongPress(_:))
        )
        longPress.minimumPressDuration = 0.55

        let pinch = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )

        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(longPress)
        view.addGestureRecognizer(pinch)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        _ = uiView
        _ = context
    }

    @MainActor
    final class Coordinator: NSObject {
        private let orchestrator: SpatialSessionOrchestrator

        init(orchestrator: SpatialSessionOrchestrator) {
            self.orchestrator = orchestrator
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let pt = normalizedBottomUp(gesture.location(in: view), in: view.bounds.size)
            orchestrator.handleThumbSingleTap(normalizedBottomUp: pt)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            let pt = normalizedBottomUp(gesture.location(in: view), in: view.bounds.size)
            orchestrator.handleThumbDoubleTap(normalizedBottomUp: pt)
        }

        @objc func handleUltraScanLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let view = gesture.view else { return }
            let pt = normalizedBottomUp(gesture.location(in: view), in: view.bounds.size)
            orchestrator.handleThumbLongPressUltraScan(normalizedBottomUp: pt)
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed else { return }
            let scale = Float(max(0.01, gesture.scale))
            let deltaDecades = -log10(scale)
            gesture.scale = 1.0
            orchestrator.handleScalePinch(deltaDecades: deltaDecades)
        }

        private func normalizedBottomUp(_ location: CGPoint, in size: CGSize) -> SIMD2<Float> {
            let width = max(1.0, size.width)
            let height = max(1.0, size.height)
            let u = Float(location.x / width)
            let v = Float(1.0 - (location.y / height))
            return SIMD2<Float>(u, v)
        }
    }
}
#endif
