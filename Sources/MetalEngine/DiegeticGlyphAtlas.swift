import Foundation

/// Instância GPU alinhada em 16 B (exatos 32 bytes) de um glifo 3D diegético,
/// espelhando `DiegeticGlyphInstanceGPU` em `DiegeticText3D.metal`.
///
/// Layout de 32 bytes (zero padding oculto):
/// - `worldPosAndSize` (16 B): `xyz = posição 3D`, `w = altura do glifo em metros`.
/// - `glyphMeta` (16 B):
///   - `x`: bits `0..31` da máscara bitmap 5×7 do glifo (`UInt32`).
///   - `y`: bits `0..2` = bits `32..34` da máscara 5×7; bits `8..15` = `glyphIndex`;
///          bit `16` = `truthmodeVerified`; bit `17` = `isBillboard`.
///   - `z`: cor RGBA8 empacotada (`R | (G << 8) | (B << 16) | (A << 24)`).
///   - `w`: `azimuthRadians.bitPattern` para alinhamento ao plano do painel `CB-01..CB-06`.
public struct DiegeticGlyphInstanceGPU: Sendable, Equatable {
    public var worldPosAndSize: SIMD4<Float>
    public var glyphMeta: SIMD4<UInt32>

    public static let verifiedFlagBit: UInt32 = 1 << 16
    public static let billboardFlagBit: UInt32 = 1 << 17

    public init(
        worldPosition: SIMD3<Float>,
        glyphSizeMeters: Float,
        glyphIndex: UInt8,
        glyphMask5x7: UInt64,
        packedRGBA8: UInt32,
        truthmodeVerified: Bool,
        isBillboard: Bool,
        azimuthRadians: Float = 0.0
    ) {
        self.worldPosAndSize = SIMD4<Float>(
            worldPosition.x,
            worldPosition.y,
            worldPosition.z,
            glyphSizeMeters
        )
        let low = UInt32(truncatingIfNeeded: glyphMask5x7 & 0xFFFF_FFFF)
        let high = UInt32(truncatingIfNeeded: (glyphMask5x7 >> 32) & 0x7)
        let metaY = high
            | (UInt32(glyphIndex) << 8)
            | (truthmodeVerified ? Self.verifiedFlagBit : 0)
            | (isBillboard ? Self.billboardFlagBit : 0)
        self.glyphMeta = SIMD4<UInt32>(
            low,
            metaY,
            packedRGBA8,
            azimuthRadians.bitPattern
        )
    }

    public var worldPosition: SIMD3<Float> {
        SIMD3<Float>(worldPosAndSize.x, worldPosAndSize.y, worldPosAndSize.z)
    }

    public var glyphSizeMeters: Float {
        worldPosAndSize.w
    }

    public var glyphIndex: UInt8 {
        UInt8((glyphMeta.y >> 8) & 0xFF)
    }

    public var glyphMask5x7: UInt64 {
        UInt64(glyphMeta.x) | (UInt64(glyphMeta.y & 0x7) << 32)
    }

    public var packedRGBA8: UInt32 {
        glyphMeta.z
    }

    public var truthmodeVerified: Bool {
        (glyphMeta.y & Self.verifiedFlagBit) != 0
    }

    public var isBillboard: Bool {
        (glyphMeta.y & Self.billboardFlagBit) != 0
    }

    public static func packRGBA8(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 245) -> UInt32 {
        UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16) | (UInt32(a) << 24)
    }
}

/// Atlas procedural Clean-Room 5×7 em código (`UInt64` por glifo, 35 bits ativos: `row * 5 + col`).
/// Zero fontes externas, zero CoreText/UIKit/SwiftUI.
public enum DiegeticGlyphAtlas: Sendable {
    public static let columns: Int = 5
    public static let rows: Int = 7

    /// Cor Truthmode verificada (esmeralda bioluminescente).
    public static let truthmodeEmeraldRGBA8: UInt32 = DiegeticGlyphInstanceGPU.packRGBA8(r: 46, g: 232, b: 138, a: 245)
    /// Cor Truthmode probabilística / não verificada (âmbar).
    public static let truthmodeAmberRGBA8: UInt32 = DiegeticGlyphInstanceGPU.packRGBA8(r: 250, g: 174, b: 56, a: 245)

    /// Retorna índice canônico e máscara 5×7 (`UInt64`) para um caractere ASCII (ou normalizado).
    public static func glyph(for character: Character) -> (index: UInt8, mask: UInt64) {
        let ascii = normalizeToASCII(character)
        if let entry = table[ascii] {
            return entry
        }
        return table[" "] ?? (0, 0)
    }

    /// Retorna somente a máscara de bits 5×7 (`UInt64`) para o caractere informado.
    public static func bitmapMask(for character: Character) -> UInt64 {
        glyph(for: character).mask
    }

