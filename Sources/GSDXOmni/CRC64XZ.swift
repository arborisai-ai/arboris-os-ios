import Foundation

public enum CRC64XZ {
    private static let table: [UInt64] = {
        let poly: UInt64 = 0xC96C5795D7870F42 // Polinômio refletido de 0x42F0E1EBA9EA3693
        var t = [UInt64](repeating: 0, count: 256)
        for i in 0..<256 {
            var crc = UInt64(i)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ poly : (crc >> 1)
            }
            t[i] = crc
        }
        return t
    }()

    public static func compute(_ buffer: UnsafeRawBufferPointer) -> UInt64 {
        var crc: UInt64 = 0xFFFFFFFFFFFFFFFF
        for byte in buffer {
            let idx = Int((crc ^ UInt64(byte)) & 0xFF)
            crc = table[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFFFFFFFFFF
    }
}
