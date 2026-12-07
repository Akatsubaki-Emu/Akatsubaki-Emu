import Foundation
import Dispatch

private final class LockedBox<Value> {
    private let lock = NSLock()
    private var storedValue: Value?

    func set(_ value: Value) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }

    func get() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }
}

enum GuestMemoryTransactionResult: Int32 {
    case success = 0
    case invalid = 1
    case alreadyMapped = 2
    case allocationFailed = 3
}

final class GuestMemory {
    let size: UInt64
    private var bytes: [UInt8]
    private var permissionsEnabled = true
    private var pagePermissions: [UInt64: UInt8] = [:]

    init(size: UInt64) {
        self.size = size
        bytes = [UInt8](repeating: 0, count: Int(size))
        let pageCount = size / 4096 + (size % 4096 == 0 ? 0 : 1)
        if pageCount > 0 {
            for page in 0..<pageCount { pagePermissions[page] = 0x3 }
        }
    }

    func hasPermission(offset: UInt64, length: Int, required: UInt8) -> Bool {
        guard length >= 0, offset <= size, UInt64(length) <= size - offset else { return false }
        if !permissionsEnabled || length == 0 { return true }
        let first = offset / 4096
        let last = (offset + UInt64(length) - 1) / 4096
        for page in first...last {
            guard let value = pagePermissions[page], value & required == required else { return false }
        }
        return true
    }

    func canWrite(offset: UInt64, length: Int) -> Bool {
        hasPermission(offset: offset, length: length, required: 0x2)
    }

    func beginMapping() -> Bool {
        pagePermissions.removeAll(keepingCapacity: true)
        permissionsEnabled = true
        return true
    }

    func hasMappedPages(offset: UInt64, length: UInt64) -> Bool {
        guard length > 0, offset <= size, length <= size - offset else { return false }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        for page in first...last where pagePermissions[page] != nil { return true }
        return false
    }

    func mapTransaction(offset: UInt64, length: UInt64, permissions: UInt8,
                        replaceExisting: Bool) -> GuestMemoryTransactionResult {
        guard permissionsEnabled, offset % 4096 == 0, length > 0,
              length % 4096 == 0, permissions & ~UInt8(7) == 0,
              offset <= size, length <= size - offset else { return .invalid }
        if !replaceExisting && hasMappedPages(offset: offset, length: length) {
            return .alreadyMapped
        }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        if replaceExisting {
            for page in first...last { pagePermissions.removeValue(forKey: page) }
            let start = Int(offset)
            let end = Int(offset + length)
            bytes.replaceSubrange(start..<end, with: repeatElement(UInt8(0), count: end - start))
        }
        for page in first...last { pagePermissions[page] = permissions }
        return .success
    }

    func resizeBreak(from oldBreak: UInt64, to newBreak: UInt64) -> GuestMemoryTransactionResult {
        guard permissionsEnabled, oldBreak <= size, newBreak <= size else { return .invalid }
        if oldBreak == newBreak { return .success }
        if newBreak > oldBreak {
            let oldPageEnd = Self.alignUp(oldBreak)
            let newPageEnd = Self.alignUp(newBreak)
            if newPageEnd > oldPageEnd {
                let result = mapTransaction(offset: oldPageEnd,
                                             length: newPageEnd - oldPageEnd,
                                             permissions: 0x3,
                                             replaceExisting: false)
                guard result == .success else { return result }
            }
            guard zero(offset: oldBreak, length: newBreak - oldBreak) else { return .invalid }
        } else {
            guard zero(offset: newBreak, length: oldBreak - newBreak) else { return .invalid }
            let unmapStart = Self.alignUp(newBreak)
            let unmapEnd = Self.alignUp(oldBreak)
            if unmapEnd > unmapStart,
               !unmap(offset: unmapStart, length: unmapEnd - unmapStart) {
                return .invalid
            }
        }
        return .success
    }

    private static func alignUp(_ value: UInt64) -> UInt64 {
        let (sum, overflow) = value.addingReportingOverflow(4095)
        return overflow ? UInt64.max & ~UInt64(4095) : sum & ~UInt64(4095)
    }

    func map(offset: UInt64, length: UInt64, permissions: UInt8, merge: Bool = false) -> Bool {
        guard permissionsEnabled, offset % 4096 == 0, length > 0,
              permissions & ~UInt8(7) == 0, offset <= size, length <= size - offset else { return false }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        for page in first...last {
            let old = pagePermissions[page] ?? 0
            pagePermissions[page] = merge ? old | permissions : permissions
        }
        return true
    }

    func protect(offset: UInt64, length: UInt64, permissions: UInt8) -> Bool {
        guard permissionsEnabled, offset % 4096 == 0, length > 0,
              permissions & ~UInt8(7) == 0, offset <= size, length <= size - offset else { return false }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        for page in first...last where pagePermissions[page] == nil { return false }
        for page in first...last { pagePermissions[page] = permissions }
        return true
    }

    func unmap(offset: UInt64, length: UInt64) -> Bool {
        guard permissionsEnabled, offset % 4096 == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        for page in first...last { pagePermissions.removeValue(forKey: page) }
        let start = Int(offset), end = Int(offset + length)
        bytes.replaceSubrange(start..<end, with: repeatElement(0, count: end - start))
        return true
    }

    func read(offset: UInt64, length: Int) -> Data? {
        guard hasPermission(offset: offset, length: length, required: 0x1) else { return nil }
        return Data(bytes[Int(offset)..<Int(offset) + length])
    }

    func read(offset: UInt64, length: Int, into data: inout Data,
              destinationOffset: Int) -> Bool {
        guard length >= 0, destinationOffset >= 0,
              destinationOffset <= data.count,
              length <= data.count - destinationOffset,
              hasPermission(offset: offset, length: length, required: 0x1) else { return false }
        if length == 0 { return true }
        let start = Int(offset)
        data.replaceSubrange(destinationOffset..<(destinationOffset + length),
                             with: bytes[start..<(start + length)])
        return true
    }

    func readByte(offset: UInt64) -> UInt8? {
        guard let data = read(offset: offset, length: 1) else { return nil }
        return data.first
    }

    func readUInt32(offset: UInt64) -> UInt32? {
        guard let data = read(offset: offset, length: 4), data.count == 4 else { return nil }
        return UInt32(data[0])
            | (UInt32(data[1]) << 8)
            | (UInt32(data[2]) << 16)
            | (UInt32(data[3]) << 24)
    }

    func writeUInt32(_ value: UInt32, offset: UInt64) -> Bool {
        let data = Data((0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        return write(data, offset: offset)
    }

    func write(_ data: Data, offset: UInt64) -> Bool {
        guard hasPermission(offset: offset, length: data.count, required: 0x2) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
        return true
    }

    func writeUInt64Pair(_ first: UInt64, _ second: UInt64, offset: UInt64) -> Bool {
        var data = Data()
        for value in [first, second] {
            var littleEndian = value.littleEndian
            data.append(contentsOf: withUnsafeBytes(of: &littleEndian, Array.init))
        }
        return write(data, offset: offset)
    }

    func writeUInt64(_ value: UInt64, offset: UInt64) -> Bool {
        var littleEndian = value.littleEndian
        return withUnsafeBytes(of: &littleEndian) { write(Data($0), offset: offset) }
    }

    func readUInt64(offset: UInt64) -> UInt64? {
        guard let data = read(offset: offset, length: 8) else { return nil }
        return data.enumerated().reduce(UInt64(0)) {
            $0 | UInt64($1.element) << ($1.offset * 8)
        }
    }

    func zero(offset: UInt64, length: UInt64) -> Bool {
        guard offset <= size, length <= size - offset, length <= UInt64(Int.max) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset + length), with: repeatElement(0, count: Int(length)))
        return true
    }
}
final class EmulationLog {
    static let shared = EmulationLog()
    private(set) var messages: [String] = []
    func write(_ message: String) {
        messages.append(String(decoding: message.utf8.prefix(8192), as: UTF8.self))
    }
}

enum GuestEngineError: Error {
    case invalidState(String)
}

