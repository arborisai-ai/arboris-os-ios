import Foundation
import Testing
import GSDXOmni
import GSDXOmniC
import MetalEngine
import SpatialUI
import IntentAndResearch

@Suite("IntentAndResearch — Multimodal Router, Universal Lens MRT, J2000 & Powers of Ten Suite")
struct IntentAndLensTests {

    @Test("Roteamento multimodal: câmera + voz + polegar + prompt acionam SpatialIntent e 0 painéis em idle")
    func multimodalIntentRoutingAndZeroWimpIdle() throws {
        let router = IntentRouter()
        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()

        // 1. Repouso (ST0, sem sinais acionáveis) -> idle -> .none -> estritamente 0 painéis CB-01..CB-06
        let idleResult = router.route(thumb: ThumbSignal(controller: controller))
        #expect(idleResult.kind == .idle)
        #expect(idleResult.spatialIntent == .none)
        #expect(idleResult.lensRecommendation == .none)
        platens.sync(with: controller, overrideIntent: idleResult.spatialIntent)
        #expect(platens.materializedPlatens.isEmpty)

        // 2. Fusão dos 4 sinais simultâneos (Visão + Voz + Polegar + Prompt Rápido) para Construção/CAD
        _ = try controller.handle(.singleTap) // ST2
        _ = try controller.handle(.activateCapsule(.construction)) // ST6 (.construction)

        let buildResult = router.route(
            vision: VisionSignal(distanceMeters: 1.4, focusedObjectLabel: "viga estrutural", confidence: 0.97),
            voice: VoiceSignal(transcript: "dimensionar e construir suporte com BOM", confidence: 0.96),
            thumb: ThumbSignal(controller: controller),
            quickPrompt: QuickPromptSignal(text: "gerar CAD e lista de materiais", confidence: 0.98)
        )
        #expect(buildResult.kind == .build)
        #expect(buildResult.spatialIntent == .construction)
        #expect(buildResult.contributingModalities == [.visionLiDAR, .voice, .thumb, .quickPrompt])
        #expect(buildResult.confidence >= 0.95 && buildResult.confidence <= 1.0)
        #expect(buildResult.probabilisticEnvelope == false)

        platens.sync(with: controller, overrideIntent: buildResult.spatialIntent)
        #expect(platens.materializedIDs == [.cb02MetrologyBOM, .cb06BuildFabrication])

        // 3. Diagnóstico térmico/estrutural multimodal -> metrology (CB-01, CB-02, CB-03)
        let diagResult = router.route(
            vision: VisionSignal(distanceMeters: 1.1, focusedObjectLabel: "parede", confidence: 0.96, hasStructuralAnomaly: true),
            voice: VoiceSignal(transcript: "diagnosticar fissura térmica na parede", confidence: 0.96),
            thumb: ThumbSignal(controller: controller)
        )
        #expect(diagResult.kind == .diagnose)
        #expect(diagResult.spatialIntent == .metrology)
        platens.sync(with: controller, overrideIntent: diagResult.spatialIntent)
        #expect(platens.materializedIDs == [.cb01CaptureTruthmode, .cb02MetrologyBOM, .cb03UniversalLens])

        // 4. Retorno ao repouso ST0 volta imediatamente a 0 painéis
        _ = try controller.handle(.returnToRest)
        let backToIdle = router.route(thumb: ThumbSignal(controller: controller))
        #expect(backToIdle.kind == .idle)
        platens.sync(with: controller, overrideIntent: backToIdle.spatialIntent)
        #expect(platens.materializedPlatens.isEmpty)
    }

