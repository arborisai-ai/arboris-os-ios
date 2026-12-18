import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(Metal)
import Metal
#endif

/// Erros explícitos da arena linear Heap Zero (sem realocação dinâmica).
public enum MetalArenaError: Error, Equatable, Sendable {
    case invalidCapacity(Int)
    case invalidAlignment(Int)
    case overflow(requested: Int, available: Int)
}

/// Arena linear pré-alocada em memória contígua alinhada a 64 bytes (e múltiplos de página de 16 KB para Metal/Apple Silicon),
/// garantindo **Heap Zero (0.00 B/frame)** após a inicialização e reset O(1) por frame.
public final class MetalArenaAllocator: @unchecked Sendable {
    public static let cacheLineAlignment: Int = 64
    private static let backingAlignment: Int = 16_384

    private let rawBaseAddress: UnsafeMutableRawPointer
    private let allocatedBytes: Int
    private let lock = NSLock()
    private var currentOffset: Int = 0

    /// Capacidade lógica total pré-alocada em bytes (arredondada para múltiplo de 64 B).
    public let capacityBytes: Int

    /// Endereço base fixo da arena (imutável durante todo o ciclo de vida, alinhado a página Apple Silicon).
    public var baseAddress: UnsafeMutableRawPointer {
        rawBaseAddress
    }

    /// Bytes atualmente consumidos no frame corrente.
    public var usedBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return currentOffset
    }

    /// Bytes livres restantes no frame corrente.
    public var remainingBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return capacityBytes - currentOffset
    }

    private static func systemPageSize() -> Int {
        #if canImport(Darwin) || canImport(Glibc)
        return max(Int(getpagesize()), backingAlignment)
        #else
        return backingAlignment
        #endif
    }

    /// Inicializa a arena pré-alocando um único bloco alinhado à página do sistema (mínimo 16 KB).
    public init(capacityBytes: Int) throws {
        guard capacityBytes > 0 else {
            throw MetalArenaError.invalidCapacity(capacityBytes)
        }
        let pageSize = Self.systemPageSize()
        let (capPlusAlign, capOverflow) = capacityBytes.addingReportingOverflow(Self.cacheLineAlignment - 1)
        guard !capOverflow else {
            throw MetalArenaError.invalidCapacity(capacityBytes)
        }
        let alignedCapacity = capPlusAlign & ~(Self.cacheLineAlignment - 1)

        let (backPlusAlign, backOverflow) = alignedCapacity.addingReportingOverflow(pageSize - 1)
        guard !backOverflow else {
            throw MetalArenaError.invalidCapacity(capacityBytes)
        }
        let backingBytes = max(pageSize, backPlusAlign & ~(pageSize - 1))

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: backingBytes,
            alignment: pageSize
        )
        rawPtr.initializeMemory(as: UInt8.self, repeating: 0, count: backingBytes)
        self.rawBaseAddress = rawPtr
        self.allocatedBytes = backingBytes
        self.capacityBytes = alignedCapacity
    }

    private init(safeCapacityBytes: Int) {
        let clamped = max(64, safeCapacityBytes)
        let pageSize = Self.systemPageSize()
        let alignedCapacity = (clamped + Self.cacheLineAlignment - 1) & ~(Self.cacheLineAlignment - 1)
        let backingBytes = max(pageSize, (alignedCapacity + pageSize - 1) & ~(pageSize - 1))
        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: backingBytes,
            alignment: pageSize
        )
        rawPtr.initializeMemory(as: UInt8.self, repeating: 0, count: backingBytes)
        self.rawBaseAddress = rawPtr
        self.allocatedBytes = backingBytes
        self.capacityBytes = alignedCapacity
    }

    /// Construtor não-lançável seguro para inicialização de boot (sem `try!`).
    public static func makeSafeDefault(
        preferredBytes: Int,
        fallbackBytes: Int = 65_536
    ) -> MetalArenaAllocator {
        let target = preferredBytes > 0 ? preferredBytes : max(64, fallbackBytes)
        return MetalArenaAllocator(safeCapacityBytes: target)
    }

    deinit {
        rawBaseAddress.deallocate()
    }

    /// Aloca um bloco contíguo dentro da arena com alinhamento obrigatório (padrão 64 B).
    /// Nunca realiza alocação de heap após o `init`; lança `MetalArenaError.overflow` se exceder a capacidade.
    public func allocate(
        byteCount: Int,
        alignment: Int = MetalArenaAllocator.cacheLineAlignment
    ) throws -> UnsafeMutableRawPointer {
        guard byteCount >= 0 else {
            throw MetalArenaError.invalidCapacity(byteCount)
        }
        guard alignment > 0 && (alignment & (alignment - 1)) == 0 else {
            throw MetalArenaError.invalidAlignment(alignment)
        }
        let effectiveAlignment = max(alignment, Self.cacheLineAlignment)

        lock.lock()
        defer { lock.unlock() }

        let alignedOffset = (currentOffset + effectiveAlignment - 1) & ~(effectiveAlignment - 1)
        let (nextOffset, didOverflow) = alignedOffset.addingReportingOverflow(byteCount)
        if didOverflow || nextOffset > capacityBytes {
            throw MetalArenaError.overflow(
                requested: byteCount,
                available: max(0, capacityBytes - alignedOffset)
            )
        }

        currentOffset = nextOffset
        return rawBaseAddress.advanced(by: alignedOffset)
    }

    /// Aloca um buffer tipado alinhado a pelo menos 64 B dentro da arena sem realocação de heap.
    public func allocate<T>(
        count: Int,
        as type: T.Type,
        alignment: Int = MetalArenaAllocator.cacheLineAlignment
    ) throws -> UnsafeMutableBufferPointer<T> {
        guard count >= 0 else {
            throw MetalArenaError.invalidCapacity(count)
        }
        let effectiveAlignment = max(alignment, MemoryLayout<T>.alignment, Self.cacheLineAlignment)
        let (byteCount, didOverflow) = count.multipliedReportingOverflow(by: MemoryLayout<T>.stride)
        if didOverflow {
            throw MetalArenaError.overflow(requested: Int.max, available: remainingBytes)
        }
        let rawPtr = try allocate(byteCount: byteCount, alignment: effectiveAlignment)
        let typedPtr = rawPtr.assumingMemoryBound(to: T.self)
        return UnsafeMutableBufferPointer(start: typedPtr, count: count)
    }

    /// Reseta o ponteiro de alocação em tempo O(1) para o próximo frame (0.00 B alocados no heap).
    public func resetFrame() {
        lock.lock()
        currentOffset = 0
        lock.unlock()
    }

    #if canImport(Metal)
    /// Expõe a memória pré-alocada da arena como `MTLBuffer` Zero-Copy (alinhado a página de 16 KB) na GPU Apple Silicon.
    public func makeMetalBufferNoCopy(
        device: any MTLDevice,
        options: MTLResourceOptions = .storageModeShared
    ) -> (any MTLBuffer)? {
        let pageSize = Self.systemPageSize()
        guard Int(bitPattern: rawBaseAddress) % pageSize == 0,
              allocatedBytes >= pageSize,
              allocatedBytes % pageSize == 0 else {
            return nil
        }
        return device.makeBuffer(
            bytesNoCopy: rawBaseAddress,
            length: allocatedBytes,
            options: options,
            deallocator: nil
        )
    }
    #endif
}
