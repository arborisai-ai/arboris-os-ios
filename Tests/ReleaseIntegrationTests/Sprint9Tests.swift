import Foundation
import Testing
import MetalEngine
import SpatialUI
import IntentAndResearch

@Suite("Sprint 9 — Diegetic 3D Metal Text, Procedural 5x7 Atlas & 6 Shaders Suite")
struct Sprint9Tests {

    @Test("Alinhamento exato de DiegeticGlyphInstanceGPU == 32 bytes (alinhado em 16 B)")
    func diegeticGlyphStructSizeAndAlignment() {
        #expect(MemoryLayout<DiegeticGlyphInstanceGPU>.stride == 32)
        #expect(MemoryLayout<DiegeticGlyphInstanceGPU>.size == 32)
        #expect(MemoryLayout<DiegeticGlyphInstanceGPU>.alignment == 16)
    }

    @Test("MetalShaderCatalog: presença exata dos 6 shaders .metal incluindo DiegeticText3D")
    func sixBundledMetalShadersPresent() throws {
        let expected = [
            "Splat2D3D4D",
            "MotherDropSDF",
            "UniversalLensMRT",
            "PowersOfTenZoom",
            "MagneticPlatensAndAnchors",
            "DiegeticText3D"
        ]
        #expect(MetalShaderCatalog.requiredShaderNames == expected)

        for name in expected {
            #expect(MetalShaderCatalog.shaderURL(named: name) != nil, "Shader \(name).metal ausente")
            let src = try MetalShaderCatalog.shaderSource(named: name)
            #expect(!src.isEmpty)
        }

        let textSrc = try MetalShaderCatalog.shaderSource(named: MetalShaderCatalog.diegeticText3DName)
        #expect(textSrc.contains("static_assert(sizeof(DiegeticGlyphInstanceGPU) == 32"))
        #expect(textSrc.contains("diegetic_text_vertex"))
        #expect(textSrc.contains("diegetic_text_fragment"))
        #expect(textSrc.contains("sampleGrid5x7"))
    }