    private static func makeMask(
        _ r0: UInt8, _ r1: UInt8, _ r2: UInt8, _ r3: UInt8,
        _ r4: UInt8, _ r5: UInt8, _ r6: UInt8
    ) -> UInt64 {
        let rows: [UInt8] = [r0, r1, r2, r3, r4, r5, r6]
        var bits: UInt64 = 0
        for (rowIdx, rowBits) in rows.enumerated() {
            for col in 0..<5 {
                let isSet = ((rowBits >> (4 - col)) & 1) != 0
                if isSet {
                    bits |= (1 as UInt64) << UInt64(rowIdx * 5 + col)
                }
            }
        }
        return bits
    }

    private static func normalizeToASCII(_ ch: Character) -> Character {
        let upper = String(ch).uppercased()
        switch upper {
        case "Á", "À", "Â", "Ã", "Ä": return "A"
        case "É", "È", "Ê", "Ë":      return "E"
        case "Í", "Ì", "Î", "Ï":      return "I"
        case "Ó", "Ò", "Ô", "Õ", "Ö": return "O"
        case "Ú", "Ù", "Û", "Ü":      return "U"
        case "Ç":                     return "C"
        default:
            return upper.first ?? " "
        }
    }

    // Tabela procedural Clean-Room 5×7 (A–Z, 0–9, ., -, +, :, /, %, ^, _, espaço)
    private static let table: [Character: (index: UInt8, mask: UInt64)] = [
        " ": (0,  makeMask(0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000)),
        "0": (1,  makeMask(0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110)),
        "1": (2,  makeMask(0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110)),
        "2": (3,  makeMask(0b01110, 0b10001, 0b00001, 0b00110, 0b01000, 0b10000, 0b11111)),
        "3": (4,  makeMask(0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110)),
        "4": (5,  makeMask(0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010)),
        "5": (6,  makeMask(0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110)),
        "6": (7,  makeMask(0b01110, 0b10000, 0b11110, 0b10001, 0b10001, 0b10001, 0b01110)),
        "7": (8,  makeMask(0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000)),
        "8": (9,  makeMask(0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110)),
        "9": (10, makeMask(0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100)),
        "A": (11, makeMask(0b01110, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001)),
        "B": (12, makeMask(0b11110, 0b10001, 0b10001, 0b11110, 0b10001, 0b10001, 0b11110)),
        "C": (13, makeMask(0b01110, 0b10001, 0b10000, 0b10000, 0b10000, 0b10001, 0b01110)),
        "D": (14, makeMask(0b11100, 0b10010, 0b10001, 0b10001, 0b10001, 0b10010, 0b11100)),
        "E": (15, makeMask(0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b11111)),
        "F": (16, makeMask(0b11111, 0b10000, 0b10000, 0b11110, 0b10000, 0b10000, 0b10000)),
        "G": (17, makeMask(0b01110, 0b10001, 0b10000, 0b10111, 0b10001, 0b10001, 0b01110)),
        "H": (18, makeMask(0b10001, 0b10001, 0b10001, 0b11111, 0b10001, 0b10001, 0b10001)),
        "I": (19, makeMask(0b01110, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110)),
        "J": (20, makeMask(0b00111, 0b00010, 0b00010, 0b00010, 0b10010, 0b10010, 0b01100)),
        "K": (21, makeMask(0b10001, 0b10010, 0b10100, 0b11000, 0b10100, 0b10010, 0b10001)),
        "L": (22, makeMask(0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b10000, 0b11111)),
        "M": (23, makeMask(0b10001, 0b11011, 0b10101, 0b10101, 0b10001, 0b10001, 0b10001)),
        "N": (24, makeMask(0b10001, 0b11001, 0b10101, 0b10011, 0b10001, 0b10001, 0b10001)),
        "O": (25, makeMask(0b01110, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110)),
        "P": (26, makeMask(0b11110, 0b10001, 0b10001, 0b11110, 0b10000, 0b10000, 0b10000)),
        "Q": (27, makeMask(0b01110, 0b10001, 0b10001, 0b10001, 0b10101, 0b10010, 0b01101)),
        "R": (28, makeMask(0b11110, 0b10001, 0b10001, 0b11110, 0b10100, 0b10010, 0b10001)),
        "S": (29, makeMask(0b01111, 0b10000, 0b10000, 0b01110, 0b00001, 0b00001, 0b11110)),
        "T": (30, makeMask(0b11111, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100, 0b00100)),
        "U": (31, makeMask(0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01110)),
        "V": (32, makeMask(0b10001, 0b10001, 0b10001, 0b10001, 0b10001, 0b01010, 0b00100)),
        "W": (33, makeMask(0b10001, 0b10001, 0b10001, 0b10101, 0b10101, 0b11011, 0b10001)),
        "X": (34, makeMask(0b10001, 0b10001, 0b01010, 0b00100, 0b01010, 0b10001, 0b10001)),
        "Y": (35, makeMask(0b10001, 0b10001, 0b01010, 0b00100, 0b00100, 0b00100, 0b00100)),
        "Z": (36, makeMask(0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b11111)),
        ".": (37, makeMask(0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b01100, 0b01100)),
        "-": (38, makeMask(0b00000, 0b00000, 0b00000, 0b11111, 0b00000, 0b00000, 0b00000)),
        "+": (39, makeMask(0b00000, 0b00100, 0b00100, 0b11111, 0b00100, 0b00100, 0b00000)),
        ":": (40, makeMask(0b00000, 0b00100, 0b00100, 0b00000, 0b00100, 0b00100, 0b00000)),
        "/": (41, makeMask(0b00001, 0b00010, 0b00010, 0b00100, 0b01000, 0b01000, 0b10000)),
        "%": (42, makeMask(0b11001, 0b11010, 0b00010, 0b00100, 0b01000, 0b01011, 0b10011)),
        "^": (43, makeMask(0b00100, 0b01010, 0b10001, 0b00000, 0b00000, 0b00000, 0b00000)),
        "_": (44, makeMask(0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b00000, 0b11111)),
        ",": (45, makeMask(0b00000, 0b00000, 0b00000, 0b00000, 0b00100, 0b00100, 0b01000))
    ]
}

