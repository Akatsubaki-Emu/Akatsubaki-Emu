import Foundation

enum GuestMemoryTransactionResult: Int32 {
    case success = 0
    case invalid = 1
    case alreadyMapped = 2
    case allocationFailed = 3
}

/// Sparse guest memory backed by native C++ pages. Bounds are checked by the
/// native implementation; absent pages read as zero without allocating memory.
final class GuestMemory {
    static let pageSize: UInt64 = 4096
    let size: UInt64
    private let native: OpaquePointer?
    var isAvailable: Bool { native != nil }
    var mutationGeneration: UInt64 {
        guard let native else { return 0 }
        return isteam_guest_memory_generation(native)
    }

    init(size: UInt64) {
        self.size = size
        self.native = isteam_guest_memory_create(size)
    }

    deinit {
        if let native { isteam_guest_memory_destroy(native) }
    }

    func read(offset: UInt64, length: Int) -> Data? {
        guard let native, length >= 0, offset <= size, UInt64(length) <= size - offset else { return nil }
        if length == 0 { return Data() }
        var data = Data(count: length)
        let success = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read(native, offset, base, length)
        }
        return success ? data : nil
    }

    func read(offset: UInt64, length: Int, into data: inout Data,
              destinationOffset: Int) -> Bool {
        guard let native, length >= 0, destinationOffset >= 0,
              destinationOffset <= data.count,
              length <= data.count - destinationOffset,
              offset <= size, UInt64(length) <= size - offset else { return false }
        if length == 0 { return true }
        return data.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let destination = base.advanced(by: destinationOffset)
            return isteam_guest_memory_read(native, offset, destination, length)
        }
    }

    func readByte(offset: UInt64) -> UInt8? {
        guard let native, offset < size else { return nil }
        var value: UInt8 = 0
        let success = withUnsafeMutablePointer(to: &value) { pointer in
            isteam_guest_memory_read(native, offset, pointer, 1)
        }
        return success ? value : nil
    }

    func readUInt16(offset: UInt64) -> UInt16? {
        guard let native, offset <= size, 2 <= size - offset else { return nil }
        var value: UInt16 = 0
        let success = withUnsafeMutableBytes(of: &value) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read(native, offset, base, 2)
        }
        return success ? UInt16(littleEndian: value) : nil
    }

    @discardableResult
    func writeByte(_ value: UInt8, offset: UInt64) -> Bool {
        guard let native, offset < size else { return false }
        var byte = value
        return withUnsafeBytes(of: &byte) { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_write(native, offset, base, 1)
        }
    }

    /// Atomically exchanges a 1-, 2-, 4-, or 8-byte guest value and returns its previous value.
    func exchangeByte(_ value: UInt8, offset: UInt64) -> UInt8? {
        guard let native, offset < size else { return nil }
        var exchanged = value
        let success = withUnsafeMutablePointer(to: &exchanged) { pointer in
            isteam_guest_memory_exchange(native, offset, pointer, 1)
        }
        return success ? exchanged : nil
    }

    func exchangeUInt16(_ value: UInt16, offset: UInt64) -> UInt16? {
        guard let native, offset <= size, 2 <= size - offset else { return nil }
        var exchanged = value.littleEndian
        let success = withUnsafeMutableBytes(of: &exchanged) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_exchange(native, offset, base, 2)
        }
        return success ? UInt16(littleEndian: exchanged) : nil
    }

    func exchangeUInt32(_ value: UInt32, offset: UInt64) -> UInt32? {
        guard let native, offset <= size, 4 <= size - offset else { return nil }
        var exchanged = value.littleEndian
        let success = withUnsafeMutableBytes(of: &exchanged) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_exchange(native, offset, base, 4)
        }
        return success ? UInt32(littleEndian: exchanged) : nil
    }

    func exchangeUInt64(_ value: UInt64, offset: UInt64) -> UInt64? {
        guard let native, offset <= size, 8 <= size - offset else { return nil }
        var exchanged = value.littleEndian
        let success = withUnsafeMutableBytes(of: &exchanged) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_exchange(native, offset, base, 8)
        }
        return success ? UInt64(littleEndian: exchanged) : nil
    }

    func readPrefix(offset: UInt64, maximumLength: Int? = nil, into buffer: inout [UInt8]) -> Int? {
        readExecutePrefix(offset: offset, maximumLength: maximumLength ?? buffer.count, into: &buffer)
    }

    func readExecuteByte(offset: UInt64) -> UInt8? {
        guard let native, offset < size else { return nil }
        var value: UInt8 = 0
        let success = withUnsafeMutablePointer(to: &value) { pointer in
            isteam_guest_memory_read_execute(native, offset, pointer, 1)
        }
        return success ? value : nil
    }

    func readExecuteUInt32(offset: UInt64) -> UInt32? {
        guard let native, offset <= size, 4 <= size - offset else { return nil }
        var value: UInt32 = 0
        let success = withUnsafeMutableBytes(of: &value) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read_execute(native, offset, base, 4)
        }
        return success ? UInt32(littleEndian: value) : nil
    }

    func readExecuteUInt64(offset: UInt64) -> UInt64? {
        guard let native, offset <= size, 8 <= size - offset else { return nil }
        var value: UInt64 = 0
        let success = withUnsafeMutableBytes(of: &value) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read_execute(native, offset, base, 8)
        }
        return success ? UInt64(littleEndian: value) : nil
    }

    func readExecutePrefix(offset: UInt64, maximumLength: Int, into buffer: inout [UInt8]) -> Int? {
        guard let native, maximumLength >= 0, offset <= size else { return nil }
        let available = Int(min(UInt64(Int.max), size - offset))
        let count = min(maximumLength, buffer.count, available)
        guard count > 0 else { return 0 }
        return buffer.withUnsafeMutableBytes { bytes -> Int? in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            // A zero-byte prefix means the first guest byte is not executable.
            // Preserve nil for inaccessible instruction memory; zero is reserved for empty requests.
            let bytesRead = isteam_guest_memory_read_execute_prefix(native, offset, base, count)
            return bytesRead == 0 ? nil : bytesRead
        }
    }

    func readUInt32(offset: UInt64) -> UInt32? {
        guard let native, offset <= size, 4 <= size - offset else { return nil }
        var value: UInt32 = 0
        let success = withUnsafeMutableBytes(of: &value) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read(native, offset, base, 4)
        }
        return success ? UInt32(littleEndian: value) : nil
    }

    func readUInt64(offset: UInt64) -> UInt64? {
        guard let native, offset <= size, 8 <= size - offset else { return nil }
        var value: UInt64 = 0
        let success = withUnsafeMutableBytes(of: &value) { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_read(native, offset, base, 8)
        }
        return success ? UInt64(littleEndian: value) : nil
    }

    @discardableResult
    func writeUInt32(_ value: UInt32, offset: UInt64) -> Bool {
        guard let native, offset <= size, 4 <= size - offset else { return false }
        var littleEndian = value.littleEndian
        return withUnsafeBytes(of: &littleEndian) { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_write(native, offset, base, 4)
        }
    }

    @discardableResult
    func writeUInt64Pair(_ first: UInt64, _ second: UInt64, offset: UInt64) -> Bool {
        guard let native, offset <= size, 16 <= size - offset else { return false }
        var pair = (first.littleEndian, second.littleEndian)
        return withUnsafeBytes(of: &pair) { bytes in
            guard bytes.count == 16,
                  let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_write(native, offset, base, 16)
        }
    }

    @discardableResult
    func writeUInt64(_ value: UInt64, offset: UInt64) -> Bool {
        guard let native, offset <= size, 8 <= size - offset else { return false }
        var littleEndian = value.littleEndian
        return withUnsafeBytes(of: &littleEndian) { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_write(native, offset, base, 8)
        }
    }

    @discardableResult
    func write(_ data: Data, sourceRange: Range<Int>, offset: UInt64) -> Bool {
        guard let native, sourceRange.lowerBound >= 0,
              sourceRange.upperBound <= data.count,
              offset <= size,
              UInt64(sourceRange.count) <= size - offset else { return false }
        if sourceRange.isEmpty { return true }
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            let source = base.advanced(by: sourceRange.lowerBound)
                .assumingMemoryBound(to: UInt8.self)
            return isteam_guest_memory_write(native, offset, source, sourceRange.count)
        }
    }

    @discardableResult
    func write(_ data: Data, offset: UInt64) -> Bool {
        guard let native, offset <= size, UInt64(data.count) <= size - offset else { return false }
        if data.isEmpty { return true }
        return data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            return isteam_guest_memory_write(native, offset, base, data.count)
        }
    }

    func canWrite(offset: UInt64, length: Int) -> Bool {
        guard let native, length >= 0, offset <= size,
              UInt64(length) <= size - offset else { return false }
        return isteam_guest_memory_can_write(native, offset, length)
    }

    @discardableResult
    func zero(offset: UInt64, length: UInt64) -> Bool {
        guard let native else { return false }
        return isteam_guest_memory_zero(native, offset, length)
    }

    @discardableResult
    func beginMapping() -> Bool {
        guard let native else { return false }
        return isteam_guest_memory_begin_mapping(native)
    }

    @discardableResult
    func map(offset: UInt64, length: UInt64, permissions: UInt8, merge: Bool = false) -> Bool {
        guard let native, offset % Self.pageSize == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        return isteam_guest_memory_map(native, offset, length, permissions, merge)
    }

    @discardableResult
    func protect(offset: UInt64, length: UInt64, permissions: UInt8) -> Bool {
        guard let native, offset % Self.pageSize == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        return isteam_guest_memory_protect(native, offset, length, permissions)
    }

    @discardableResult
    func unmap(offset: UInt64, length: UInt64) -> Bool {
        guard let native, offset % Self.pageSize == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        return isteam_guest_memory_unmap(native, offset, length)
    }

    func hasMappedPages(offset: UInt64, length: UInt64) -> Bool {
        guard let native, length > 0, offset <= size, length <= size - offset else { return false }
        return isteam_guest_memory_has_mapped_pages(native, offset, length)
    }

    @discardableResult
    func mapTransaction(offset: UInt64, length: UInt64, permissions: UInt8,
                        replaceExisting: Bool) -> GuestMemoryTransactionResult {
        guard let native, offset % Self.pageSize == 0, length > 0,
              permissions & ~UInt8(0x7) == 0,
              offset <= size, length <= size - offset else { return .invalid }
        let result = Int32(isteam_guest_memory_map_transaction(
            native, offset, length, permissions, replaceExisting
        ))
        return GuestMemoryTransactionResult(rawValue: result) ?? .invalid
    }

    @discardableResult
    func resizeBreak(from oldBreak: UInt64, to newBreak: UInt64) -> GuestMemoryTransactionResult {
        guard let native, oldBreak <= size, newBreak <= size else { return .invalid }
        let result = Int32(isteam_guest_memory_resize_break(native, oldBreak, newBreak))
        return GuestMemoryTransactionResult(rawValue: result) ?? .invalid
    }

    func clear() { if let native { isteam_guest_memory_clear(native) } }
    var allocatedPageCount: Int { native.map { Int(isteam_guest_memory_allocated_pages($0)) } ?? 0 }
}