    @Test("DiegeticGlyphAtlas + DiegeticTextPacker: máscaras 5x7, cor Truthmode (esmeralda vs âmbar) e 0 glifos em ST0/ST4")
    func atlasPackerTruthmodeAndZeroGlyphsAtRest() throws {
        // Verifica cobertura procedural de A-Z, 0-9 e símbolos canônicos sem fontes externas
        let requiredChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-+:/%^"
        for ch in requiredChars {
            let mask = DiegeticGlyphAtlas.bitmapMask(for: ch)
            #expect(mask != 0, "Máscara 5x7 vazia para caractere '\(ch)'")
        }
        #expect(DiegeticGlyphAtlas.bitmapMask(for: " ") == 0)

        let arena = try MetalArenaAllocator(capacityBytes: 8192)
        let lines = [
            DiegeticTextLine(
                text: "U95: 0.42 MM",
                originWorld: SIMD3<Float>(0, 0, -1.45),
                truthmodeVerified: true
            ),
            DiegeticTextLine(
                text: "PROB 10^6.5",
                originWorld: SIMD3<Float>(0, -0.1, -1.45),
                truthmodeVerified: false
            )
        ]

        let packed = try DiegeticTextPacker.pack(lines: lines, into: arena)
        let expectedCount = DiegeticTextPacker.renderableGlyphCount(in: lines)
        #expect(expectedCount == 10 + 10) // sem espaços
        #expect(packed?.buffer.count == expectedCount)
        #expect(packed?.byteOffset == 0)

        if let buf = packed?.buffer {
            // Primeiros 10 glifos: verificados (esmeralda)
            for idx in 0..<10 {
                #expect(buf[idx].truthmodeVerified == true)
                #expect(buf[idx].packedRGBA8 == DiegeticGlyphAtlas.truthmodeEmeraldRGBA8)
                #expect(buf[idx].glyphMask5x7 != 0)
            }
            // Últimos 10 glifos: probabilísticos / não verificados (âmbar)
            for idx in 10..<20 {
                #expect(buf[idx].truthmodeVerified == false)
                #expect(buf[idx].packedRGBA8 == DiegeticGlyphAtlas.truthmodeAmberRGBA8)
                #expect(buf[idx].glyphMask5x7 != 0)
            }
        }

        // Em ST0 (repouso) e ST4 (Silêncio Zen): estritamente 0 glifos empacotados
        arena.resetFrame()
        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()
        let store = try SecondBrainStore()
        try store.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/node.gsdx",
            anchorXYZ: SIMD3<Float>(0, 0, 1.0),
            label: "Viga A1",
            category: .structure,
            measurementsMM: ["width": 4500.0]
        ))

        platens.sync(with: controller)
        let st0Glyphs = try SpatialScenePacker.packDiegeticGlyphs(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: .zero,
            telemetry: DiegeticTelemetrySnapshot(),
            into: arena
        )
        #expect(st0Glyphs == nil)
        #expect(arena.usedBytes == 0)

        _ = try controller.handle(.holdZen) // ST4 Silêncio Zen
        platens.sync(with: controller)
        let st4Glyphs = try SpatialScenePacker.packDiegeticGlyphs(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: .zero,
            telemetry: DiegeticTelemetrySnapshot(),
            into: arena
        )
        #expect(st4Glyphs == nil)
        #expect(arena.usedBytes == 0)
    }

    @Test("SpatialScenePacker: empacotamento integrado de CB-01/CB-02/CB-03/CB-06 e âncoras SecondBrain na arena Heap Zero")
    func spatialScenePackerDiegeticGlyphIntegration() throws {
        let arena = try MetalArenaAllocator(capacityBytes: 32_768)
        let originalBase = Int(bitPattern: arena.baseAddress)

        var controller = MotherDropController()
        var platens = MagneticPlatenSystem()
        let store = try SecondBrainStore()
        try store.upsert(SpatialMemoryNode(
            gsdxFilePath: "/local/araucaria.gsdx",
            anchorXYZ: SIMD3<Float>(0.5, 0.2, 1.5),
            label: "Araucária Sul",
            category: .plant,
            measurementsMM: ["height": 3200.0]
        ))

        // 1. Metrologia ativa -> CB-01, CB-02, CB-03 + âncora próxima do SecondBrainStore
        _ = try controller.handle(.doubleTap) // ST3 (.metrology -> CB-01, CB-02, CB-03)
        platens.sync(with: controller)

        let telemetry = DiegeticTelemetrySnapshot(
            truthmodeU95Mm: 0.45,
            truthmodeVerified: true,
            activeLensLabel: "LN-02 BOTANY",
            scaleExponentM: 6.0,
            isCelestialCoupled: true,
            hasCelestialLock: false, // força âmbar probabilístico em CB-03
            gsdxSplatCount: 1024,
            gsdxCRC64Valid: true,
            bomTotalVolumeCM3: 324_000.0,
            bomTotalMassG: 194_400.0
        )

        let expectedLines = SpatialScenePacker.buildDiegeticTextLines(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: SIMD3<Float>(0, 0, 1.5),
            telemetry: telemetry
        )
        // CB-01 (2 linhas) + CB-02 (2 linhas) + CB-03 (2 linhas) + 1 âncora SecondBrain = 7 linhas
        #expect(expectedLines.count == 7)
        #expect(expectedLines.contains { $0.text.contains("U95: 0.45 MM") })
        #expect(expectedLines.contains { $0.text.contains("10^6.0 M J2000 PROB") && $0.truthmodeVerified == false })
        #expect(expectedLines.contains { $0.isBillboard && $0.text.contains("3200 MM") })

        let packedGlyphs = try SpatialScenePacker.packDiegeticGlyphs(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: SIMD3<Float>(0, 0, 1.5),
            telemetry: telemetry,
            into: arena
        )
        let expectedGlyphCount = DiegeticTextPacker.renderableGlyphCount(in: expectedLines)
        #expect(packedGlyphs?.count == expectedGlyphCount)
        #expect(arena.usedBytes == expectedGlyphCount * MemoryLayout<DiegeticGlyphInstanceGPU>.stride)
        #expect(Int(bitPattern: arena.baseAddress) == originalBase)

        // 2. Construção ativa -> CB-02 e CB-06 (resumo .GSDX + CRC + BOM)
        arena.resetFrame()
        _ = try controller.handle(.activateCapsule(.construction))
        platens.sync(with: controller)
        let buildLines = SpatialScenePacker.buildDiegeticTextLines(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: SIMD3<Float>(0, 0, 1.5),
            telemetry: telemetry
        )
        #expect(buildLines.contains { $0.text == "GSDX 1024 CRC:OK" })
        #expect(buildLines.contains { $0.text.contains("V:324000") && $0.text.contains("M:194400G") })

        let buildGlyphs = try SpatialScenePacker.packDiegeticGlyphs(
            controller: controller,
            platenSystem: platens,
            secondBrain: store,
            near: SIMD3<Float>(0, 0, 1.5),
            telemetry: telemetry,
            into: arena
        )
        #expect(buildGlyphs?.count == DiegeticTextPacker.renderableGlyphCount(in: buildLines))
        #expect(Int(bitPattern: arena.baseAddress) == originalBase)
    }
}