/// Descrição de uma linha de texto 3D diegético a ser empacotada na `MetalArenaAllocator`.
public struct DiegeticTextLine: Sendable, Equatable {
    public let text: String
    public let originWorld: SIMD3<Float>
    public let azimuthRadians: Float
    public let glyphSizeMeters: Float
    public let truthmodeVerified: Bool
    public let isBillboard: Bool

    public init(
        text: String,
        originWorld: SIMD3<Float>,
        azimuthRadians: Float = 0.0,
        glyphSizeMeters: Float = 0.022,
        truthmodeVerified: Bool = true,
        isBillboard: Bool = false
    ) {
        self.text = text
        self.originWorld = originWorld
        self.azimuthRadians = azimuthRadians
        self.glyphSizeMeters = glyphSizeMeters
        self.truthmodeVerified = truthmodeVerified
        self.isBillboard = isBillboard
    }
}

/// Empacotador Heap Zero (`0.00 B/frame`) que converte linhas curtas em instâncias
/// `DiegeticGlyphInstanceGPU` gravadas diretamente na `MetalArenaAllocator`.
public enum DiegeticTextPacker: Sendable {
    /// Conta quantos glifos renderizáveis (não-espaço) existem nas linhas fornecidas.
    public static func renderableGlyphCount(in lines: [DiegeticTextLine]) -> Int {
        var total = 0
        for line in lines {
            for ch in line.text where ch != " " {
                total += 1
            }
        }
        return total
    }

    /// Empacota todas as linhas diretamente na `MetalArenaAllocator` sem alocar arrays temporários na GPU.
    /// Retorna `nil` quando não houver glifos renderizáveis.
    public static func pack(
        lines: [DiegeticTextLine],
        into arena: MetalArenaAllocator
    ) throws -> (buffer: UnsafeMutableBufferPointer<DiegeticGlyphInstanceGPU>, byteOffset: Int)? {
        let totalGlyphs = renderableGlyphCount(in: lines)
        guard totalGlyphs > 0 else {
            return nil
        }

        let dst = try arena.allocate(count: totalGlyphs, as: DiegeticGlyphInstanceGPU.self)
        var cursor = 0

        for line in lines {
            let chars = Array(line.text)
            guard !chars.isEmpty else { continue }
            let advance = line.glyphSizeMeters * 0.78
            let halfSpan = Float(max(0, chars.count - 1)) * advance * 0.5

            let rightAxis: SIMD3<Float> = line.isBillboard
                ? SIMD3<Float>(1, 0, 0)
                : SIMD3<Float>(cos(line.azimuthRadians), 0, sin(line.azimuthRadians))

            let colorRGBA8 = line.truthmodeVerified
                ? DiegeticGlyphAtlas.truthmodeEmeraldRGBA8
                : DiegeticGlyphAtlas.truthmodeAmberRGBA8

            for (charIdx, ch) in chars.enumerated() {
                if ch == " " { continue }
                let (glyphIndex, mask) = DiegeticGlyphAtlas.glyph(for: ch)
                let offsetAlongLine = Float(charIdx) * advance - halfSpan
                let pos = line.originWorld + rightAxis * offsetAlongLine

                dst[cursor] = DiegeticGlyphInstanceGPU(
                    worldPosition: pos,
                    glyphSizeMeters: line.glyphSizeMeters,
                    glyphIndex: glyphIndex,
                    glyphMask5x7: mask,
                    packedRGBA8: colorRGBA8,
                    truthmodeVerified: line.truthmodeVerified,
                    isBillboard: line.isBillboard,
                    azimuthRadians: line.azimuthRadians
                )
                cursor += 1
            }
        }

        guard let dstBase = dst.baseAddress else {
            return nil
        }
        let offset = Int(bitPattern: dstBase) - Int(bitPattern: arena.baseAddress)
        return (dst, offset)
    }
}
