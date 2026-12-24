import Foundation
import Testing
import GSDXOmni
import GSDXOmniC

@Suite("GSDX v10-OMNI Binary & Integrity Suite")
struct GSDXOmniTests {

    @Test("Alinhamento std430 exato (256 B / 24 B / 64 B)")
    func structSizesAreExact() {
        #expect(MemoryLayout<GsdxHeaderV10Omni>.stride == 256)
        #expect(MemoryLayout<GsdxSplat24B>.stride == 24)
        #expect(MemoryLayout<GsdxParametricItem64B>.stride == 64)
    }

    @Test("Round-trip mmap com splats 24B + BOM paramétrico")
    func roundTripMmapAndBOM() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_\(UUID().uuidString).gsdx")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var splat = GsdxSplat24B()
        splat.pos_xyz = (0.12, 0.34, 1.45)
        splat.rgba_sh0 = (255, 180, 40, 255)

        var bom = GsdxParametricItem64B()
        bom.primitive_id = 1
        bom.primitive_type = 0
        bom.material_code = 101
        bom.dimensions_mm = (4500, 6000, 120)
        bom.volume_cm3 = 324000.0
        bom.estimated_mass_g = 194400.0
        bom.tolerance_mm = 0.5

        try GSDXOmniWriter().write(to: tmp, splats: [splat], parametricItems: [bom])
        let doc = try GSDXOmniReader().read(from: tmp)

        #expect(doc.splats.count == 1)
        #expect(doc.splats[0].pos_xyz.2 == 1.45)
        #expect(doc.parametricItems.count == 1)
        #expect(doc.totalVolumeCm3 == 324000.0)
        #expect(doc.totalEstimatedMassG == 194400.0)
    }

    @Test("Teste destrutivo: inversão de 1 bit deve ser rejeitada pelo CRC-64/XZ")
    func bitFlipIsRejected() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("bitflip_\(UUID().uuidString).gsdx")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var splat = GsdxSplat24B()
        splat.pos_xyz = (1.0, 2.0, 3.0)
        try GSDXOmniWriter().write(to: tmp, splats: [splat])

        var corrupted = try Data(contentsOf: tmp)
        corrupted[260] ^= 0x01 // Inverte exatamente 1 bit no payload
        try corrupted.write(to: tmp, options: .atomic)

        #expect(throws: GSDXOmniError.self) {
            _ = try GSDXOmniReader().read(from: tmp)
        }
    }
}
