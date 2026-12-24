import Foundation
import Testing
import SpatialUI
import MetalEngine

@Suite("SpatialUI — MotherDrop FSM ST0–ST8 & Zero-WIMP Platens Suite")
struct SpatialUITests {

    @Test("FSM ST0–ST8: transições válidas da Gota-Mãe na base, bloqueio de saltos inválidos e retorno seguro a ST0")
    func motherDropFSMTransitionsAndSafeReturn() throws {
        var controller = MotherDropController(handedness: .center)
        #expect(controller.state == .st0Quiescent)
        #expect(controller.liquidDockProjection.expansion == 0.0)
        #expect(controller.liquidDockProjection.visibleCapsuleCount == 0)

        // ST0 -> ST1 (Foveal/Menisco)
        #expect(try controller.handle(.hoverOrTouchProximity) == .st1FovealMeniscus)
        // ST1 -> ST2 (Menu Radial 1-Clique)
        #expect(try controller.handle(.singleTap) == .st2RadialMenu)
        #expect(controller.liquidDockProjection.visibleCapsuleCount == 6)
        // ST2 -> ST3 (Metrologia/Bússola 2-Cliques)
        #expect(try controller.handle(.doubleTap) == .st3MetrologyCompass)
        // ST3 -> ST7 (Ultra-Scan)
        #expect(try controller.handle(.startUltraScan) == .st7UltraScan)
        // ST7 -> ST2 -> ST5 (Second Brain)
        #expect(try controller.handle(.singleTap) == .st2RadialMenu)
        #expect(try controller.handle(.openSecondBrain) == .st5SecondBrain)
        // ST5 -> ST6 (Cápsula Ativa)
        #expect(try controller.handle(.activateCapsule(.construction)) == .st6ActiveCapsule)
        // ST6 -> ST8 (Powers of Ten)
        #expect(try controller.handle(.enterPowersOfTen(scaleExponentM: -6.0)) == .st8PowersOfTen)
        #expect(controller.scaleExponentM == -6.0)
        // ST8 -> ST4 (Silêncio Zen)
        #expect(try controller.handle(.holdZen) == .st4ZenSilence)
        #expect(controller.liquidDockProjection.expansion == 0.0)

        // Em ST4 (Silêncio Zen), salto direto para ST7 (Ultra-Scan) deve ser rejeitado
        #expect(throws: MotherDropTransitionError.invalidTransition(from: .st4ZenSilence, event: .startUltraScan)) {
            _ = try controller.handle(.startUltraScan)
        }

        // Retorno seguro a ST0
        #expect(try controller.handle(.returnToRest) == .st0Quiescent)
        #expect(controller.activeIntent == .none)
        #expect(controller.scaleExponentM == 0.0)
        #expect(controller.liquidDockProjection.visibleCapsuleCount == 0)
    }

    @Test("Zero-WIMP estrito: 0 painéis em ST0 e materialização seletiva de CB-01..CB-06 por intenção")
    func zeroWimpSelectivePlatenMaterialization() throws {
        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()

        // Em repouso ST0: estritamente 0 painéis materializados (mesmo se overrideIntent for passado)
        platens.sync(with: controller, overrideIntent: .capture)
        #expect(platens.materializedPlatens.isEmpty)
        #expect(platens.platens.values.allSatisfy { $0.uses2DOverlay == false })

        // Dispara intenção de Captura (ST7 Ultra-Scan) -> apenas CB-01 e CB-02
        _ = try controller.handle(.singleTap) // ST2
        _ = try controller.handle(.startUltraScan) // ST7 (.capture)
        platens.sync(with: controller)
        #expect(platens.materializedIDs == [.cb01CaptureTruthmode, .cb02MetrologyBOM])
        #expect(platens.materializedPlatens.allSatisfy { $0.magneticAttractionStrength > 0.0 && !$0.uses2DOverlay })

        // Dispara intenção de Pesquisa -> apenas CB-03, CB-04 e CB-05
        _ = try controller.handle(.singleTap) // ST2
        _ = try controller.handle(.activateCapsule(.research)) // ST6 (.research)
        platens.sync(with: controller)
        #expect(platens.materializedIDs == [.cb03UniversalLens, .cb04ResearchKnowledge, .cb05SecondBrainGraph])

        // Dispara intenção de Construção -> apenas CB-02 e CB-06
        _ = try controller.handle(.activateCapsule(.construction)) // ST6 (.construction)
        platens.sync(with: controller)
        #expect(platens.materializedIDs == [.cb02MetrologyBOM, .cb06BuildFabrication])

        // Retorno a ST0 desmaterializa imediatamente todos os painéis (volta a 0)
        _ = try controller.handle(.returnToRest)
        platens.sync(with: controller)
        #expect(platens.materializedPlatens.isEmpty)
    }

    @Test("Alcance do polegar: Gota-Mãe ancorada na zona inferior ergonômica da viewport 3D")
    func motherDropErgonomicThumbReachCoordinates() {
        for handedness in [ThumbHandedness.center, .leftThumb, .rightThumb] {
            let controller = MotherDropController(handedness: handedness)
            let anchor = controller.thumbAnchor

            #expect(anchor.isWithinErgonomicThumbReach == true)
            #expect(anchor.normalizedV >= 0.05 && anchor.normalizedV <= 0.25)
            #expect(anchor.ndcPosition.y < -0.50)
            #expect(anchor.viewportPositionMeters.z > 0.0)
        }

        // Coordenada no topo da tela (estilo HUD clássico) deve falhar o critério ergonômico do polegar
        let topHudAnchor = ThumbZoneAnchor(normalizedU: 0.50, normalizedV: 0.92)
        #expect(topHudAnchor.isWithinErgonomicThumbReach == false)
    }
}