    @Test("Lente Universal: alternância, mesclagem normalizada (soma == 1.0), síntese SKILL e FNV-1a determinístico")
    func universalLensSelectBlendSkillAndDeterministicHash() throws {
        var engine = UniversalLensEngine()

        // 1. Alternância imediata
        let bioRecipe = try engine.select(lens: .bioMedical)
        #expect(abs(bioRecipe.weightSum - 1.0) < 1e-6)
        #expect(bioRecipe.mrtWeights.bioMedical == 1.0)
        let bioHash = engine.recipeHash()

        // 2. Mesclagem normalizada de múltiplas lentes simultâneas (Botânica + Mineralogia + Térmica)
        let blended = try engine.blend(weights: [
            .botanySoil: 3.0,
            .mineralogy: 2.0,
            .emThermal: 5.0
        ])
        #expect(abs(blended.weightSum - 1.0) < 1e-6)
        #expect(abs(blended.mrtWeights.totalWeight - 1.0) < 1e-6)
        #expect(abs(blended.mrtWeights.botanySoil - 0.3) < 1e-5)
        #expect(abs(blended.mrtWeights.mineralogy - 0.2) < 1e-5)
        #expect(abs(blended.mrtWeights.emThermal - 0.5) < 1e-5)
        let blendedHash1 = engine.recipeHash()
        #expect(blendedHash1 != bioHash)

        // Determinismo do recipeHash() em nova instância com a mesma receita proporcional
        var engineCopy = UniversalLensEngine()
        _ = try engineCopy.blend(weights: [
            .emThermal: 50.0,
            .botanySoil: 30.0,
            .mineralogy: 20.0
        ])
        #expect(engineCopy.recipeHash() == blendedHash1)

        // 3. Síntese de nova lente SKILL em runtime + integração com header .GSDX v10-OMNI
        let hydroSkill = try engine.synthesizeSkillLens(
            name: "Aquifer Hydrology",
            domain: "hydrology",
            spectralBands: [540.0, 680.0, 860.0, 1610.0]
        )
        let skillBlend = try engine.blend(weights: [
            .botanySoil: 0.4,
            hydroSkill.capability: 0.6
        ])
        #expect(abs(skillBlend.weightSum - 1.0) < 1e-6)
        #expect(abs(skillBlend.mrtWeights.skill - 0.6) < 1e-5)
        #expect(engine.recipeHash() != blendedHash1)

        var header = GsdxHeaderV10Omni()
        engine.applyToHeader(&header)
        #expect(header.active_lens_recipe_hash == engine.recipeHash())
    }