@main
struct LinuxSyscallDispatcherTests {
    static func main() throws {
        let memory = GuestMemory(size: 4 * 1024 * 1024)
        precondition(memory.beginMapping())
        let dispatcher = LinuxSyscallDispatcher(memory: memory)
        try dispatcher.configure(programBreak: 0x40000, stackBase: 0x3F0000)
        let sleepDispatcher = LinuxSyscallDispatcher(memory: memory)
        try sleepDispatcher.configure(programBreak: 0x40000, stackBase: 0x3F0000)

        // Clock and timeval syscalls write into this low guest scratch page.
        precondition(memory.mapTransaction(offset: 0x1000, length: 4096,
                                            permissions: 0x3, replaceExisting: false) == .success)
        precondition(memory.canWrite(offset: 0x1000, length: 1))
        precondition(memory.protect(offset: 0x1000, length: 4096, permissions: 0x1))
        precondition(!memory.canWrite(offset: 0x1000, length: 1))
        precondition(memory.protect(offset: 0x1000, length: 4096, permissions: 0x3))

        // The single-thread bring-up ABI can compare/wake futex words, but
        // explicitly rejects blocking waits until a guest thread scheduler exists.
        let futexAddress: UInt64 = 0x1100
        precondition(memory.write(Data([0x78, 0x56, 0x34, 0x12]), offset: futexAddress))
        func futexResult(_ operation: UInt64, address: UInt64 = futexAddress,
                         expected: UInt64 = 0x12345678, bitset: UInt64 = 0) -> UInt64 {
            guard case .returned(let value) = dispatcher.dispatch(
                number: 202, arguments: [address, operation, expected, 0, 0, bitset]
            )! else { preconditionFailure("futex syscall unexpectedly changed guest process state") }
            return value
        }
        precondition(futexResult(0x80, expected: 0x12345679) == UInt64(bitPattern: Int64(-11)))
        precondition(futexResult(0x80) == UInt64(bitPattern: Int64(-38)))
        precondition(futexResult(0x81) == 0)
        precondition(futexResult(0x89, bitset: 0) == UInt64(bitPattern: Int64(-22)))
        precondition(futexResult(0x89, expected: 0x12345679, bitset: 1) == UInt64(bitPattern: Int64(-11)))
        precondition(futexResult(0x89, bitset: 1) == UInt64(bitPattern: Int64(-38)))
        precondition(futexResult(0x8A, bitset: 0) == UInt64(bitPattern: Int64(-22)))
        precondition(futexResult(0x8A, bitset: 1) == 0)
        precondition(futexResult(0x180) == UInt64(bitPattern: Int64(-22)))
        precondition(futexResult(0x81, address: futexAddress + 1) == UInt64(bitPattern: Int64(-22)))
        precondition(futexResult(0x81, address: 0x900000) == UInt64(bitPattern: Int64(-14)))
        precondition(futexResult(0x82) == UInt64(bitPattern: Int64(-38)))

        // Output buffers are guest allocations; process setup clears stale page mappings.
        precondition(memory.mapTransaction(offset: 0x3F1000, length: 0x4000,
                                            permissions: 0x3, replaceExisting: false) == .success)

        // Linux resource-limit queries expose the actual bounded guest address/stack space.
        let getStackLimit = dispatcher.dispatch(number: 97, arguments: [3, 0x3F2000, 0, 0, 0, 0])!
        guard case .returned(let getStackLimitValue) = getStackLimit else { preconditionFailure() }
        precondition(getStackLimitValue == 0)
        precondition(memory.readUInt64(offset: 0x3F2000) == 0x10000)
        precondition(memory.readUInt64(offset: 0x3F2008) == 0x10000)
        let getNoFileLimit = dispatcher.dispatch(number: 302, arguments: [0, 7, 0, 0x3F2010, 0, 0])!
        guard case .returned(let getNoFileLimitValue) = getNoFileLimit else { preconditionFailure() }
        precondition(getNoFileLimitValue == 0)
        precondition(memory.readUInt64(offset: 0x3F2010) == 1024)
        precondition(memory.readUInt64(offset: 0x3F2018) == 1024)
        let invalidLimitPID = dispatcher.dispatch(number: 302, arguments: [2, 3, 0, 0x3F2010, 0, 0])!
        guard case .returned(let invalidLimitPIDValue) = invalidLimitPID else { preconditionFailure() }
        precondition(invalidLimitPIDValue == UInt64(bitPattern: Int64(-3)))
        let invalidLimitResource = dispatcher.dispatch(number: 302, arguments: [0, 16, 0, 0x3F2010, 0, 0])!
        guard case .returned(let invalidLimitResourceValue) = invalidLimitResource else { preconditionFailure() }
        precondition(invalidLimitResourceValue == UInt64(bitPattern: Int64(-22)))
        let invalidLimitPointer = dispatcher.dispatch(number: 302, arguments: [0, 3, 0, memory.size - 8, 0, 0])!
        guard case .returned(let invalidLimitPointerValue) = invalidLimitPointer else { preconditionFailure() }
        precondition(invalidLimitPointerValue == UInt64(bitPattern: Int64(-14)))
        precondition(memory.writeUInt64Pair(0x10000, 0x10000, offset: 0x3F2030))
        let sameLimitUpdate = dispatcher.dispatch(number: 302, arguments: [1, 3, 0x3F2030, 0x3F2040, 0, 0])!
        guard case .returned(let sameLimitUpdateValue) = sameLimitUpdate else { preconditionFailure() }
        precondition(sameLimitUpdateValue == 0)
        precondition(memory.readUInt64(offset: 0x3F2040) == 0x10000)
        precondition(memory.readUInt64(offset: 0x3F2048) == 0x10000)
        precondition(memory.writeUInt64Pair(0x8000, 0x10000, offset: 0x3F2030))
        let unsupportedLimitUpdate = dispatcher.dispatch(number: 302, arguments: [0, 3, 0x3F2030, 0x3F2040, 0, 0])!
        guard case .returned(let unsupportedLimitUpdateValue) = unsupportedLimitUpdate else { preconditionFailure() }
        precondition(unsupportedLimitUpdateValue == UInt64(bitPattern: Int64(-1)))


        // Fixed mappings and madvise must operate on mapped ELF/stack regions too.
        precondition(memory.mapTransaction(offset: 0x20000, length: 4096,
                                            permissions: 0x7, replaceExisting: false) == .success)
        precondition(memory.write(Data([0xA1, 0xB2]), offset: 0x20000))
        let elfAdvice = dispatcher.dispatch(number: 28, arguments: [0x20000, 4096, 0, 0, 0, 0])!
        guard case .returned(let elfAdviceValue) = elfAdvice else { preconditionFailure() }
        precondition(elfAdviceValue == 0)
        let unmappedAdvice = dispatcher.dispatch(number: 28, arguments: [0x21000, 4096, 0, 0, 0, 0])!
        guard case .returned(let unmappedAdviceValue) = unmappedAdvice else { preconditionFailure() }
        precondition(unmappedAdviceValue == UInt64(bitPattern: Int64(-12)))
        let fixedNoReplaceELF = dispatcher.dispatch(number: 9, arguments: [0x20000, 4096, 3, 0x100022, UInt64.max, 0])!
        guard case .returned(let fixedNoReplaceELFValue) = fixedNoReplaceELF else { preconditionFailure() }
        precondition(fixedNoReplaceELFValue == UInt64(bitPattern: Int64(-17)))
        let fixedELF = dispatcher.dispatch(number: 9, arguments: [0x20000, 4096, 1, 0x32, UInt64.max, 0])!
        guard case .returned(let fixedELFValue) = fixedELF else { preconditionFailure() }
        precondition(fixedELFValue == 0x20000)
        precondition(memory.read(offset: 0x20000, length: 2) == Data([0, 0]))
        precondition(!memory.write(Data([0xFF]), offset: 0x20000))
        let unmapELF = dispatcher.dispatch(number: 11, arguments: [0x20000, 4096, 0, 0, 0, 0])!
        guard case .returned(let unmapELFValue) = unmapELF else { preconditionFailure() }
        precondition(unmapELFValue == 0)
        precondition(memory.read(offset: 0x20000, length: 2) == nil)

        let initialBreak = dispatcher.dispatch(number: 12, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let initial) = initialBreak else { preconditionFailure() }
        precondition(initial == 0x40000)

        let grown = dispatcher.dispatch(number: 12, arguments: [0x42000, 0, 0, 0, 0, 0])!
        guard case .returned(let grownValue) = grown else { preconditionFailure() }
        precondition(grownValue == 0x42000)

        let shrunk = dispatcher.dispatch(number: 12, arguments: [0x41000, 0, 0, 0, 0, 0])!
        guard case .returned(let shrunkValue) = shrunk else { preconditionFailure() }
        precondition(shrunkValue == 0x41000)

        // brk must grow beyond the initial mmap hint when no mmap is live.
        let extended = dispatcher.dispatch(number: 12, arguments: [0x90000, 0, 0, 0, 0, 0])!
        guard case .returned(let extendedValue) = extended else { preconditionFailure() }
        precondition(extendedValue == 0x90000)
        let mappingAboveExpandedHeap = dispatcher.dispatch(number: 9, arguments: [0, 4096, 3, 0x22, UInt64.max, 0])!
        guard case .returned(let mappingAboveExpandedHeapAddress) = mappingAboveExpandedHeap else { preconditionFailure() }
        precondition(mappingAboveExpandedHeapAddress == 0x90000)
        let unmapExpandedHeapMapping = dispatcher.dispatch(number: 11, arguments: [mappingAboveExpandedHeapAddress, 4096, 0, 0, 0, 0])!
        guard case .returned(let unmapExpandedHeapValue) = unmapExpandedHeapMapping else { preconditionFailure() }
        precondition(unmapExpandedHeapValue == 0)
        let shrunkAgain = dispatcher.dispatch(number: 12, arguments: [0x41000, 0, 0, 0, 0, 0])!
        guard case .returned(let shrunkAgainValue) = shrunkAgain else { preconditionFailure() }
        precondition(shrunkAgainValue == 0x41000)

        // A successful shrink rewinds mmap's search hint to the first free
        // page after the minimum reservation, rather than retaining 0x90000.
        let rewoundMapping = dispatcher.dispatch(number: 9, arguments: [0, 4096, 3, 0x22, UInt64.max, 0])!
        guard case .returned(let rewoundAddress) = rewoundMapping else { preconditionFailure() }
        precondition(rewoundAddress == 0x50000)
        let rewoundUnmap = dispatcher.dispatch(number: 11, arguments: [rewoundAddress, 4096, 0, 0, 0, 0])!
        guard case .returned(let rewoundUnmapValue) = rewoundUnmap else { preconditionFailure() }
        precondition(rewoundUnmapValue == 0)
        precondition(memory.write(Data([0xAA, 0xBB]), offset: 0x40000))
        let heapUnmap = dispatcher.dispatch(number: 11, arguments: [0x40000, 4096, 0, 0, 0, 0])!
        guard case .returned(let heapUnmapValue) = heapUnmap else { preconditionFailure() }
        precondition(heapUnmapValue == 0)
        precondition(memory.read(offset: 0x40000, length: 2) == nil)

        let mapping = dispatcher.dispatch(number: 9, arguments: [0, 8192, 3, 0x22, UInt64.max, 0])!
        guard case .returned(let mapped) = mapping else { preconditionFailure() }
        precondition(mapped >= 0x10000 && mapped % 4096 == 0)
        precondition(memory.write(Data([1, 2, 3]), offset: mapped))

        // All Linux PROT_READ/WRITE/EXEC combinations are preserved by mmap.
        for protection: UInt64 in [0, 1, 2, 4, 5, 6, 7] {
            let mappedProtection = dispatcher.dispatch(
                number: 9, arguments: [0x60000, 4096, protection, 0x22, UInt64.max, 0]
            )!
            guard case .returned(let protectionAddress) = mappedProtection else { preconditionFailure() }
            precondition(protectionAddress == 0x60000)
            precondition(memory.hasPermission(offset: protectionAddress, length: 1, required: 0x4) == (protection & 0x4 != 0))
            precondition((memory.read(offset: protectionAddress, length: 1) != nil) == (protection & 0x1 != 0))
            precondition(memory.write(Data([0x5A]), offset: protectionAddress) == (protection & 0x2 != 0))
            let release = dispatcher.dispatch(number: 11, arguments: [protectionAddress, 4096, 0, 0, 0, 0])!
            guard case .returned(let releaseValue) = release else { preconditionFailure() }
            precondition(releaseValue == 0)
        }
        let invalidProtection = dispatcher.dispatch(
            number: 9, arguments: [0x60000, 4096, 8, 0x22, UInt64.max, 0]
        )!
        guard case .returned(let invalidProtectionValue) = invalidProtection else { preconditionFailure() }
        precondition(invalidProtectionValue == UInt64(bitPattern: Int64(-22)))
        let unsupportedFlags = dispatcher.dispatch(
            number: 9, arguments: [0x60000, 4096, 3, 0x4022, UInt64.max, 0]
        )!
        guard case .returned(let unsupportedFlagsValue) = unsupportedFlags else { preconditionFailure() }
        precondition(unsupportedFlagsValue == UInt64(bitPattern: Int64(-22)))
        let conflictingFixedFlags = dispatcher.dispatch(
            number: 9, arguments: [0x60000, 4096, 3, 0x100032, UInt64.max, 0]
        )!
        guard case .returned(let conflictingFixedFlagsValue) = conflictingFixedFlags else { preconditionFailure() }
        precondition(conflictingFixedFlagsValue == UInt64(bitPattern: Int64(-22)))
        // Rejected requests must not reserve the hinted address.
        let validAfterRejected = dispatcher.dispatch(
            number: 9, arguments: [0x60000, 4096, 3, 0x22, UInt64.max, 0]
        )!
        guard case .returned(let validAfterRejectedValue) = validAfterRejected else { preconditionFailure() }
        precondition(validAfterRejectedValue == 0x60000)
        let hinted = dispatcher.dispatch(number: 9, arguments: [0x48000, 4096, 3, 0x22, UInt64.max, 0])!
        guard case .returned(let hintedAddress) = hinted else { preconditionFailure() }
        precondition(hintedAddress == 0x48000)
        precondition(memory.write(Data([7, 8, 9]), offset: hintedAddress))
        let hintedProtection = dispatcher.dispatch(number: 10, arguments: [hintedAddress, 4096, 1, 0, 0, 0])!
        guard case .returned(let hintedProtectionValue) = hintedProtection else { preconditionFailure() }
        precondition(hintedProtectionValue == 0)
        precondition(memory.read(offset: hintedAddress, length: 3) == Data([7, 8, 9]))
        precondition(!memory.write(Data([1]), offset: hintedAddress))
        let unalignedProtection = dispatcher.dispatch(number: 10, arguments: [hintedAddress + 1, 4096, 1, 0, 0, 0])!
        guard case .returned(let unalignedProtectionValue) = unalignedProtection else { preconditionFailure() }
        precondition(unalignedProtectionValue == UInt64(bitPattern: Int64(-22)))
        let nextHinted = dispatcher.dispatch(number: 9, arguments: [0x47000, 8192, 3, 0x22, UInt64.max, 0])!
        guard case .returned(let nextHintedAddress) = nextHinted else { preconditionFailure() }
        precondition(nextHintedAddress == 0x49000)

        precondition(memory.write(Data([4, 5, 6]), offset: mapped + 4096))
        let protection = dispatcher.dispatch(number: 10, arguments: [mapped, 4096, 1, 0, 0, 0])!
        guard case .returned(let protectionValue) = protection else { preconditionFailure() }
        precondition(protectionValue == 0)
        precondition(memory.read(offset: mapped, length: 3) == Data([1, 2, 3]))
        precondition(!memory.write(Data([0xFF]), offset: mapped))
        let advice = dispatcher.dispatch(number: 28, arguments: [mapped, 4096, 0, 0, 0, 0])!
        guard case .returned(let adviceValue) = advice else { preconditionFailure() }
        precondition(adviceValue == 0)

        let fixed = dispatcher.dispatch(number: 9, arguments: [mapped, 4096, 3, 0x32, UInt64.max, 0])!
        guard case .returned(let fixedAddress) = fixed else { preconditionFailure() }
        precondition(fixedAddress == mapped)
        precondition(memory.read(offset: mapped, length: 3) == Data([0, 0, 0]))
        precondition(memory.read(offset: mapped + 4096, length: 3) == Data([4, 5, 6]))

        let noReplace = dispatcher.dispatch(number: 9, arguments: [mapped, 4096, 3, 0x100022, UInt64.max, 0])!
        guard case .returned(let noReplaceValue) = noReplace else { preconditionFailure() }
        precondition(noReplaceValue == UInt64(bitPattern: Int64(-17)))

        let unmapMapping = dispatcher.dispatch(
            number: 9, arguments: [0x4B000, 0x6000, 3, 0x22, UInt64.max, 0]
        )!
        guard case .returned(let unmapMappingAddress) = unmapMapping else { preconditionFailure() }
        precondition(unmapMappingAddress == 0x4B000)
        precondition(memory.write(Data([10, 11, 12]), offset: 0x4B000))
        let unmap = dispatcher.dispatch(number: 11, arguments: [0x4B000, 0x6000, 0, 0, 0, 0])!
        guard case .returned(let unmapValue) = unmap else { preconditionFailure() }
        precondition(unmapValue == 0)
        precondition(memory.read(offset: 0x4B000, length: 3) == nil)
        precondition(memory.read(offset: mapped, length: 3) == Data([0, 0, 0]))
        precondition(memory.read(offset: mapped + 4096, length: 3) == Data([4, 5, 6]))

        let protectionAfterUnmap = dispatcher.dispatch(number: 10, arguments: [unmapMappingAddress, 4096, 1, 0, 0, 0])!
        guard case .returned(let protectionAfterUnmapValue) = protectionAfterUnmap else { preconditionFailure() }
        precondition(protectionAfterUnmapValue == UInt64(bitPattern: Int64(-12)))

        let unmapRemainder = dispatcher.dispatch(number: 11, arguments: [mapped + 4096, 4096, 0, 0, 0, 0])!
        guard case .returned(let unmapRemainderValue) = unmapRemainder else { preconditionFailure() }
        precondition(unmapRemainderValue == 0)
        precondition(memory.read(offset: mapped + 4096, length: 3) == nil)

        let invalidMmapFD = dispatcher.dispatch(number: 9, arguments: [0, 4096, 3, 0x22, 0, 0])!
        guard case .returned(let invalidMmapFDValue) = invalidMmapFD else { preconditionFailure() }
        precondition(invalidMmapFDValue == UInt64(bitPattern: Int64(-22)))

        // The non-fixed 0x47000 hint overlaps the existing 0x48000 mapping,
        // so mmap relocates to 0x49000 and leaves the original hint unmapped.
        precondition(!memory.hasMappedPages(offset: 0x47000, length: 4096))
        precondition(memory.write(Data([0x11, 0x22, 0x33]), offset: 0x49000))
        let partialFixed = dispatcher.dispatch(number: 9, arguments: [0x47000, 8192, 3, 0x32, UInt64.max, 0])!
        guard case .returned(let partialFixedAddress) = partialFixed else { preconditionFailure() }
        precondition(partialFixedAddress == 0x47000)
        precondition(memory.read(offset: 0x47000, length: 3) == Data([0, 0, 0]))
        precondition(memory.read(offset: 0x48000, length: 3) == Data([0, 0, 0]))
        precondition(memory.read(offset: 0x49000, length: 3) == Data([0x11, 0x22, 0x33]))
        let preservedSuffixProtection = dispatcher.dispatch(number: 10, arguments: [0x49000, 4096, 1, 0, 0, 0])!
        guard case .returned(let preservedSuffixResult) = preservedSuffixProtection else { preconditionFailure() }
        precondition(preservedSuffixResult == 0)
        precondition(memory.read(offset: 0x49000, length: 3) == Data([0x11, 0x22, 0x33]))
        precondition(!memory.write(Data([0x44]), offset: 0x49000))

        let outputLog = EmulationLog()
        let outputDispatcher = LinuxSyscallDispatcher(memory: memory, log: outputLog)
        try outputDispatcher.configure(programBreak: 0x41000, stackBase: 0x3F0000)

        // stdin is a bounded blocking byte queue; partial reads preserve the remainder.
        let queuedInput = Data("hello\n".utf8)
        precondition(outputDispatcher.enqueueStandardInput(queuedInput) == queuedInput.count)
        let firstInputRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                       arg2: 3, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let firstInputCount) = firstInputRead else { preconditionFailure() }
        precondition(firstInputCount == 3)
        precondition(memory.read(offset: 0x3F3000, length: 3) == Data("hel".utf8))
        let remainingInputRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3003,
                                                           arg2: 3, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let remainingInputCount) = remainingInputRead else { preconditionFailure() }
        precondition(remainingInputCount == 3)
        precondition(memory.read(offset: 0x3F3003, length: 3) == Data("lo\n".utf8))

        // Invalid guest memory returns EFAULT without consuming queued input.
        let faultInput = Data("F".utf8)
        precondition(outputDispatcher.enqueueStandardInput(faultInput) == 1)
        let faultRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0xFFFF_FFFF_FFFF_F000,
                                                  arg2: 1, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let faultValue) = faultRead else { preconditionFailure() }
        precondition(faultValue == UInt64(bitPattern: Int64(-14)))
        let recoveredRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                      arg2: 1, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let recoveredCount) = recoveredRead else { preconditionFailure() }
        precondition(recoveredCount == 1)
        precondition(memory.read(offset: 0x3F3000, length: 1) == faultInput)
        precondition(outputDispatcher.enqueueStandardInput(Data(repeating: 0x41, count: 65_537)) == 0)

        // Empty reads wait for host input and are interrupted cleanly on guest stop.
        let blockedReadDone = DispatchSemaphore(value: 0)
        let blockedReadResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        DispatchQueue.global().async {
            blockedReadResult.set(outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                            arg2: 4, arg3: 0, arg4: 0, arg5: 0)!)
            blockedReadDone.signal()
        }
        precondition(blockedReadDone.wait(timeout: .now() + .milliseconds(25)) == .timedOut)
        let arrivingInput = Data("wait".utf8)
        precondition(outputDispatcher.enqueueStandardInput(arrivingInput) == arrivingInput.count)
        precondition(blockedReadDone.wait(timeout: .now() + .seconds(1)) == .success)
        guard case .returned(let blockedReadCount)? = blockedReadResult.get() else { preconditionFailure() }
        precondition(blockedReadCount == 4)
        precondition(memory.read(offset: 0x3F3000, length: 4) == arrivingInput)

        let interruptedReadDone = DispatchSemaphore(value: 0)
        let interruptedReadResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        DispatchQueue.global().async {
            interruptedReadResult.set(outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                                arg2: 4, arg3: 0, arg4: 0, arg5: 0)!)
            interruptedReadDone.signal()
        }
        precondition(interruptedReadDone.wait(timeout: .now() + .milliseconds(25)) == .timedOut)
        outputDispatcher.interruptStandardInputRead()
        precondition(interruptedReadDone.wait(timeout: .now() + .seconds(1)) == .success)
        guard case .returned(let interruptedReadValue)? = interruptedReadResult.get() else { preconditionFailure() }
        precondition(interruptedReadValue == UInt64(bitPattern: Int64(-4)))
        outputDispatcher.clearStandardInputInterrupt()

        // Pausing a blocked read returns a host-only outcome and preserves the read for resume.
        let pausedReadDone = DispatchSemaphore(value: 0)
        let pausedReadResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        DispatchQueue.global().async {
            pausedReadResult.set(outputDispatcher.dispatch(number: 0,
                                                           arguments: [0, 0x3F3000, 5, 0, 0, 0])!)
            pausedReadDone.signal()
        }
        precondition(pausedReadDone.wait(timeout: .now() + .milliseconds(25)) == .timedOut)
        outputDispatcher.pauseStandardInputRead()
        precondition(pausedReadDone.wait(timeout: .now() + .seconds(1)) == .success)
        guard case .paused? = pausedReadResult.get() else { preconditionFailure() }
        let resumedInput = Data("pause".utf8)
        precondition(outputDispatcher.enqueueStandardInput(resumedInput) == resumedInput.count)
        outputDispatcher.clearStandardInputPause()
        let resumedRead = outputDispatcher.dispatch(number: 0,
                                                     arguments: [0, 0x3F3000, UInt64(resumedInput.count), 0, 0, 0])!
        guard case .returned(let resumedCount) = resumedRead else { preconditionFailure() }
        precondition(resumedCount == UInt64(resumedInput.count))
        precondition(memory.read(offset: 0x3F3000, length: resumedInput.count) == resumedInput)


        // A paused nanosleep preserves its remaining guest duration across syscall re-execution.
        let sleepRequest: UInt64 = 0x1320
        let sleepRemaining: UInt64 = 0x1330
        precondition(memory.writeUInt64Pair(1, 0, offset: sleepRequest))
        let pausedSleepDone = DispatchSemaphore(value: 0)
        let pausedSleepResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        let sleepDispatchStartedAt = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global().async {
            pausedSleepResult.set(sleepDispatcher.dispatch(
                number: 35, arguments: [sleepRequest, sleepRemaining, 0, 0, 0, 0]
            )!)
            pausedSleepDone.signal()
        }
        precondition(pausedSleepDone.wait(timeout: .now() + .milliseconds(25)) == .timedOut)
        sleepDispatcher.pauseStandardInputRead()
        let sleepPauseRequestedAt = ProcessInfo.processInfo.systemUptime
        precondition(pausedSleepDone.wait(timeout: .now() + .seconds(2)) == .success)
        let pauseOutcome = pausedSleepResult.get()
        guard case .paused? = pauseOutcome else {
            preconditionFailure("Expected paused nanosleep after host pause, got \(String(describing: pauseOutcome))")
        }
        Thread.sleep(forTimeInterval: 0.1)
        let sleepPauseClearedAt = ProcessInfo.processInfo.systemUptime
        sleepDispatcher.clearStandardInputPause()
        let resumedSleepStart = ProcessInfo.processInfo.systemUptime
        let resumedSleep = sleepDispatcher.dispatch(
            number: 35, arguments: [sleepRequest, sleepRemaining, 0, 0, 0, 0]
        )!
        let resumedSleepDuration = ProcessInfo.processInfo.systemUptime - resumedSleepStart
        guard case .returned(let resumedSleepValue) = resumedSleep else { preconditionFailure() }
        let sleepPauseDuration = sleepPauseClearedAt - sleepPauseRequestedAt
        let elapsedBeforePause = sleepPauseRequestedAt - sleepDispatchStartedAt
        // The host queue can delay the pause request after the initial wait. Compare against
        // the remaining guest interval at the actual request time, not an assumed 25 ms.
        let expectedRemainingSleep = max(0, 1.0 - elapsedBeforePause)
        precondition(resumedSleepValue == 0)
        precondition(sleepPauseDuration >= 0.08, "Host pause was too short: \(sleepPauseDuration)s")
        precondition(expectedRemainingSleep > 0.1, "Host scheduling consumed the guest sleep before pause: \(elapsedBeforePause)s")
        precondition(
            resumedSleepDuration >= expectedRemainingSleep - 0.02,
            "Resumed nanosleep lasted \(resumedSleepDuration)s; expected at least \(expectedRemainingSleep - 0.02)s after \(sleepPauseDuration)s of pause (elapsed before pause \(elapsedBeforePause)s)"
        )

        // A host stop interrupts a blocked nanosleep and writes the remaining timespec.
        precondition(memory.writeUInt64Pair(1, 0, offset: sleepRequest))
        let interruptedSleepDone = DispatchSemaphore(value: 0)
        let interruptedSleepResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        DispatchQueue.global().async {
            interruptedSleepResult.set(sleepDispatcher.dispatch(
                number: 35, arguments: [sleepRequest, sleepRemaining, 0, 0, 0, 0]
            )!)
            interruptedSleepDone.signal()
        }
        precondition(interruptedSleepDone.wait(timeout: .now() + .milliseconds(25)) == .timedOut)
        sleepDispatcher.interruptStandardInputRead()
        precondition(interruptedSleepDone.wait(timeout: .now() + .seconds(1)) == .success)
        guard case .returned(let interruptedSleepValue)? = interruptedSleepResult.get() else {
            preconditionFailure()
        }
        precondition(interruptedSleepValue == UInt64(bitPattern: Int64(-4)))
        precondition(memory.readUInt64(offset: sleepRemaining) == 0)
        let remainingNanoseconds = memory.readUInt64(offset: sleepRemaining + 8)!
        precondition(remainingNanoseconds > 0 && remainingNanoseconds < 1_000_000_000)
        sleepDispatcher.clearStandardInputInterrupt()

        // CLOCK_REALTIME absolute sleeps must retain paused guest time even though
        // the pause interval is measured with the host monotonic clock.
        let absoluteSleepDeadline = Date().timeIntervalSince1970 + 0.75
        let absoluteSleepSeconds = UInt64(absoluteSleepDeadline)
        let absoluteSleepNanoseconds = UInt64(
            (absoluteSleepDeadline - floor(absoluteSleepDeadline)) * 1_000_000_000
        )
        let absoluteSleepRequest: UInt64 = 0x1340
        precondition(memory.writeUInt64Pair(
            absoluteSleepSeconds, absoluteSleepNanoseconds, offset: absoluteSleepRequest
        ))
        sleepDispatcher.pauseStandardInputRead()
        let absoluteSleepPauseStartedAt = ProcessInfo.processInfo.systemUptime
        let absoluteSleepDone = DispatchSemaphore(value: 0)
        let absoluteSleepResult = LockedBox<LinuxSyscallDispatcher.Outcome>()
        DispatchQueue.global().async {
            absoluteSleepResult.set(sleepDispatcher.dispatch(
                number: 230,
                arguments: [0, 1, absoluteSleepRequest, 0, 0, 0]
            )!)
            absoluteSleepDone.signal()
        }
        precondition(absoluteSleepDone.wait(timeout: .now() + .seconds(1)) == .success)
        guard case .paused? = absoluteSleepResult.get() else {
            preconditionFailure("Expected paused CLOCK_REALTIME absolute sleep")
        }
        Thread.sleep(forTimeInterval: 0.25)
        let absoluteSleepPauseEndedAt = ProcessInfo.processInfo.systemUptime
        sleepDispatcher.clearStandardInputPause()
        let absoluteSleepResumeStartedAt = Date().timeIntervalSince1970
        let resumedAbsoluteSleep = sleepDispatcher.dispatch(
            number: 230,
            arguments: [0, 1, absoluteSleepRequest, 0, 0, 0]
        )!
        let resumedAbsoluteSleepDuration = Date().timeIntervalSince1970 - absoluteSleepResumeStartedAt
        guard case .returned(let absoluteSleepValue) = resumedAbsoluteSleep else {
            preconditionFailure("Expected CLOCK_REALTIME absolute sleep to finish")
        }
        let absoluteSleepPauseDuration = absoluteSleepPauseEndedAt - absoluteSleepPauseStartedAt
        let expectedAbsoluteSleepRemaining = max(
            0,
            absoluteSleepDeadline + absoluteSleepPauseDuration - absoluteSleepResumeStartedAt
        )
        precondition(absoluteSleepValue == 0)
        precondition(absoluteSleepPauseDuration >= 0.2)
        precondition(
            resumedAbsoluteSleepDuration >= expectedAbsoluteSleepRemaining - 0.05,
            "CLOCK_REALTIME absolute sleep resumed for \(resumedAbsoluteSleepDuration)s; expected at least \(expectedAbsoluteSleepRemaining - 0.05)s after pause"
        )

        // Closing stdin drains queued bytes before returning EOF.
        let beforeEOF = Data("end".utf8)
        precondition(outputDispatcher.enqueueStandardInput(beforeEOF) == beforeEOF.count)
        outputDispatcher.closeStandardInput()
        let finalQueuedRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                        arg2: 8, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let finalQueuedCount) = finalQueuedRead else { preconditionFailure() }
        precondition(finalQueuedCount == beforeEOF.count)
        precondition(memory.read(offset: 0x3F3000, length: beforeEOF.count) == beforeEOF)
        let eofRead = outputDispatcher.dispatch(number: 0, arg0: 0, arg1: 0x3F3000,
                                                arg2: 4, arg3: 0, arg4: 0, arg5: 0)!
        guard case .returned(let eofValue) = eofRead else { preconditionFailure() }
        precondition(eofValue == 0)

        let output = String(repeating: "x", count: 12_000)
        precondition(memory.write(Data(output.utf8), offset: 0x3F1000))
        let write = outputDispatcher.dispatch(number: 1, arguments: [1, 0x3F1000, 12_000, 0, 0, 0])!
        guard case .returned(let written) = write else { preconditionFailure() }
        precondition(written == 12_000)
        precondition(outputLog.messages.map { $0.replacingOccurrences(of: "[guest stdout] ", with: "") }.joined() == output)

        let unicodeOutput = String(repeating: "🙂", count: 3_000)
        precondition(memory.write(Data(unicodeOutput.utf8), offset: 0x3F2000))
        let unicodeWrite = outputDispatcher.dispatch(number: 1, arguments: [1, 0x3F2000, UInt64(unicodeOutput.utf8.count), 0, 0, 0])!
        guard case .returned(let unicodeWritten) = unicodeWrite else { preconditionFailure() }
        precondition(unicodeWritten == UInt64(unicodeOutput.utf8.count))
        precondition(outputLog.messages.suffix(3).map { $0.replacingOccurrences(of: "[guest stdout] ", with: "") }.joined() == unicodeOutput)

        let stderrLog = EmulationLog()
        let stderrDispatcher = LinuxSyscallDispatcher(memory: memory, log: stderrLog)
        try stderrDispatcher.configure(programBreak: 0x41000, stackBase: 0x3F0000)
        let stderrOutput = Data("stderr output".utf8)
        precondition(memory.write(stderrOutput, offset: 0x3F3000))
        let stderrWrite = stderrDispatcher.dispatch(
            number: 1, arguments: [2, 0x3F3000, UInt64(stderrOutput.count), 0, 0, 0]
        )!
        guard case .returned(let stderrWritten) = stderrWrite else { preconditionFailure() }
        precondition(stderrWritten == UInt64(stderrOutput.count))
        precondition(stderrLog.messages == ["[guest stderr] stderr output"])


        // Linux writev (syscall 20) concatenates bounded guest iovecs without
        // exposing guest descriptors to the host filesystem.
        let vectorFirst = Data("hello ".utf8)
        let vectorSecond = Data("world".utf8)
        precondition(memory.write(vectorFirst, offset: 0x3F3000))
        precondition(memory.write(vectorSecond, offset: 0x3F4000))
        precondition(memory.writeUInt64(0x3F3000, offset: 0x3F2000))
        precondition(memory.writeUInt64(UInt64(vectorFirst.count), offset: 0x3F2008))
        precondition(memory.writeUInt64(0x3F4000, offset: 0x3F2010))
        precondition(memory.writeUInt64(UInt64(vectorSecond.count), offset: 0x3F2018))
        let vectorWrite = outputDispatcher.dispatch(
            number: 20, arg0: 1, arg1: 0x3F2000, arg2: 2, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let vectorBytes) = vectorWrite else { preconditionFailure() }
        precondition(vectorBytes == 11)
        precondition(outputLog.messages.last == "[guest stdout] hello world")

        // A UTF-8 scalar split across iovecs must be decoded after concatenation.
        let emojiBytes = Array("🙂".utf8)
        precondition(memory.write(Data(emojiBytes[0..<2]), offset: 0x3F3000))
        precondition(memory.write(Data(emojiBytes[2..<4]), offset: 0x3F4000))
        precondition(memory.writeUInt64(0x3F3000, offset: 0x3F2000))
        precondition(memory.writeUInt64(2, offset: 0x3F2008))
        precondition(memory.writeUInt64(0x3F4000, offset: 0x3F2010))
        precondition(memory.writeUInt64(2, offset: 0x3F2018))
        let splitUnicodeWrite = outputDispatcher.dispatch(
            number: 20, arg0: 2, arg1: 0x3F2000, arg2: 2, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let splitUnicodeBytes) = splitUnicodeWrite else { preconditionFailure() }
        precondition(splitUnicodeBytes == 4)
        precondition(outputLog.messages.last == "[guest stderr] 🙂")

        let invalidVector = outputDispatcher.dispatch(
            number: 20, arg0: 1, arg1: UInt64.max - 8, arg2: 1, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let invalidVectorValue) = invalidVector else { preconditionFailure() }
        precondition(invalidVectorValue == UInt64(bitPattern: Int64(-14)))

        let invalidVectorDescriptor = outputDispatcher.dispatch(
            number: 20, arg0: 3, arg1: 0x3F2000, arg2: 2, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let invalidVectorDescriptorValue) = invalidVectorDescriptor else { preconditionFailure() }
        precondition(invalidVectorDescriptorValue == UInt64(bitPattern: Int64(-9)))

        let tooManyVectors = outputDispatcher.dispatch(
            number: 20, arg0: 1, arg1: 0x3F2000, arg2: 1025, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let tooManyVectorsValue) = tooManyVectors else { preconditionFailure() }
        precondition(tooManyVectorsValue == UInt64(bitPattern: Int64(-22)))

        precondition(memory.writeUInt64(0x3F5000, offset: 0x3F2020))
        precondition(memory.writeUInt64(1_048_577, offset: 0x3F2028))
        let oversizedVector = outputDispatcher.dispatch(
            number: 20, arg0: 1, arg1: 0x3F2020, arg2: 1, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let oversizedVectorValue) = oversizedVector else { preconditionFailure() }
        precondition(oversizedVectorValue == UInt64(bitPattern: Int64(-22)))

        let noVectors = outputDispatcher.dispatch(
            number: 20, arg0: 1, arg1: UInt64.max, arg2: 0, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let noVectorsValue) = noVectors else { preconditionFailure() }
        precondition(noVectorsValue == 0)

        let closeStdout = outputDispatcher.dispatch(number: 3, arguments: [1, 0, 0, 0, 0, 0])!
        guard case .returned(let closeStdoutValue) = closeStdout else { preconditionFailure() }
        precondition(closeStdoutValue == 0)
        let closedStdoutWrite = outputDispatcher.dispatch(number: 1, arguments: [1, 0x3F3000, 1, 0, 0, 0])!
        guard case .returned(let closedStdoutValue) = closedStdoutWrite else { preconditionFailure() }
        precondition(closedStdoutValue == UInt64(bitPattern: Int64(-9)))
        let repeatedStdoutClose = outputDispatcher.dispatch(number: 3, arguments: [1, 0, 0, 0, 0, 0])!
        guard case .returned(let repeatedStdoutCloseValue) = repeatedStdoutClose else { preconditionFailure() }
        precondition(repeatedStdoutCloseValue == UInt64(bitPattern: Int64(-9)))

        let closeStderr = outputDispatcher.dispatch(number: 3, arguments: [2, 0, 0, 0, 0, 0])!
        guard case .returned(let closeStderrValue) = closeStderr else { preconditionFailure() }
        precondition(closeStderrValue == 0)
        let closedStderrWritev = outputDispatcher.dispatch(
            number: 20, arg0: 2, arg1: 0x3F2000, arg2: 2, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let closedStderrValue) = closedStderrWritev else { preconditionFailure() }
        precondition(closedStderrValue == UInt64(bitPattern: Int64(-9)))

        let invalidClose = outputDispatcher.dispatch(number: 3, arguments: [3, 0, 0, 0, 0, 0])!
        guard case .returned(let invalidCloseValue) = invalidClose else { preconditionFailure() }
        precondition(invalidCloseValue == UInt64(bitPattern: Int64(-9)))

        outputDispatcher.reset()
        let reopenedStdoutWrite = outputDispatcher.dispatch(number: 1, arguments: [1, 0x3F3000, 1, 0, 0, 0])!
        guard case .returned(let reopenedStdoutValue) = reopenedStdoutWrite else { preconditionFailure() }
        precondition(reopenedStdoutValue == 1)

        let invalidRandomFlags = dispatcher.dispatch(number: 318, arguments: [0x40800, 8, 8, 0, 0, 0])!
        guard case .returned(let invalidRandomFlagsValue) = invalidRandomFlags else { preconditionFailure() }
        precondition(invalidRandomFlagsValue == UInt64(bitPattern: Int64(-22)))

        let random = dispatcher.dispatch(number: 318, arguments: [mapped, 32, 0, 0, 0, 0])!
        guard case .returned(let randomValue) = random else { preconditionFailure() }
        precondition(randomValue == 32)
        precondition(memory.read(offset: mapped, length: 32) != nil)

        let clock = dispatcher.dispatch(number: 228, arguments: [1, 0x1100, 0, 0, 0, 0])!
        guard case .returned(let clockValue) = clock else { preconditionFailure() }
        precondition(clockValue == 0)
        precondition(memory.readUInt64(offset: 0x1100) != nil)
        precondition(memory.readUInt64(offset: 0x1108)! < 1_000_000_000)

        // Linux CLOCK_REALTIME_COARSE and CLOCK_MONOTONIC_COARSE are valid
        // clock_gettime IDs; their reported values have millisecond precision.
        for (clockID, outputAddress) in [(UInt64(5), UInt64(0x1140)), (UInt64(6), UInt64(0x1160))] {
            let coarseClock = dispatcher.dispatch(
                number: 228, arguments: [clockID, outputAddress, 0, 0, 0, 0]
            )!
            guard case .returned(let coarseClockValue) = coarseClock else { preconditionFailure() }
            precondition(coarseClockValue == 0)
            let seconds = memory.readUInt64(offset: outputAddress)!
            let nanoseconds = memory.readUInt64(offset: outputAddress + 8)!
            precondition(nanoseconds < 1_000_000_000)
            precondition(nanoseconds % 1_000_000 == 0)
            if clockID == 5 { precondition(seconds >= 1_700_000_000) }
        }
        let unsupportedClock = dispatcher.dispatch(
            number: 228, arguments: [4, 0x1180, 0, 0, 0, 0]
        )!
        guard case .returned(let unsupportedClockValue) = unsupportedClock else { preconditionFailure() }
        precondition(unsupportedClockValue == UInt64(bitPattern: Int64(-22)))

        let timeval = dispatcher.dispatch(number: 96, arguments: [0x1200, 0, 0, 0, 0, 0])!
        guard case .returned(let timevalValue) = timeval else { preconditionFailure() }
        precondition(timevalValue == 0)
        precondition(memory.readUInt64(offset: 0x1200) != nil)
        precondition(memory.readUInt64(offset: 0x1208)! < 1_000_000)


        // nanosleep and clock_nanosleep validate Linux timespecs and clock IDs.
        precondition(memory.writeUInt64Pair(0, 1_000_000, offset: 0x1300))
        let nanosleep = sleepDispatcher.dispatch(number: 35, arguments: [0x1300, 0x1310, 0, 0, 0, 0])!
        guard case .returned(let nanosleepValue) = nanosleep else { preconditionFailure() }
        precondition(nanosleepValue == 0)

        precondition(memory.writeUInt64Pair(0, 1_000_000_000, offset: 0x1300))
        let invalidNanosleep = sleepDispatcher.dispatch(number: 35, arguments: [0x1300, 0x1310, 0, 0, 0, 0])!
        guard case .returned(let invalidNanosleepValue) = invalidNanosleep else { preconditionFailure() }
        precondition(invalidNanosleepValue == UInt64(bitPattern: Int64(-22)))

        precondition(memory.writeUInt64Pair(UInt64.max, 0, offset: 0x1300))
        let negativeNanosleep = sleepDispatcher.dispatch(number: 35, arguments: [0x1300, 0, 0, 0, 0, 0])!
        guard case .returned(let negativeNanosleepValue) = negativeNanosleep else { preconditionFailure() }
        precondition(negativeNanosleepValue == UInt64(bitPattern: Int64(-22)))

        let badNanosleepPointer = sleepDispatcher.dispatch(number: 35, arguments: [UInt64.max, 0, 0, 0, 0, 0])!
        guard case .returned(let badNanosleepPointerValue) = badNanosleepPointer else { preconditionFailure() }
        precondition(badNanosleepPointerValue == UInt64(bitPattern: Int64(-14)))

        precondition(memory.writeUInt64Pair(0, 0, offset: 0x1300))
        let absolutePastSleep = sleepDispatcher.dispatch(
            number: 230, arguments: [1, 1, 0x1300, 0x1310, 0, 0]
        )!
        guard case .returned(let absolutePastSleepValue) = absolutePastSleep else { preconditionFailure() }
        precondition(absolutePastSleepValue == 0)

        let invalidSleepClock = sleepDispatcher.dispatch(
            number: 230, arguments: [2, 0, 0x1300, 0, 0, 0]
        )!
        guard case .returned(let invalidSleepClockValue) = invalidSleepClock else { preconditionFailure() }
        precondition(invalidSleepClockValue == UInt64(bitPattern: Int64(-22)))

        let invalidSleepFlags = sleepDispatcher.dispatch(
            number: 230, arguments: [1, 2, 0x1300, 0, 0, 0]
        )!
        guard case .returned(let invalidSleepFlagsValue) = invalidSleepFlags else { preconditionFailure() }
        precondition(invalidSleepFlagsValue == UInt64(bitPattern: Int64(-22)))

        // Linux copies the legacy timezone structure to user memory and must reject read-only output pages.
        precondition(memory.mapTransaction(offset: 0x2000, length: 4096,
                                            permissions: 0x1, replaceExisting: false) == .success)
        let readOnlyTimezone = dispatcher.dispatch(number: 96, arguments: [0x1200, 0x2000, 0, 0, 0, 0])!
        guard case .returned(let readOnlyTimezoneValue) = readOnlyTimezone else { preconditionFailure() }
        precondition(readOnlyTimezoneValue == UInt64(bitPattern: Int64(-14)))

        let unameBufferResult = dispatcher.dispatch(
            number: 9, arguments: [0, 0x1000, 3, 0x22, UInt64.max, 0]
        )!
        guard case .returned(let unameBuffer) = unameBufferResult else { preconditionFailure() }
        precondition(unameBuffer < memory.size && unameBuffer & 0xFFF == 0)
        let unameResult = dispatcher.dispatch(number: 63, arguments: [unameBuffer, 0, 0, 0, 0, 0])!
        guard case .returned(let unameStatus) = unameResult else { preconditionFailure() }
        precondition(unameStatus == 0)
        let unameBytes = [UInt8](memory.read(offset: unameBuffer, length: 390)!)
        let unameFields = stride(from: 0, to: 390, by: 65).map { offset -> String in
            let field = unameBytes[offset..<(offset + 65)]
            let end = field.firstIndex(of: 0) ?? field.endIndex
            return String(decoding: field[..<end], as: UTF8.self)
        }
        precondition(unameFields == ["Linux", "akatsubaki", "6.0.0-akatsubaki", "Kenran Buto", "x86_64", "localdomain"])
        let invalidUname = dispatcher.dispatch(number: 63, arguments: [UInt64.max - 100, 0, 0, 0, 0, 0])!
        guard case .returned(let invalidUnameValue) = invalidUname else { preconditionFailure() }
        precondition(invalidUnameValue == UInt64(bitPattern: Int64(-14)))

        let badTimezone = dispatcher.dispatch(number: 96, arguments: [0x3F0000, UInt64.max, 0, 0, 0, 0])!
        guard case .returned(let badTimezoneValue) = badTimezone else { preconditionFailure() }
        precondition(badTimezoneValue == UInt64(bitPattern: Int64(-14)))

        let closeStdin = dispatcher.dispatch(number: 3, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let closeStdinValue) = closeStdin else { preconditionFailure() }
        precondition(closeStdinValue == 0)
        let closedStdinRead = dispatcher.dispatch(number: 0, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let closedStdinValue) = closedStdinRead else { preconditionFailure() }
        precondition(closedStdinValue == UInt64(bitPattern: Int64(-9)))

        let identity = dispatcher.dispatch(number: 39, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let pid) = identity else { preconditionFailure() }
        precondition(pid == 1)
        let scalarIdentity = dispatcher.dispatch(
            number: 39, arg0: 0, arg1: 0, arg2: 0, arg3: 0, arg4: 0, arg5: 0
        )!
        guard case .returned(let scalarPID) = scalarIdentity else { preconditionFailure() }
        precondition(scalarPID == 1)
        precondition(dispatcher.dispatch(number: 39, arguments: [0]) == nil)
        let unknownSyscall = dispatcher.dispatch(number: 9999, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let unknownSyscallResult) = unknownSyscall else { preconditionFailure() }
        precondition(unknownSyscallResult == UInt64(bitPattern: Int64(-38))) // Linux -ENOSYS

        dispatcher.reset()
        precondition(memory.readUInt64(offset: 0x40800) == nil)
        precondition(memory.readUInt64(offset: mapped) == nil)
        precondition(memory.readUInt64(offset: hintedAddress) == nil)
        let resetBreak = dispatcher.dispatch(number: 12, arguments: [0, 0, 0, 0, 0, 0])!
        guard case .returned(let resetValue) = resetBreak else { preconditionFailure() }
        precondition(resetValue == 0x40000)
        let reopenedInput = Data("ok".utf8)
        precondition(dispatcher.enqueueStandardInput(reopenedInput) == reopenedInput.count)
        let reopenedStdinRead = dispatcher.dispatch(number: 0, arguments: [0, 0x3F3000, 2, 0, 0, 0])!
        guard case .returned(let reopenedStdinValue) = reopenedStdinRead else { preconditionFailure() }
        precondition(reopenedStdinValue == 2)
        precondition(memory.read(offset: 0x3F3000, length: 2) == reopenedInput)


        // Linux fstat/newfstatat metadata ABI and guest-rooted symlink resolution.
        let statRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("akatsubaki-stat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: statRoot, withIntermediateDirectories: true)
        let hostOutside = statRoot.deletingLastPathComponent()
            .appendingPathComponent("outside-\(UUID().uuidString)")
        try Data("host-secret".utf8).write(to: hostOutside)
        defer {
            try? FileManager.default.removeItem(at: statRoot)
            try? FileManager.default.removeItem(at: hostOutside)
        }
        let sampleData = Data("guest-stat-fixture".utf8)
        try sampleData.write(to: statRoot.appendingPathComponent("sample.txt"))
        let mmapData = Data((0..<5000).map { UInt8(($0 * 17) & 0xFF) })
        try mmapData.write(to: statRoot.appendingPathComponent("mapped.bin"))
        let subdirectory = statRoot.appendingPathComponent("subdir", isDirectory: true)
        try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        try Data("nested-fixture".utf8).write(to: subdirectory.appendingPathComponent("nested.txt"))
        try FileManager.default.createSymbolicLink(
            atPath: statRoot.appendingPathComponent("alias.txt").path,
            withDestinationPath: "/sample.txt"
        )
        try FileManager.default.createSymbolicLink(
            atPath: statRoot.appendingPathComponent("relative.txt").path,
            withDestinationPath: "sample.txt"
        )
        try FileManager.default.createSymbolicLink(
            atPath: statRoot.appendingPathComponent("escape").path,
            withDestinationPath: "../\(hostOutside.lastPathComponent)"
        )
        try FileManager.default.createSymbolicLink(
            atPath: statRoot.appendingPathComponent("loop-a").path,
            withDestinationPath: "loop-b"
        )
        try FileManager.default.createSymbolicLink(
            atPath: statRoot.appendingPathComponent("loop-b").path,
            withDestinationPath: "loop-a"
        )
        try dispatcher.configureFileSystem(rootDirectory: statRoot, workingDirectory: statRoot)

        let atFDCWD = UInt64(bitPattern: Int64(-100))
        let mmapPathAddress: UInt64 = 0x1C00
        precondition(memory.write(Data("mapped.bin\0".utf8), offset: mmapPathAddress))
        let openMappedFile = dispatcher.dispatch(
            number: 257, arguments: [atFDCWD, mmapPathAddress, 0, 0, 0, 0]
        )!
        guard case .returned(let mappedFileDescriptor) = openMappedFile else { preconditionFailure() }
        precondition(mappedFileDescriptor >= 3)

        let privateFileMapping = dispatcher.dispatch(
            number: 9, arguments: [0x200000, 8192, 1, 0x02, mappedFileDescriptor, 0]
        )!
        guard case .returned(let privateFileAddress) = privateFileMapping else { preconditionFailure() }
        precondition(privateFileAddress == 0x200000)
        precondition(memory.read(offset: privateFileAddress, length: mmapData.count) == mmapData)
        precondition(memory.read(offset: privateFileAddress + 5000, length: 3192)
                     == Data(repeating: 0, count: 3192))
        precondition(!memory.write(Data([0xFF]), offset: privateFileAddress))

        // File population uses pread semantics and must preserve the descriptor's shared offset.
        let descriptorReadAfterMap = dispatcher.dispatch(
            number: 0, arguments: [mappedFileDescriptor, 0x3F3000, 1, 0, 0, 0]
        )!
        guard case .returned(let descriptorReadCount) = descriptorReadAfterMap else { preconditionFailure() }
        precondition(descriptorReadCount == 1)
        precondition(memory.read(offset: 0x3F3000, length: 1) == Data([mmapData[0]]))

        let duplicateNoReplace = dispatcher.dispatch(
            number: 9, arguments: [privateFileAddress, 4096, 1, 0x100002, mappedFileDescriptor, 0]
        )!
        guard case .returned(let duplicateNoReplaceValue) = duplicateNoReplace else { preconditionFailure() }
        precondition(duplicateNoReplaceValue == UInt64(bitPattern: Int64(-17)))

        let writablePrivateFileMapping = dispatcher.dispatch(
            number: 9, arguments: [0x220000, 4096, 3, 0x02, mappedFileDescriptor, 0]
        )!
        guard case .returned(let writablePrivateFileAddress) = writablePrivateFileMapping else { preconditionFailure() }
        precondition(writablePrivateFileAddress == 0x220000)
        precondition(memory.write(Data([0xEE]), offset: writablePrivateFileAddress))
        precondition(memory.read(offset: writablePrivateFileAddress, length: 1) == Data([0xEE]))
        precondition(memory.read(offset: privateFileAddress, length: 1) == Data([mmapData[0]]),
                     "Writes to one private mapping must not alter a separate mapping.")
        let fileAfterPrivateWrite = try Data(contentsOf: statRoot.appendingPathComponent("mapped.bin"))
        precondition(fileAfterPrivateWrite == mmapData,
                     "MAP_PRIVATE writes must never modify the host file.")

        // MAP_FIXED must replace an existing anonymous mapping, and legacy
        // loader flags must not prevent a private file mapping from succeeding.
        let fixedAnonymousMapping = dispatcher.dispatch(
            number: 9, arguments: [0x230000, 8192, 3, 0x32, UInt64.max, 0]
        )!
        guard case .returned(let fixedAnonymousAddress) = fixedAnonymousMapping else { preconditionFailure() }
        precondition(fixedAnonymousAddress == 0x230000)
        precondition(memory.write(Data([0xAA]), offset: fixedAnonymousAddress))
        let invalidFixedFileDescriptorMapping = dispatcher.dispatch(
            number: 9, arguments: [fixedAnonymousAddress, 4096, 1, 0x12, 999, 0]
        )!
        guard case .returned(let invalidFixedFileDescriptorValue) = invalidFixedFileDescriptorMapping else {
            preconditionFailure()
        }
        precondition(invalidFixedFileDescriptorValue == UInt64(bitPattern: Int64(-9)))
        precondition(memory.read(offset: fixedAnonymousAddress, length: 1) == Data([0xAA]),
                     "An invalid file descriptor must not discard the existing MAP_FIXED mapping.")
        precondition(memory.hasMappedPages(offset: fixedAnonymousAddress, length: 8192))

        let fixedPrivateFileMapping = dispatcher.dispatch(
            number: 9, arguments: [fixedAnonymousAddress, 8192, 1, 0x1812, mappedFileDescriptor, 0]
        )!
        guard case .returned(let fixedPrivateFileAddress) = fixedPrivateFileMapping else { preconditionFailure() }
        precondition(fixedPrivateFileAddress == fixedAnonymousAddress)
        precondition(memory.read(offset: fixedPrivateFileAddress, length: mmapData.count) == mmapData)
        precondition(memory.read(offset: fixedPrivateFileAddress + 5000, length: 3192)
                     == Data(repeating: 0, count: 3192))
        precondition(!memory.write(Data([0xFF]), offset: fixedPrivateFileAddress),
                     "The fixed file mapping must retain its requested read-only protection.")

        let sharedFileMapping = dispatcher.dispatch(
            number: 9, arguments: [0x210000, 4096, 1, 0x01, mappedFileDescriptor, 0]
        )!
        guard case .returned(let sharedFileMappingValue) = sharedFileMapping else { preconditionFailure() }
        precondition(sharedFileMappingValue == UInt64(bitPattern: Int64(-22)))

        let unalignedFileOffset = dispatcher.dispatch(
            number: 9, arguments: [0x210000, 4096, 1, 0x02, mappedFileDescriptor, 1]
        )!
        guard case .returned(let unalignedFileOffsetValue) = unalignedFileOffset else { preconditionFailure() }
        precondition(unalignedFileOffsetValue == UInt64(bitPattern: Int64(-22)))

        let invalidFileDescriptorMapping = dispatcher.dispatch(
            number: 9, arguments: [0x210000, 4096, 1, 0x02, 999, 0]
        )!
        guard case .returned(let invalidFileDescriptorMappingValue) = invalidFileDescriptorMapping else { preconditionFailure() }
        precondition(invalidFileDescriptorMappingValue == UInt64(bitPattern: Int64(-9)))
        precondition(!memory.hasMappedPages(offset: 0x210000, length: 4096))

        let unmapWritablePrivateFile = dispatcher.dispatch(
            number: 11, arguments: [writablePrivateFileAddress, 4096, 0, 0, 0, 0]
        )!
        guard case .returned(let unmapWritablePrivateValue) = unmapWritablePrivateFile else { preconditionFailure() }
        precondition(unmapWritablePrivateValue == 0)
        precondition(!memory.hasMappedPages(offset: writablePrivateFileAddress, length: 4096))
        let closeMappedFile = dispatcher.dispatch(
            number: 3, arguments: [mappedFileDescriptor, 0, 0, 0, 0, 0]
        )!
        guard case .returned(let closeMappedFileValue) = closeMappedFile else { preconditionFailure() }
        precondition(closeMappedFileValue == 0)
        let unmapPrivateFile = dispatcher.dispatch(
            number: 11, arguments: [privateFileAddress, 8192, 0, 0, 0, 0]
        )!
        guard case .returned(let unmapPrivateFileValue) = unmapPrivateFile else { preconditionFailure() }
        precondition(unmapPrivateFileValue == 0)
        precondition(!memory.hasMappedPages(offset: privateFileAddress, length: 8192))

        let statPathAddress: UInt64 = 0x1E00
        func writeStatPath(_ path: String) {
            precondition(memory.write(Data((path + "\0").utf8), offset: statPathAddress))
        }
        func statMode(_ address: UInt64) -> UInt32 {
            let data = memory.read(offset: address + 24, length: 4)!
            return data.enumerated().reduce(UInt32(0)) {
                $0 | (UInt32($1.element) << ($1.offset * 8))
            }
        }
        func statSize(_ address: UInt64) -> UInt64 {
            memory.readUInt64(offset: address + 48)!
        }
        func statxMask(_ address: UInt64) -> UInt32 {
            let data = memory.read(offset: address, length: 4)!
            return data.enumerated().reduce(UInt32(0)) {
                $0 | (UInt32($1.element) << ($1.offset * 8))
            }
        }
        func statxMode(_ address: UInt64) -> UInt16 {
            let data = memory.read(offset: address + 28, length: 2)!
            return UInt16(data[0]) | (UInt16(data[1]) << 8)
        }
        func statxSize(_ address: UInt64) -> UInt64 {
            memory.readUInt64(offset: address + 40)!
        }

        writeStatPath("/alias.txt")
        let openAlias = dispatcher.dispatch(number: 257, arguments: [atFDCWD, statPathAddress, 0, 0, 0, 0])!
        guard case .returned(let aliasFD) = openAlias else { preconditionFailure() }
        precondition(aliasFD >= 3)
        let openNoFollowAlias = dispatcher.dispatch(
            number: 257, arguments: [atFDCWD, statPathAddress, 0x20000, 0, 0, 0]
        )!
        guard case .returned(let openNoFollowAliasValue) = openNoFollowAlias else { preconditionFailure() }
        precondition(openNoFollowAliasValue == UInt64(bitPattern: Int64(-40)))
        let aliasFstat = dispatcher.dispatch(number: 5, arguments: [aliasFD, 0x1100, 0, 0, 0, 0])!
        guard case .returned(let aliasFstatValue) = aliasFstat else { preconditionFailure() }
        precondition(aliasFstatValue == 0)
        precondition(statMode(0x1100) & 0o170000 == 0o100000)
        precondition(statSize(0x1100) == UInt64(sampleData.count))

        writeStatPath("/sample.txt")
        let statxSample = dispatcher.dispatch(
            number: 332, arguments: [atFDCWD, statPathAddress, 0, 0x7FF, 0x1400, 0]
        )!
        guard case .returned(let statxSampleValue) = statxSample else { preconditionFailure() }
        precondition(statxSampleValue == 0)
        precondition(statxMask(0x1400) == 0x7FF)
        precondition(statxMode(0x1400) & 0o170000 == 0o100000)
        precondition(statxSize(0x1400) == UInt64(sampleData.count))

        writeStatPath("/alias.txt")
        let statxNoFollow = dispatcher.dispatch(
            number: 332, arguments: [atFDCWD, statPathAddress, 0x100, 0x7FF, 0x1500, 0]
        )!
        guard case .returned(let statxNoFollowValue) = statxNoFollow else { preconditionFailure() }
        precondition(statxNoFollowValue == 0)
        precondition(statxMode(0x1500) & 0o170000 == 0o120000)

        writeStatPath("")
        let statxEmptyPath = dispatcher.dispatch(
            number: 332, arguments: [aliasFD, statPathAddress, 0x1000, 0x7FF, 0x1600, 0]
        )!
        guard case .returned(let statxEmptyPathValue) = statxEmptyPath else { preconditionFailure() }
        precondition(statxEmptyPathValue == 0)
        precondition(statxMode(0x1600) & 0o170000 == 0o100000)
        precondition(statxSize(0x1600) == UInt64(sampleData.count))

        let statxStandardOutput = dispatcher.dispatch(
            number: 332, arguments: [1, statPathAddress, 0x1000, 0x7FF, 0x1700, 0]
        )!
        guard case .returned(let statxStandardOutputValue) = statxStandardOutput else { preconditionFailure() }
        precondition(statxStandardOutputValue == 0)
        precondition(statxMode(0x1700) & 0o170000 == 0o020000)

        let statxInvalidSyncFlags = dispatcher.dispatch(
            number: 332, arguments: [atFDCWD, statPathAddress, 0x6000, 0x7FF, 0x1400, 0]
        )!
        guard case .returned(let statxInvalidSyncFlagsValue) = statxInvalidSyncFlags else { preconditionFailure() }
        precondition(statxInvalidSyncFlagsValue == UInt64(bitPattern: Int64(-22)))
        writeStatPath("/sample.txt")
        let statxInvalidOutput = dispatcher.dispatch(
            number: 332, arguments: [atFDCWD, statPathAddress, 0, 0x7FF, memory.size - 128, 0]
        )!
        guard case .returned(let statxInvalidOutputValue) = statxInvalidOutput else { preconditionFailure() }
        precondition(statxInvalidOutputValue == UInt64(bitPattern: Int64(-14)))

        writeStatPath("/alias.txt")
        let followedAlias = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1200, 0, 0, 0]
        )!
        guard case .returned(let followedAliasValue) = followedAlias else { preconditionFailure() }
        precondition(followedAliasValue == 0)
        precondition(statMode(0x1200) & 0o170000 == 0o100000)
        precondition(statSize(0x1200) == UInt64(sampleData.count))

        let noFollowAlias = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1300, 0x100, 0, 0]
        )!
        guard case .returned(let noFollowAliasValue) = noFollowAlias else { preconditionFailure() }
        precondition(noFollowAliasValue == 0)
        precondition(statMode(0x1300) & 0o170000 == 0o120000)
        precondition(statSize(0x1300) == UInt64("/sample.txt".utf8.count))

        writeStatPath("/relative.txt")
        let followedRelativeAlias = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1C00, 0, 0, 0]
        )!
        guard case .returned(let followedRelativeAliasValue) = followedRelativeAlias else { preconditionFailure() }
        precondition(followedRelativeAliasValue == 0)
        precondition(statMode(0x1C00) & 0o170000 == 0o100000)
        precondition(statSize(0x1C00) == UInt64(sampleData.count))

        writeStatPath("/subdir")
        let openSubdirectory = dispatcher.dispatch(
            number: 257, arguments: [atFDCWD, statPathAddress, 0x10000, 0, 0, 0]
        )!
        guard case .returned(let directoryFD) = openSubdirectory else { preconditionFailure() }
        precondition(directoryFD >= 3 && directoryFD != aliasFD)
        writeStatPath("nested.txt")
        let relativeStat = dispatcher.dispatch(
            number: 262, arguments: [directoryFD, statPathAddress, 0x1400, 0, 0, 0]
        )!
        guard case .returned(let relativeStatValue) = relativeStat else { preconditionFailure() }
        precondition(relativeStatValue == 0)
        precondition(statMode(0x1400) & 0o170000 == 0o100000)
        precondition(statSize(0x1400) == UInt64("nested-fixture".utf8.count))

        writeStatPath("")
        let emptyPathFstatat = dispatcher.dispatch(
            number: 262, arguments: [aliasFD, statPathAddress, 0x1500, 0x1000, 0, 0]
        )!
        guard case .returned(let emptyPathValue) = emptyPathFstatat else { preconditionFailure() }
        precondition(emptyPathValue == 0)
        precondition(statSize(0x1500) == UInt64(sampleData.count))
        let emptyPathCWD = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1600, 0x1000, 0, 0]
        )!
        guard case .returned(let emptyPathCWDValue) = emptyPathCWD else { preconditionFailure() }
        precondition(emptyPathCWDValue == 0)
        precondition(statMode(0x1600) & 0o170000 == 0o040000)

        // fcntl must also work for the three standard guest descriptors.
        let stdinGetFD = dispatcher.dispatch(number: 72, arguments: [0, 1, 0, 0, 0, 0])!
        guard case .returned(let stdinGetFDValue) = stdinGetFD else { preconditionFailure() }
        precondition(stdinGetFDValue == 0)
        let stdoutGetFL = dispatcher.dispatch(number: 72, arguments: [1, 3, 0, 0, 0, 0])!
        guard case .returned(let stdoutGetFLValue) = stdoutGetFL else { preconditionFailure() }
        precondition(stdoutGetFLValue == 1)
        let stdoutSetFD = dispatcher.dispatch(number: 72, arguments: [1, 2, 1, 0, 0, 0])!
        guard case .returned(let stdoutSetFDValue) = stdoutSetFD else { preconditionFailure() }
        precondition(stdoutSetFDValue == 0)
        let stdoutGetFD = dispatcher.dispatch(number: 72, arguments: [1, 1, 0, 0, 0, 0])!
        guard case .returned(let stdoutGetFDValue) = stdoutGetFD else { preconditionFailure() }
        precondition(stdoutGetFDValue == 1)
        let stdinSetFL = dispatcher.dispatch(number: 72, arguments: [0, 4, 0x800, 0, 0, 0])!
        guard case .returned(let stdinSetFLValue) = stdinSetFL else { preconditionFailure() }
        precondition(stdinSetFLValue == 0)
        let stdinGetFL = dispatcher.dispatch(number: 72, arguments: [0, 3, 0, 0, 0, 0])!
        guard case .returned(let stdinGetFLValue) = stdinGetFL else { preconditionFailure() }
        precondition(stdinGetFLValue == 0x800)
        let nonblockingStdinRead = dispatcher.dispatch(number: 0, arguments: [0, 0x3F3000, 1, 0, 0, 0])!
        guard case .returned(let nonblockingStdinReadValue) = nonblockingStdinRead else { preconditionFailure() }
        precondition(nonblockingStdinReadValue == UInt64(bitPattern: Int64(-11)))
        let stdinClearFL = dispatcher.dispatch(number: 72, arguments: [0, 4, 0, 0, 0, 0])!
        guard case .returned(let stdinClearFLValue) = stdinClearFL else { preconditionFailure() }
        precondition(stdinClearFLValue == 0)
        let invalidStandardFcntl = dispatcher.dispatch(number: 72, arguments: [1, 999, 0, 0, 0, 0])!
        guard case .returned(let invalidStandardFcntlValue) = invalidStandardFcntl else { preconditionFailure() }
        precondition(invalidStandardFcntlValue == UInt64(bitPattern: Int64(-22)))

        let standardFstat = dispatcher.dispatch(number: 5, arguments: [1, 0x1700, 0, 0, 0, 0])!
        guard case .returned(let standardFstatValue) = standardFstat else { preconditionFailure() }
        precondition(standardFstatValue == 0)
        precondition(statMode(0x1700) & 0o170000 == 0o020000)
        let standardEmptyPath = dispatcher.dispatch(
            number: 262, arguments: [1, statPathAddress, 0x1800, 0x1000, 0, 0]
        )!
        guard case .returned(let standardEmptyPathValue) = standardEmptyPath else { preconditionFailure() }
        precondition(standardEmptyPathValue == 0)
        precondition(statMode(0x1800) & 0o170000 == 0o020000)

        writeStatPath("/subdir/../sample.txt")
        let parentTraversalWithinRoot = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1900, 0, 0, 0]
        )!
        guard case .returned(let parentTraversalValue) = parentTraversalWithinRoot else { preconditionFailure() }
        precondition(parentTraversalValue == 0)
        precondition(statSize(0x1900) == UInt64(sampleData.count))

        writeStatPath("/../../sample.txt")
        let parentTraversalAtRoot = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1D00, 0, 0, 0]
        )!
        guard case .returned(let parentTraversalAtRootValue) = parentTraversalAtRoot else { preconditionFailure() }
        // The sandbox rejects attempts to traverse above the guest root.
        precondition(parentTraversalAtRootValue == UInt64(bitPattern: Int64(-13)))

        writeStatPath("/sample.txt/")
        let trailingSlashOnFile = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1D00, 0, 0, 0]
        )!
        guard case .returned(let trailingSlashValue) = trailingSlashOnFile else { preconditionFailure() }
        precondition(trailingSlashValue == UInt64(bitPattern: Int64(-20)))

        writeStatPath("/escape")
        let escapingSymlink = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1A00, 0, 0, 0]
        )!
        guard case .returned(let escapingSymlinkValue) = escapingSymlink else { preconditionFailure() }
        // Symlink targets outside the guest root are rejected as ELOOP.
        precondition(escapingSymlinkValue == UInt64(bitPattern: Int64(-40)))
        let noFollowEscape = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1A00, 0x100, 0, 0]
        )!
        guard case .returned(let noFollowEscapeValue) = noFollowEscape else { preconditionFailure() }
        precondition(noFollowEscapeValue == 0)
        precondition(statMode(0x1A00) & 0o170000 == 0o120000)

        writeStatPath("/loop-a")
        let loopingSymlink = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1B00, 0, 0, 0]
        )!
        guard case .returned(let loopingSymlinkValue) = loopingSymlink else { preconditionFailure() }
        precondition(loopingSymlinkValue == UInt64(bitPattern: Int64(-40)))

        writeStatPath("/../../outside")
        let rootEscape = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1B00, 0, 0, 0]
        )!
        guard case .returned(let rootEscapeValue) = rootEscape else {
            preconditionFailure("Sandbox-root traversal should return a syscall errno, got \(String(describing: rootEscape))")
        }
        // Guest paths cannot traverse above the sandbox root.
        precondition(
            rootEscapeValue == UInt64(bitPattern: Int64(-13)),
            "Sandbox-root traversal should return -EACCES (-13), got \(Int64(bitPattern: rootEscapeValue))"
        )

        writeStatPath("")
        let emptyPathWithoutFlag = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1B00, 0, 0, 0]
        )!
        guard case .returned(let emptyPathWithoutFlagValue) = emptyPathWithoutFlag else { preconditionFailure() }
        precondition(emptyPathWithoutFlagValue == UInt64(bitPattern: Int64(-2)))

        writeStatPath("sample.txt")
        let invalidDirectoryFD = dispatcher.dispatch(
            number: 262, arguments: [99, statPathAddress, 0x1B00, 0, 0, 0]
        )!
        guard case .returned(let invalidDirectoryFDValue) = invalidDirectoryFD else { preconditionFailure() }
        precondition(invalidDirectoryFDValue == UInt64(bitPattern: Int64(-9)))
        let invalidFlags = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, 0x1B00, 0x40000000, 0, 0]
        )!
        guard case .returned(let invalidFlagsValue) = invalidFlags else { preconditionFailure() }
        precondition(invalidFlagsValue == UInt64(bitPattern: Int64(-22)))
        let invalidPathPointer = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, UInt64.max, 0x1B00, 0, 0, 0]
        )!
        guard case .returned(let invalidPathPointerValue) = invalidPathPointer else { preconditionFailure() }
        precondition(invalidPathPointerValue == UInt64(bitPattern: Int64(-14)))
        let invalidOutputPointer = dispatcher.dispatch(
            number: 262, arguments: [atFDCWD, statPathAddress, UInt64.max, 0, 0, 0]
        )!
        guard case .returned(let invalidOutputPointerValue) = invalidOutputPointer else { preconditionFailure() }
        precondition(invalidOutputPointerValue == UInt64(bitPattern: Int64(-14)))
        let invalidFstatFD = dispatcher.dispatch(number: 5, arguments: [99, 0x1B00, 0, 0, 0, 0])!
        guard case .returned(let invalidFstatFDValue) = invalidFstatFD else { preconditionFailure() }
        precondition(invalidFstatFDValue == UInt64(bitPattern: Int64(-9)))
        let invalidFstatOutput = dispatcher.dispatch(number: 5, arguments: [aliasFD, UInt64.max, 0, 0, 0, 0])!
        guard case .returned(let invalidFstatOutputValue) = invalidFstatOutput else { preconditionFailure() }
        precondition(invalidFstatOutputValue == UInt64(bitPattern: Int64(-14)))


        // stat/lstat, readlinkat and root-credential access checks.
        let sampleURL = statRoot.appendingPathComponent("sample.txt")
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: sampleURL.path)
        let executableURL = statRoot.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\n".utf8).write(to: executableURL)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: executableURL.path)

        writeStatPath("/alias.txt")
        let statAlias = dispatcher.dispatch(number: 4, arguments: [statPathAddress, 0x1C00, 0, 0, 0, 0])!
        guard case .returned(let statAliasValue) = statAlias else { preconditionFailure() }
        precondition(statAliasValue == 0)
        precondition(statMode(0x1C00) & 0o170000 == 0o100000)
        precondition(statSize(0x1C00) == UInt64(sampleData.count))
        let lstatAlias = dispatcher.dispatch(number: 6, arguments: [statPathAddress, 0x1D00, 0, 0, 0, 0])!
        guard case .returned(let lstatAliasValue) = lstatAlias else { preconditionFailure() }
        precondition(lstatAliasValue == 0)
        precondition(statMode(0x1D00) & 0o170000 == 0o120000)

        let readlinkAlias = dispatcher.dispatch(
            number: 267, arguments: [atFDCWD, statPathAddress, 0x1A00, 64, 0, 0]
        )!
        guard case .returned(let readlinkAliasValue) = readlinkAlias else { preconditionFailure() }
        precondition(readlinkAliasValue == UInt64("/sample.txt".utf8.count))
        precondition(memory.read(offset: 0x1A00, length: Int(readlinkAliasValue)) == Data("/sample.txt".utf8))
        writeStatPath("/relative.txt")
        let readlinkRelative = dispatcher.dispatch(
            number: 267, arguments: [atFDCWD, statPathAddress, 0x1B00, 64, 0, 0]
        )!
        guard case .returned(let readlinkRelativeValue) = readlinkRelative else { preconditionFailure() }
        precondition(readlinkRelativeValue == UInt64("sample.txt".utf8.count))
        precondition(memory.read(offset: 0x1B00, length: Int(readlinkRelativeValue)) == Data("sample.txt".utf8))
        writeStatPath("/sample.txt")
        let readlinkRegular = dispatcher.dispatch(
            number: 267, arguments: [atFDCWD, statPathAddress, 0x1A00, 64, 0, 0]
        )!
        guard case .returned(let readlinkRegularValue) = readlinkRegular else { preconditionFailure() }
        precondition(readlinkRegularValue == UInt64(bitPattern: Int64(-22)))
        writeStatPath("/alias.txt")
        let readlinkShort = dispatcher.dispatch(
            number: 267, arguments: [atFDCWD, statPathAddress, 0x1A00, 4, 0, 0]
        )!
        guard case .returned(let readlinkShortValue) = readlinkShort else { preconditionFailure() }
        precondition(readlinkShortValue == 4)
        precondition(memory.read(offset: 0x1A00, length: 4) == Data("/sam".utf8))
        let readlinkInvalidBuffer = dispatcher.dispatch(
            number: 267, arguments: [atFDCWD, statPathAddress, UInt64.max, 64, 0, 0]
        )!
        guard case .returned(let readlinkInvalidBufferValue) = readlinkInvalidBuffer else { preconditionFailure() }
        precondition(readlinkInvalidBufferValue == UInt64(bitPattern: Int64(-14)))

        writeStatPath("/sample.txt")
        let accessExists = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 0, 0, 0, 0, 0])!
        guard case .returned(let accessExistsValue) = accessExists else { preconditionFailure() }
        precondition(accessExistsValue == 0)
        let accessRead = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 4, 0, 0, 0, 0])!
        guard case .returned(let accessReadValue) = accessRead else { preconditionFailure() }
        precondition(accessReadValue == 0)
        let accessWrite = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 2, 0, 0, 0, 0])!
        guard case .returned(let accessWriteValue) = accessWrite else { preconditionFailure() }
        precondition(accessWriteValue == 0)
        let accessExecuteDenied = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 1, 0, 0, 0, 0])!
        guard case .returned(let accessExecuteDeniedValue) = accessExecuteDenied else { preconditionFailure() }
        precondition(accessExecuteDeniedValue == UInt64(bitPattern: Int64(-13)))
        writeStatPath("/run.sh")
        let accessExecuteAllowed = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 1, 0, 0, 0, 0])!
        guard case .returned(let accessExecuteAllowedValue) = accessExecuteAllowed else { preconditionFailure() }
        precondition(accessExecuteAllowedValue == 0)
        let accessInvalidMode = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 8, 0, 0, 0, 0])!
        guard case .returned(let accessInvalidModeValue) = accessInvalidMode else { preconditionFailure() }
        precondition(accessInvalidModeValue == UInt64(bitPattern: Int64(-22)))
        writeStatPath("/missing")
        let accessMissing = dispatcher.dispatch(number: 21, arguments: [statPathAddress, 0, 0, 0, 0, 0])!
        guard case .returned(let accessMissingValue) = accessMissing else { preconditionFailure() }
        precondition(accessMissingValue == UInt64(bitPattern: Int64(-2)))

        writeStatPath("/alias.txt")
        let faccessNoFollow = dispatcher.dispatch(
            number: 269, arguments: [atFDCWD, statPathAddress, 1, 0x100, 0, 0]
        )!
        guard case .returned(let faccessNoFollowValue) = faccessNoFollow else { preconditionFailure() }
        precondition(faccessNoFollowValue == 0)
        let faccessEffective = dispatcher.dispatch(
            number: 269, arguments: [atFDCWD, statPathAddress, 4, 0x200, 0, 0]
        )!
        guard case .returned(let faccessEffectiveValue) = faccessEffective else { preconditionFailure() }
        precondition(faccessEffectiveValue == 0)
        writeStatPath("")
        let faccessEmptyPath = dispatcher.dispatch(
            number: 269, arguments: [aliasFD, statPathAddress, 0, 0x1000, 0, 0]
        )!
        guard case .returned(let faccessEmptyPathValue) = faccessEmptyPath else { preconditionFailure() }
        precondition(faccessEmptyPathValue == 0)
        writeStatPath("nested.txt")
        let faccessRelative = dispatcher.dispatch(
            number: 269, arguments: [directoryFD, statPathAddress, 0, 0, 0, 0]
        )!
        guard case .returned(let faccessRelativeValue) = faccessRelative else { preconditionFailure() }
        precondition(faccessRelativeValue == 0)
        let faccessInvalidFlags = dispatcher.dispatch(
            number: 269, arguments: [atFDCWD, statPathAddress, 0, 0x40000000, 0, 0]
        )!
        guard case .returned(let faccessInvalidFlagsValue) = faccessInvalidFlags else { preconditionFailure() }
        precondition(faccessInvalidFlagsValue == UInt64(bitPattern: Int64(-22)))
        let faccessInvalidMode = dispatcher.dispatch(
            number: 269, arguments: [atFDCWD, statPathAddress, 8, 0, 0, 0]
        )!
        guard case .returned(let faccessInvalidModeValue) = faccessInvalidMode else { preconditionFailure() }
        precondition(faccessInvalidModeValue == UInt64(bitPattern: Int64(-22)))

        // Linux getdents64: bounded directory records, correct d_type/d_off,
        // rewind support, descriptor-error precedence and transactional EFAULT.
        let invalidGetdentsDirectoryFD = dispatcher.dispatch(
            number: 217, arguments: [999, 0x3F3000, 4096, 0, 0, 0]
        )!
        guard case .returned(let invalidGetdentsDirectoryFDValue) = invalidGetdentsDirectoryFD else { preconditionFailure() }
        precondition(invalidGetdentsDirectoryFDValue == UInt64(bitPattern: Int64(-9)))

        let regularFileGetdents = dispatcher.dispatch(
            number: 217, arguments: [aliasFD, 0x3F3000, 4096, 0, 0, 0]
        )!
        guard case .returned(let regularFileGetdentsValue) = regularFileGetdents else { preconditionFailure() }
        precondition(regularFileGetdentsValue == UInt64(bitPattern: Int64(-20)))

        let tooSmallGetdents = dispatcher.dispatch(
            number: 217, arguments: [directoryFD, 0x3F3000, 23, 0, 0, 0]
        )!
        guard case .returned(let tooSmallGetdentsValue) = tooSmallGetdents else { preconditionFailure() }
        precondition(tooSmallGetdentsValue == UInt64(bitPattern: Int64(-22)))

        let faultGetdents = dispatcher.dispatch(
            number: 217, arguments: [directoryFD, UInt64.max, 4096, 0, 0, 0]
        )!
        guard case .returned(let faultGetdentsValue) = faultGetdents else { preconditionFailure() }
        precondition(faultGetdentsValue == UInt64(bitPattern: Int64(-14)))

        let directoryRead = dispatcher.dispatch(
            number: 217, arguments: [directoryFD, 0x3F3000, 4096, 0, 0, 0]
        )!
        guard case .returned(let directoryReadValue) = directoryRead else { preconditionFailure() }
        precondition(directoryReadValue > 0)
        let directoryBytes = [UInt8](memory.read(offset: 0x3F3000, length: Int(directoryReadValue))!)
        var directoryCursor = 0
        var directoryNames: [String] = []
        var directoryTypes: [UInt8] = []
        while directoryCursor < directoryBytes.count {
            precondition(directoryCursor + 19 <= directoryBytes.count)
            let recordLength = Int(directoryBytes[directoryCursor + 16])
                | (Int(directoryBytes[directoryCursor + 17]) << 8)
            precondition(recordLength >= 24 && recordLength % 8 == 0)
            precondition(directoryCursor + recordLength <= directoryBytes.count)
            let nameStart = directoryCursor + 19
            let recordEnd = directoryCursor + recordLength
            let nameEnd = (nameStart..<recordEnd).first { directoryBytes[$0] == 0 } ?? recordEnd
            directoryNames.append(String(decoding: directoryBytes[nameStart..<nameEnd], as: UTF8.self))
            directoryTypes.append(directoryBytes[directoryCursor + 18])
            let nextOffset = (0..<8).reduce(UInt64(0)) {
                $0 | (UInt64(directoryBytes[directoryCursor + 8 + $1]) << ($1 * 8))
            }
            precondition(nextOffset == UInt64(directoryNames.count))
            directoryCursor += recordLength
        }
        precondition(directoryNames == [".", "..", "nested.txt"])
        precondition(directoryTypes == [4, 4, 8])

        let exhaustedGetdents = dispatcher.dispatch(
            number: 217, arguments: [directoryFD, 0x3F3000, 4096, 0, 0, 0]
        )!
        guard case .returned(let exhaustedGetdentsValue) = exhaustedGetdents else { preconditionFailure() }
        precondition(exhaustedGetdentsValue == 0)

        let rewindDirectory = dispatcher.dispatch(
            number: 8, arguments: [directoryFD, 0, 0, 0, 0, 0]
        )!
        guard case .returned(let rewindDirectoryValue) = rewindDirectory else { preconditionFailure() }
        precondition(rewindDirectoryValue == 0)
        let rereadDirectory = dispatcher.dispatch(
            number: 217, arguments: [directoryFD, 0x3F3000, 4096, 0, 0, 0]
        )!
        guard case .returned(let rereadDirectoryValue) = rereadDirectory else { preconditionFailure() }
        precondition(rereadDirectoryValue == directoryReadValue)

        print("Linux getdents64 directory enumeration, rewind and EFAULT rollback tests passed")

        let closeAliasFD = dispatcher.dispatch(number: 3, arguments: [aliasFD, 0, 0, 0, 0, 0])!
        guard case .returned(let closeAliasValue) = closeAliasFD else { preconditionFailure() }
        precondition(closeAliasValue == 0)
        let closeDirectoryFD = dispatcher.dispatch(number: 3, arguments: [directoryFD, 0, 0, 0, 0, 0])!
        guard case .returned(let closeDirectoryValue) = closeDirectoryFD else { preconditionFailure() }
        precondition(closeDirectoryValue == 0)


        // Signal metadata is sufficient for single-thread libc startup; delivery is not implemented.
        func signalResult(_ number: UInt64, _ arguments: [UInt64]) -> UInt64 {
            guard case .returned(let value) = dispatcher.dispatch(number: number, arguments: arguments)! else {
                preconditionFailure("signal metadata syscall unexpectedly changed guest process state")
            }
            return value
        }

        let actionAddress: UInt64 = 0x1400
        let oldActionAddress: UInt64 = 0x1440
        let queriedActionAddress: UInt64 = 0x1480
        let requestedActionMask = (UInt64(1) << 1) | (UInt64(1) << 8) | (UInt64(1) << 18)
        precondition(memory.writeUInt64(0x1234_5678, offset: actionAddress))
        precondition(memory.writeUInt64(0x0400_0000, offset: actionAddress + 8))
        precondition(memory.writeUInt64(0x8765_4321, offset: actionAddress + 16))
        precondition(memory.writeUInt64(requestedActionMask, offset: actionAddress + 24))
        precondition(signalResult(13, [2, actionAddress, oldActionAddress, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: oldActionAddress) == 0)
        precondition(memory.readUInt64(offset: oldActionAddress + 8) == 0)
        precondition(memory.readUInt64(offset: oldActionAddress + 16) == 0)
        precondition(memory.readUInt64(offset: oldActionAddress + 24) == 0)
        precondition(signalResult(13, [2, 0, queriedActionAddress, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: queriedActionAddress) == 0x1234_5678)
        precondition(memory.readUInt64(offset: queriedActionAddress + 8) == 0x0400_0000)
        precondition(memory.readUInt64(offset: queriedActionAddress + 16) == 0x8765_4321)
        precondition(memory.readUInt64(offset: queriedActionAddress + 24) == (UInt64(1) << 1))
        precondition(signalResult(13, [0, 0, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(13, [9, 0, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(13, [19, 0, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(13, [65, 0, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(13, [2, 0, 0, 16, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(13, [3, memory.size - 16, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(13, [3, actionAddress, memory.size - 16, 8, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(13, [3, 0, queriedActionAddress, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: queriedActionAddress) == 0)

        let requestedSignalMask = (UInt64(1) << 1) | (UInt64(1) << 4)
            | (UInt64(1) << 8) | (UInt64(1) << 18)
        precondition(memory.writeUInt64(requestedSignalMask, offset: 0x1500))
        precondition(signalResult(14, [0, 0x1500, 0x1508, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1508) == 0)
        let filteredSignalMask = (UInt64(1) << 1) | (UInt64(1) << 4)
        precondition(signalResult(14, [99, 0, 0x1510, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1510) == filteredSignalMask)
        precondition(signalResult(127, [0x1520, 8, 0, 0, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1520) == 0)

        precondition(memory.writeUInt64(UInt64(1) << 1, offset: 0x1500))
        precondition(signalResult(14, [1, 0x1500, 0x1528, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1528) == filteredSignalMask)
        precondition(signalResult(14, [99, 0, 0x1530, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1530) == (UInt64(1) << 4))

        precondition(memory.writeUInt64(requestedSignalMask, offset: 0x1500))
        precondition(signalResult(14, [2, 0x1500, 0x1538, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1538) == (UInt64(1) << 4))
        precondition(signalResult(14, [99, 0, 0x1540, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1540) == filteredSignalMask)
        precondition(signalResult(14, [3, 0x1500, 0x1548, 8, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(14, [2, 0x1500, 0x1548, 16, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(signalResult(14, [2, memory.size - 4, 0, 8, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(14, [2, 0x1500, memory.size - 4, 8, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(14, [99, 0, 0x1550, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1550) == filteredSignalMask)
        precondition(signalResult(127, [memory.size - 4, 8, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(127, [0x1520, 16, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        print("Linux rt_sigaction registration, query and unmaskable-signal normalization tests passed")
        print("Linux rt_sigprocmask block/unblock/setmask, rt_sigpending and error-path tests passed")

        // x86-64 sigaltstack uses stack_t { ss_sp, ss_flags, padding, ss_size }.
        func writeSignalStack(_ address: UInt64, base: UInt64, flags: UInt32, size: UInt64) {
            precondition(memory.writeUInt64(base, offset: address))
            precondition(memory.writeUInt64(UInt64(flags), offset: address + 8))
            precondition(memory.writeUInt64(size, offset: address + 16))
        }
        func assertSignalStack(_ address: UInt64, base: UInt64, flags: UInt32, size: UInt64) {
            precondition(memory.readUInt64(offset: address) == base)
            precondition(memory.readUInt64(offset: address + 8) == UInt64(flags))
            precondition(memory.readUInt64(offset: address + 16) == size)
        }

        writeSignalStack(0x1600, base: 0x9000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, 0x1640, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1640, base: 0, flags: 2, size: 0)
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0x9000, flags: 0, size: 4096)

        // Linux accepts SS_ONSTACK as an input no-op and reports it only for an active stack.
        writeSignalStack(0x1600, base: 0xA000, flags: 1, size: 4096)
        precondition(signalResult(131, [0x1600, 0x16C0, 0, 0, 0, 0]) == 0)
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0xA000, flags: 0, size: 4096)

        // SS_AUTODISARM temporarily disables the stack during a handler and restores it on return.
        writeSignalStack(0x1600, base: 0xB000, flags: 0x8000_0000, size: 4096)
        precondition(signalResult(131, [0x1600, 0x16C0, 0, 0, 0, 0]) == 0)
        dispatcher.beginAlternateSignalStackDelivery()
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0, flags: 2, size: 0)
        writeSignalStack(0x1600, base: 0xC000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, 0x16C0, 0, 0, 0, 0]) == 0)
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0xC000, flags: 0, size: 4096)
        dispatcher.endAlternateSignalStackDelivery()
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0xB000, flags: 0x8000_0000, size: 4096)

        // Normal active stacks cannot be replaced. Disabling ignores the other stack_t fields.
        writeSignalStack(0x1600, base: 0xD000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, 0x16C0, 0, 0, 0, 0]) == 0)
        dispatcher.beginAlternateSignalStackDelivery()
        precondition(signalResult(131, [0x1600, 0x1680, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-1)))
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0xD000, flags: 1, size: 4096)
        dispatcher.endAlternateSignalStackDelivery()
        writeSignalStack(0x1600, base: UInt64.max, flags: 6, size: 1)
        precondition(signalResult(131, [0x1600, 0x16C0, 0, 0, 0, 0]) == 0)
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0, flags: 2, size: 0)

        writeSignalStack(0x1600, base: 0xE000, flags: 4, size: 4096)
        precondition(signalResult(131, [0x1600, 0, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        writeSignalStack(0x1600, base: 0xE000, flags: 0, size: 2047)
        precondition(signalResult(131, [0x1600, 0, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-12)))
        precondition(signalResult(131, [memory.size - 8, 0, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        writeSignalStack(0x1600, base: 0xF000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, memory.size - 8, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-14)))
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0, flags: 2, size: 0)
        print("Linux sigaltstack set/query, SS_ONSTACK, SS_AUTODISARM, active-stack and error-path tests passed")

        // A process reset must discard active alternate-stack state and allow a new stack.
        writeSignalStack(0x1600, base: 0xA000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, 0, 0, 0, 0, 0]) == 0)
        dispatcher.beginAlternateSignalStackDelivery()
        dispatcher.reset()
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0, flags: 2, size: 0)
        writeSignalStack(0x1600, base: 0xB000, flags: 0, size: 4096)
        precondition(signalResult(131, [0x1600, 0, 0, 0, 0, 0]) == 0)
        precondition(signalResult(131, [0, 0x1680, 0, 0, 0, 0]) == 0)
        assertSignalStack(0x1680, base: 0xB000, flags: 0, size: 4096)
        precondition(signalResult(13, [2, 0, 0x1560, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1560) == 0)
        precondition(signalResult(14, [99, 0, 0x1568, 8, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1568) == 0)
        precondition(signalResult(127, [0x1570, 8, 0, 0, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x1570) == 0)

        func returned(_ number: UInt64, _ arguments: [UInt64]) -> UInt64 {
            guard case .returned(let value) = dispatcher.dispatch(number: number, arguments: arguments)! else {
                preconditionFailure("Linux process metadata syscall unexpectedly changed process state")
            }
            return value
        }
        precondition(returned(24, [0, 0, 0, 0, 0, 0]) == 0) // sched_yield
        let childTIDAddress: UInt64 = 0x1580
        precondition(memory.writeUInt32(1, offset: childTIDAddress))
        precondition(returned(218, [childTIDAddress, 0, 0, 0, 0, 0]) == 1)
        let robustHead: UInt64 = 0x15A0
        precondition(memory.writeUInt64(robustHead + 8, offset: robustHead))
        precondition(memory.writeUInt64(0, offset: robustHead + 8))
        precondition(memory.writeUInt64(0, offset: robustHead + 16))
        precondition(returned(273, [robustHead, 24, 0, 0, 0, 0]) == 0)
        precondition(returned(274, [0, 0x15D0, 0x15D8, 0, 0, 0]) == 0)
        precondition(memory.readUInt64(offset: 0x15D0) == robustHead)
        precondition(memory.readUInt64(offset: 0x15D8) == 24)
        precondition(returned(274, [2, 0x15D0, 0x15D8, 0, 0, 0]) == UInt64(bitPattern: Int64(-3)))
        precondition(returned(273, [robustHead, 16, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-22)))

        precondition(returned(110, [0, 0, 0, 0, 0, 0]) == 0) // getppid
        precondition(returned(111, [0, 0, 0, 0, 0, 0]) == 1) // getpgrp
        precondition(returned(115, [0, 0, 0, 0, 0, 0]) == 0) // getgroups(size: 0)
        precondition(returned(115, [4, memory.size - 1, 0, 0, 0, 0]) == 0)
        precondition(returned(115, [UInt64(bitPattern: Int64(-1)), 0, 0, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-22)))

        let identityAddresses: [UInt64] = [0x1620, 0x1624, 0x1628]
        for address in identityAddresses {
            precondition(memory.writeUInt32(0xFFFF_FFFF, offset: address))
        }
        precondition(returned(118, [identityAddresses[0], identityAddresses[1], identityAddresses[2], 0, 0, 0]) == 0)
        precondition(returned(120, [identityAddresses[0], identityAddresses[1], identityAddresses[2], 0, 0, 0]) == 0)
        for address in identityAddresses {
            precondition(memory.readUInt32(offset: address) == 0)
        }
        precondition(returned(118, [0, identityAddresses[1], identityAddresses[2], 0, 0, 0]) == 0)
        precondition(returned(120, [identityAddresses[0], 0, identityAddresses[2], 0, 0, 0]) == 0)
        precondition(returned(118, [memory.size - 2, identityAddresses[1], identityAddresses[2], 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        precondition(returned(120, [identityAddresses[0], identityAddresses[1], memory.size - 2, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        precondition(returned(121, [0, 0, 0, 0, 0, 0]) == 1) // getpgid(0)
        precondition(returned(121, [1, 0, 0, 0, 0, 0]) == 1) // getpgid(1)
        precondition(returned(121, [2, 0, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-3)))
        precondition(returned(124, [0, 0, 0, 0, 0, 0]) == 1) // getsid(0)
        precondition(returned(124, [1, 0, 0, 0, 0, 0]) == 1) // getsid(1)
        precondition(returned(124, [2, 0, 0, 0, 0, 0]) == UInt64(bitPattern: Int64(-3)))
        print("Linux getppid/getpgrp/getgroups/getresuid/getresgid/getpgid/getsid identity and copyout error tests passed")

        // getcpu and sched affinity expose the same one-vCPU guest topology.
        let virtualCPUAddress: UInt64 = 0x15E0
        let virtualNodeAddress: UInt64 = 0x15E8
        precondition(memory.writeUInt32(0xA5A5_A5A5, offset: virtualCPUAddress))
        precondition(memory.writeUInt32(0x5A5A_5A5A, offset: virtualNodeAddress))
        precondition(returned(309, [virtualCPUAddress, virtualNodeAddress, 0, 0, 0, 0]) == 0)
        precondition(memory.readUInt32(offset: virtualCPUAddress) == 0)
        precondition(memory.readUInt32(offset: virtualNodeAddress) == 0)
        precondition(returned(309, [0, 0, 0, 0, 0, 0]) == 0)
        precondition(returned(309, [0, virtualNodeAddress, 0, 0, 0, 0]) == 0)
        precondition(returned(309, [virtualCPUAddress, 0, 0, 0, 0, 0]) == 0)
        precondition(memory.writeUInt32(0x1234_5678, offset: virtualCPUAddress))
        precondition(memory.writeUInt32(0x8765_4321, offset: virtualNodeAddress))
        let invalidVirtualAddress = memory.size - 2
        precondition(returned(309, [virtualCPUAddress, invalidVirtualAddress, 0, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        precondition(memory.readUInt32(offset: virtualCPUAddress) == 0x1234_5678)
        precondition(returned(309, [invalidVirtualAddress, virtualNodeAddress, 0, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        precondition(memory.readUInt32(offset: virtualNodeAddress) == 0x8765_4321)
        print("Linux getcpu single-vCPU topology, optional pointers and transactional EFAULT tests passed")

        let affinityAddress: UInt64 = 0x15F0
        precondition(memory.writeUInt64(0xFFFF_FFFF_FFFF_FFFF, offset: affinityAddress))
        precondition(memory.writeUInt64(0xA5A5_A5A5_A5A5_A5A5, offset: affinityAddress + 8))
        precondition(returned(203, [0, 8, affinityAddress, 0, 0, 0]) == 0)
        precondition(returned(203, [1, 8, affinityAddress, 0, 0, 0]) == 0)
        precondition(memory.writeUInt64(3, offset: affinityAddress))
        precondition(returned(203, [0, 8, affinityAddress, 0, 0, 0]) == 0)
        precondition(memory.writeUInt64(2, offset: affinityAddress))
        precondition(returned(203, [0, 8, affinityAddress, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-22)))
        precondition(returned(203, [2, 8, affinityAddress, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-3)))
        precondition(returned(203, [0, 4, affinityAddress, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-22)))
        precondition(returned(203, [0, 8, memory.size - 4, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        precondition(returned(204, [0, 16, affinityAddress, 0, 0, 0]) == 8)
        precondition(memory.readUInt64(offset: affinityAddress) == 1)
        precondition(memory.readUInt64(offset: affinityAddress + 8) == 0xA5A5_A5A5_A5A5_A5A5)
        precondition(memory.writeUInt64(0xA5A5_A5A5_A5A5_A5A5, offset: affinityAddress))
        precondition(returned(204, [0, 9, affinityAddress, 0, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(memory.readUInt64(offset: affinityAddress) == 0xA5A5_A5A5_A5A5_A5A5)
        precondition(memory.writeUInt64(0x5A5A_5A5A_5A5A_5A5A, offset: affinityAddress))
        precondition(returned(204, [0, 15, affinityAddress, 0, 0, 0]) == UInt64(bitPattern: Int64(-22)))
        precondition(memory.readUInt64(offset: affinityAddress) == 0x5A5A_5A5A_5A5A_5A5A)
        precondition(returned(204, [1, 8, affinityAddress, 0, 0, 0]) == 8)
        precondition(returned(204, [2, 8, affinityAddress, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-3)))
        precondition(returned(204, [0, 4, affinityAddress, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-22)))
        precondition(returned(204, [0, 8, memory.size - 4, 0, 0, 0])
                     == UInt64(bitPattern: Int64(-14)))
        print("Linux sched_setaffinity/getaffinity single-vCPU masks, PID, size and EFAULT tests passed")

        let robustNode: UInt64 = 0x1600
        precondition(memory.writeUInt64(8, offset: robustHead + 8))
        precondition(memory.writeUInt64(robustHead + 8, offset: robustNode))
        precondition(memory.writeUInt32(0x8000_0001, offset: robustNode + 8))
        precondition(memory.writeUInt64(robustNode, offset: robustHead))
        guard case .exited(let exitStatus) = dispatcher.dispatch(
            number: 60, arguments: [7, 0, 0, 0, 0, 0]
        )! else { preconditionFailure("Linux exit did not terminate the guest") }
        precondition(exitStatus == 7)
        precondition(memory.readUInt32(offset: childTIDAddress) == 0)
        precondition(memory.readUInt32(offset: robustNode + 8) == 0xC000_0000)
        print("Linux sched_yield, set_tid_address, robust-list registration/query and clear-child-tid exit tests passed")
        print("Linux x86-64 brk/mmap/munmap/mprotect/writev/time/random/uname/identity, fstat/newfstatat, symlink confinement, signal metadata and reset tests passed")
    }
}