    @Test("Zoom Infinito Powers of Ten (-9.0 -> +11.0), clamp seguro, acoplamento J2000 e Truthmode sem lock")
    func powersOfTenAndCelestialCompassJ2000() throws {
        var zoom = PowersOfTenZoom()
        let observer = try GeographicCoordinate(latitudeDeg: -23.5505, longitudeDeg: -46.6333, altitudeMeters: 760.0)
        // Timestamp fixo determinístico: 2026-12-24T18:55:00Z
        let timestamp: Double = 1_798_138_500.0

        // 1. Transição contínua desde o extremo atômico (-9.0) até arquitetural (+3.0)
        let atomic = try zoom.setScale(exponentM: -9.0)
        #expect(atomic.regime == .atomic)
        #expect(atomic.wasClamped == false)
        #expect(atomic.isCelestialCompassCoupled == false)
        #expect(atomic.probabilisticEnvelope == false)

        // Clamp seguro abaixo do limite mínimo (-15.0 -> -9.0)
        let clampedLow = try zoom.setScale(exponentM: -15.0)
        #expect(clampedLow.scaleExponentM == -9.0)
        #expect(clampedLow.wasClamped == true)
        #expect(clampedLow.regime == .atomic)

        #expect(try zoom.setScale(exponentM: -4.0).regime == .microscopic)
        #expect(try zoom.setScale(exponentM: 0.0).regime == .objectAR)
        #expect(try zoom.setScale(exponentM: 3.0).regime == .architectural)

        // 2. Regime planetário/celestial (>= 5.0) com lock J2000 válido
        let lockedReading = CelestialSensorReading(
            azimuthDeg: 45.0,
            elevationDeg: 35.0,
            observerLocation: observer,
            unixTimestampSeconds: timestamp,
            headingAccuracyDeg: 0.8,
            calibrationConfidence: 0.98
        )
        let planetary = try zoom.setScale(exponentM: 6.0, confidence: 0.98, celestialReading: lockedReading)
        #expect(planetary.regime == .planetary)
        #expect(planetary.isCelestialCompassCoupled == true)
        #expect(planetary.celestialOrientation?.hasCelestialLock == true)
        #expect(planetary.probabilisticEnvelope == false)

        // Valida unitariedade do vetor celestial J2000 e do quatérnio j2000_quat_wxyz
        if let orient = planetary.celestialOrientation {
            let v = orient.celestialUnitVector
            let vNorm = (v.x * v.x + v.y * v.y + v.z * v.z).squareRoot()
            #expect(abs(vNorm - 1.0) < 1e-6)
            let q = orient.j2000QuatWXYZ
            let qNorm = (q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w).squareRoot()
            #expect(abs(qNorm - 1.0) < 1e-5)
            #expect(orient.rightAscensionDeg >= 0.0 && orient.rightAscensionDeg < 360.0)
            #expect(orient.declinationDeg >= -90.0 && orient.declinationDeg <= 90.0)
        }

        // 3. Regime celestial extremo (+11.0) e clamp superior (+18.0 -> +11.0) SEM lock -> Truthmode probabilístico
        let unlockedReading = CelestialSensorReading(
            azimuthDeg: 180.0,
            elevationDeg: 60.0,
            observerLocation: observer,
            unixTimestampSeconds: timestamp,
            headingAccuracyDeg: 8.5,
            calibrationConfidence: 0.70
        )
        let celestialClamped = try zoom.setScale(exponentM: 18.0, confidence: 0.99, celestialReading: unlockedReading)
        #expect(celestialClamped.scaleExponentM == 11.0)
        #expect(celestialClamped.wasClamped == true)
        #expect(celestialClamped.regime == .celestial)
        #expect(celestialClamped.isCelestialCompassCoupled == true)
        #expect(celestialClamped.celestialOrientation?.hasCelestialLock == false)
        #expect(celestialClamped.probabilisticEnvelope == true)

        // Gravação direta de scale_exponent_m e j2000_quat_wxyz no header .GSDX v10-OMNI
        var header = GsdxHeaderV10Omni()
        zoom.applyToHeader(&header)
        #expect(header.scale_exponent_m == 11.0)
    }

    @Test("Presença dos 4 shaders .metal no MetalShaderCatalog (Splat2D3D4D, MotherDropSDF, UniversalLensMRT, PowersOfTenZoom)")
    func allFourMetalShadersAreBundled() throws {
        let expected = [
            "Splat2D3D4D",
            "MotherDropSDF",
            "UniversalLensMRT",
            "PowersOfTenZoom"
        ]
        for name in expected {
            #expect(MetalShaderCatalog.requiredShaderNames.contains(name))
        }

        for name in expected {
            let url = MetalShaderCatalog.shaderURL(named: name)
            #expect(url != nil, "Shader \(name).metal não encontrado no Bundle.module")
            let source = try MetalShaderCatalog.shaderSource(named: name)
            #expect(!source.isEmpty)
        }

        let mrtSrc = try MetalShaderCatalog.shaderSource(named: MetalShaderCatalog.universalLensMRTName)
        #expect(mrtSrc.contains("UniversalLensMRTOut"))
        #expect(mrtSrc.contains("[[color(0)]]"))
        #expect(mrtSrc.contains("[[color(3)]]"))
        #expect(mrtSrc.contains("universal_lens_mrt_fragment"))

        let zoomSrc = try MetalShaderCatalog.shaderSource(named: MetalShaderCatalog.powersOfTenZoomName)
        #expect(zoomSrc.contains("powers_of_ten_fragment"))
        #expect(zoomSrc.contains("scaleExponentM"))
        #expect(zoomSrc.contains("hasCelestialLock"))
    }
}
