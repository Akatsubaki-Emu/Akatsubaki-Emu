import Foundation

#if os(Linux)
extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}
#endif

struct VMConfiguration {
    enum Architecture: String { case x86_64, arm64, riscv64 }
    enum Accelerator { case tcg }
    enum GPU { case virtioGPU }
    let id: UUID
    let name: String
    let architecture: Architecture
    let memoryMB: Int
    let cpuCount: Int
    let accelerator: Accelerator
    let gpu: GPU
    let displayWidth: Int
    let displayHeight: Int
    let displayFPS: Int
    let bootWindows: Bool
    let bootUEFI: Bool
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
    private(set) var readByteCalls = 0
    private(set) var readUInt16Calls = 0
    private(set) var readPrefixCalls = 0
    private(set) var readUInt32Calls = 0
    private(set) var readUInt64Calls = 0
    private(set) var mutationGeneration: UInt64 = 0
    private let pageSize: UInt64 = 4096
    private var permissionsEnabled = false
    private var pagePermissions: [UInt64: UInt8] = [:]

    private func markMutation() { mutationGeneration &+= 1 }

    init(size: UInt64) {
        self.size = size
        bytes = [UInt8](repeating: 0, count: Int(size))
    }

    // Mirrors GuestMemory.clear(): reset bytes without changing page permissions.
    func clear() {
        bytes = [UInt8](repeating: 0, count: Int(size))
        pagePermissions.removeAll(keepingCapacity: true)
        permissionsEnabled = false
        markMutation()
    }


    private func hasPermission(offset: UInt64, length: UInt64, required: UInt8) -> Bool {
        guard length > 0 else { return true }
        guard offset <= size, length <= size - offset else { return false }
        if !permissionsEnabled { return true }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        for page in first...last {
            guard let current = pagePermissions[page], current & required == required else { return false }
        }
        return true
    }

    func beginMapping() -> Bool {
        pagePermissions.removeAll(keepingCapacity: true)
        permissionsEnabled = true
        markMutation()
        return true
    }

    func map(offset: UInt64, length: UInt64, permissions: UInt8, merge: Bool = false) -> Bool {
        guard permissionsEnabled, permissions & ~UInt8(7) == 0,
              length > 0, offset <= size, length <= size - offset else { return false }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        for page in first...last {
            let old = pagePermissions[page] ?? 0
            pagePermissions[page] = merge ? old | permissions : permissions
        }
        markMutation()
        return true
    }

    func protect(offset: UInt64, length: UInt64, permissions: UInt8) -> Bool {
        guard permissionsEnabled, permissions & ~UInt8(7) == 0,
              offset % pageSize == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        for page in first...last where pagePermissions[page] == nil { return false }
        for page in first...last { pagePermissions[page] = permissions }
        markMutation()
        return true
    }

    func unmap(offset: UInt64, length: UInt64) -> Bool {
        guard permissionsEnabled, offset % pageSize == 0, length > 0,
              offset <= size, length <= size - offset else { return false }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        for page in first...last {
            pagePermissions.removeValue(forKey: page)
            let start = page * pageSize
            let end = min(size, start + pageSize)
            if start < end {
                bytes.replaceSubrange(Int(start)..<Int(end),
                                      with: repeatElement(0, count: Int(end - start)))
            }
        }
        markMutation()
        return true
    }

    func hasMappedPages(offset: UInt64, length: UInt64) -> Bool {
        guard length > 0, offset <= size, length <= size - offset else { return false }
        guard permissionsEnabled else { return true }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        return (first...last).allSatisfy { pagePermissions[$0] != nil }
    }

    @discardableResult
    func mapTransaction(offset: UInt64, length: UInt64, permissions: UInt8,
                        replaceExisting: Bool) -> GuestMemoryTransactionResult {
        guard permissionsEnabled, offset % pageSize == 0, length > 0,
              permissions & ~UInt8(0x7) == 0,
              offset <= size, length <= size - offset else { return .invalid }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        if !replaceExisting && (first...last).contains(where: { pagePermissions[$0] != nil }) {
            return .alreadyMapped
        }
        for page in first...last {
            let start = page * pageSize
            let end = start + min(pageSize, size - start)
            if start < end {
                bytes.replaceSubrange(Int(start)..<Int(end),
                                      with: repeatElement(0, count: Int(end - start)))
            }
        }
        return map(offset: offset, length: length, permissions: permissions, merge: false)
            ? .success : .allocationFailed
    }

    @discardableResult
    func resizeBreak(from oldBreak: UInt64, to newBreak: UInt64) -> GuestMemoryTransactionResult {
        guard oldBreak <= size, newBreak <= size else { return .invalid }
        let firstNewPage = oldBreak / pageSize + (oldBreak % pageSize == 0 ? 0 : 1)
        let lastNewPage = newBreak / pageSize + (newBreak % pageSize == 0 ? 0 : 1)
        if newBreak > oldBreak, lastNewPage > firstNewPage {
            return mapTransaction(offset: firstNewPage * pageSize,
                                  length: (lastNewPage - firstNewPage) * pageSize,
                                  permissions: 3, replaceExisting: false)
        }
        if newBreak < oldBreak {
            let firstRemovedPage = newBreak / pageSize + (newBreak % pageSize == 0 ? 0 : 1)
            let lastRemovedPage = oldBreak / pageSize + (oldBreak % pageSize == 0 ? 0 : 1)
            if lastRemovedPage > firstRemovedPage,
               !unmap(offset: firstRemovedPage * pageSize,
                      length: (lastRemovedPage - firstRemovedPage) * pageSize) {
                return .invalid
            }
        }
        return .success
    }

    func readByte(offset: UInt64) -> UInt8? {
        readByteCalls += 1
        guard offset < size, hasPermission(offset: offset, length: 1, required: 1) else { return nil }
        return bytes[Int(offset)]
    }

    func readExecuteByte(offset: UInt64) -> UInt8? {
        readByteCalls += 1
        guard offset < size, hasPermission(offset: offset, length: 1, required: 4) else { return nil }
        return bytes[Int(offset)]
    }

    func readUInt16(offset: UInt64) -> UInt16? {
        readUInt16Calls += 1
        guard offset <= size, size - offset >= 2,
              hasPermission(offset: offset, length: 2, required: 1) else { return nil }
        let index = Int(offset)
        return UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
    }

    func readUInt32(offset: UInt64) -> UInt32? {
        readUInt32Calls += 1
        guard offset <= size, size - offset >= 4,
              hasPermission(offset: offset, length: 4, required: 1) else { return nil }
        let index = Int(offset)
        return UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
    }

    func readExecuteUInt32(offset: UInt64) -> UInt32? {
        readUInt32Calls += 1
        guard offset <= size, size - offset >= 4,
              hasPermission(offset: offset, length: 4, required: 4) else { return nil }
        let index = Int(offset)
        return UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
    }

    func readUInt64(offset: UInt64) -> UInt64? {
        readUInt64Calls += 1
        guard offset <= size, size - offset >= 8,
              hasPermission(offset: offset, length: 8, required: 1) else { return nil }
        let index = Int(offset)
        var value: UInt64 = 0
        for shift in 0..<8 { value |= UInt64(bytes[index + shift]) << (shift * 8) }
        return value
    }

    func readExecuteUInt64(offset: UInt64) -> UInt64? {
        readUInt64Calls += 1
        guard offset <= size, size - offset >= 8,
              hasPermission(offset: offset, length: 8, required: 4) else { return nil }
        let index = Int(offset)
        var value: UInt64 = 0
        for shift in 0..<8 { value |= UInt64(bytes[index + shift]) << (shift * 8) }
        return value
    }

    func writeByte(_ value: UInt8, offset: UInt64) -> Bool {
        guard offset < size, hasPermission(offset: offset, length: 1, required: 2) else { return false }
        bytes[Int(offset)] = value
        markMutation()
        return true
    }

    func readPrefix(offset: UInt64, maximumLength: Int? = nil, into buffer: inout [UInt8]) -> Int? {
        readPrefixCalls += 1
        guard offset <= size else { return nil }
        let requestedLength = maximumLength ?? buffer.count
        guard requestedLength >= 0 else { return nil }
        let requested = min(buffer.count, requestedLength)
        let limit = Int(min(UInt64(requested), size - offset))
        var completed = 0
        while completed < limit {
            let address = offset + UInt64(completed)
            guard hasPermission(offset: address, length: 1, required: 4) else { break }
            let pageRemaining = Int(pageSize - address % pageSize)
            let amount = min(limit - completed, pageRemaining)
            let start = Int(address)
            for index in 0..<amount { buffer[completed + index] = bytes[start + index] }
            completed += amount
        }
        if completed == 0 && requested > 0 && offset < size {
            return nil
        }
        return completed
    }

    func writeUInt16(_ value: UInt16, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 2,
              hasPermission(offset: offset, length: 2, required: 2) else { return false }
        let index = Int(offset)
        bytes[index] = UInt8(truncatingIfNeeded: value)
        bytes[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
        markMutation()
        return true
    }

    func writeUInt32(_ value: UInt32, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 4,
              hasPermission(offset: offset, length: 4, required: 2) else { return false }
        let index = Int(offset)
        for shift in 0..<4 { bytes[index + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
        markMutation()
        return true
    }

    func zero(offset: UInt64, length: UInt64) -> Bool {
        guard offset <= size, length <= size - offset, length <= UInt64(Int.max),
              hasPermission(offset: offset, length: length, required: 2) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset + length),
                              with: repeatElement(0, count: Int(length)))
        markMutation()
        return true
    }

    func writeUInt64Pair(_ first: UInt64, _ second: UInt64, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 16,
              hasPermission(offset: offset, length: 16, required: 2) else { return false }
        let start = Int(offset)
        for index in 0..<8 {
            bytes[start + index] = UInt8(truncatingIfNeeded: first >> (index * 8))
            bytes[start + 8 + index] = UInt8(truncatingIfNeeded: second >> (index * 8))
        }
        markMutation()
        return true
    }

    func writeUInt64(_ value: UInt64, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 8,
              hasPermission(offset: offset, length: 8, required: 2) else { return false }
        let index = Int(offset)
        for shift in 0..<8 { bytes[index + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
        markMutation()
        return true
    }

    // This single-threaded test double mirrors exchange semantics; native C++ tests verify atomicity.
    func exchangeByte(_ value: UInt8, offset: UInt64) -> UInt8? {
        guard let previous = readByte(offset: offset),
              writeByte(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt16(_ value: UInt16, offset: UInt64) -> UInt16? {
        guard let previous = readUInt16(offset: offset),
              writeUInt16(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt32(_ value: UInt32, offset: UInt64) -> UInt32? {
        guard let previous = readUInt32(offset: offset),
              writeUInt32(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt64(_ value: UInt64, offset: UInt64) -> UInt64? {
        guard let previous = readUInt64(offset: offset),
              writeUInt64(value, offset: offset) else { return nil }
        return previous
    }

    func read(offset: UInt64, length: Int) -> Data? {
        guard length >= 0, offset <= size, UInt64(length) <= size - offset,
              hasPermission(offset: offset, length: UInt64(length), required: 1) else { return nil }
        return Data(bytes[Int(offset)..<Int(offset) + length])
    }

    func read(offset: UInt64, length: Int, into data: inout Data,
              destinationOffset: Int) -> Bool {
        guard length >= 0, destinationOffset >= 0,
              destinationOffset <= data.count,
              length <= data.count - destinationOffset,
              offset <= size, UInt64(length) <= size - offset,
              hasPermission(offset: offset, length: UInt64(length), required: 1) else { return false }
        if length == 0 { return true }
        return data.withUnsafeMutableBytes { destination -> Bool in
            guard let base = destination.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let target = base.advanced(by: destinationOffset)
            let sourceOffset = Int(offset)
            for index in 0..<length {
                target[index] = bytes[sourceOffset + index]
            }
            return true
        }
    }

    func write(_ data: Data, sourceRange: Range<Int>, offset: UInt64) -> Bool {
        guard sourceRange.lowerBound >= 0,
              sourceRange.lowerBound <= sourceRange.upperBound,
              sourceRange.upperBound <= data.count else { return false }
        return write(data.subdata(in: sourceRange), offset: offset)
    }

    func canWrite(offset: UInt64, length: Int) -> Bool {
        guard length >= 0, offset <= size,
              UInt64(length) <= size - offset else { return false }
        return hasPermission(offset: offset, length: UInt64(length), required: 0x2)
    }

    func write(_ data: Data, offset: UInt64) -> Bool {
        guard offset <= size, UInt64(data.count) <= size - offset,
              hasPermission(offset: offset, length: UInt64(data.count), required: 2) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
        markMutation()
        return true
    }
}

extension GuestMemory {
    static var pageSize: UInt64 { 4096 }
    var isAvailable: Bool { true }
}

final class HostDeviceBridge {
    static let shared = HostDeviceBridge()
    struct DeviceInfo {}
    func deviceInfo() -> DeviceInfo { DeviceInfo() }
    func readSharedFile(relativePath: String) throws -> Data { Data() }
    func writeSharedFile(_ data: Data, relativePath: String) throws {}
}

final class EmulationLog {
    static let shared = EmulationLog()
    private(set) var messages: [String] = []
    func write(_ message: String) { messages.append(message) }
}

func isteam_read_le32(_ data: UnsafePointer<UInt8>, _ length: Int, _ offset: Int,
                      _ output: UnsafeMutablePointer<UInt32>) -> Bool {
    guard offset >= 0, offset <= length, length - offset >= 4 else { return false }
    output.pointee = UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
        | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    return true
}

func isteam_read_le64(_ data: UnsafePointer<UInt8>, _ length: Int, _ offset: Int,
                      _ output: UnsafeMutablePointer<UInt64>) -> Bool {
    guard offset >= 0, offset <= length, length - offset >= 8 else { return false }
    var value: UInt64 = 0
    for shift in 0..<8 { value |= UInt64(data[offset + shift]) << (shift * 8) }
    output.pointee = value
    return true
}

private final class UnavailableAOTExecutorForNoJITTest: KenranButoAOTExecuting {
    private(set) var refreshCount = 0
    private(set) var executeCount = 0
    var isAvailable: Bool { false }

    func refreshAvailability() -> Bool {
        refreshCount += 1
        return false
    }

    func execute(guestCode: Data, registers: inout [UInt64], rip: UInt64,
                 rflags: UInt64, fsBase: UInt64, gsBase: UInt64,
                 memory: GuestMemory, maximumInstructions: Int) -> KenranButoAOTExecutionResult? {
        executeCount += 1
        return nil
    }

    func invalidateAll() {}
}

@main
struct StaticELFExecutionTests {
    static func put16(_ value: UInt16, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<2 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func put32(_ value: UInt32, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<4 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func put64(_ value: UInt64, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<8 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func makeELF() -> (Data, String) {
        let message = "hello from static ELF\n"
        let messageBytes = Array(message.utf8)
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0...3] = [0x7F, 0x45, 0x4C, 0x46]
        bytes[4] = 2
        bytes[5] = 1
        bytes[6] = 1
        put16(2, 16, &bytes)
        put16(62, 18, &bytes)
        put32(1, 20, &bytes)
        put64(0x400200, 24, &bytes)
        put64(64, 32, &bytes)
        put16(64, 52, &bytes)
        put16(56, 54, &bytes)
        put16(2, 56, &bytes)

        let load = 64
        put32(1, load, &bytes)
        put32(5, load + 4, &bytes)
        put64(0, load + 8, &bytes)
        put64(0x400000, load + 16, &bytes)
        put64(0, load + 24, &bytes)
        put64(4096, load + 32, &bytes)
        put64(4096, load + 40, &bytes)
        put64(4096, load + 48, &bytes)

        let phdr = load + 56
        put32(6, phdr, &bytes)
        put32(4, phdr + 4, &bytes)
        put64(64, phdr + 8, &bytes)
        put64(0x400040, phdr + 16, &bytes)
        put64(0, phdr + 24, &bytes)
        put64(112, phdr + 32, &bytes)
        put64(112, phdr + 40, &bytes)
        put64(8, phdr + 48, &bytes)

        let code: [UInt8] = [
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xBF, 0x01, 0x00, 0x00, 0x00,
            0x48, 0x8D, 0x35, 0xEF, 0x00, 0x00, 0x00,
            0xBA, UInt8(truncatingIfNeeded: messageBytes.count), 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0xB8, 0x3C, 0x00, 0x00, 0x00,
            0x31, 0xFF,
            0x0F, 0x05
        ]
        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x300..<(0x300 + messageBytes.count), with: messageBytes)
        return (Data(bytes), message)
    }

    static func makePIE(relocationType: UInt32 = 8, includeDependency: Bool = false,
                        loadAlignment: UInt64 = 4096,
                        textRelocations: Bool = false,
                        includeFinalizerArray: Bool = false) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0...3] = [0x7F, 0x45, 0x4C, 0x46]
        bytes[4] = 2
        bytes[5] = 1
        bytes[6] = 1
        put16(3, 16, &bytes)
        put16(62, 18, &bytes)
        put32(1, 20, &bytes)
        put64(0x200, 24, &bytes)
        put64(64, 32, &bytes)
        put16(64, 52, &bytes)
        put16(56, 54, &bytes)
        put16(3, 56, &bytes)

        let load = 64
        put32(1, load, &bytes)
        put32(7, load + 4, &bytes)
        put64(0, load + 8, &bytes)
        put64(0, load + 16, &bytes)
        put64(0, load + 24, &bytes)
        put64(4096, load + 32, &bytes)
        put64(4096, load + 40, &bytes)
        put64(loadAlignment, load + 48, &bytes)

        let phdr = load + 56
        put32(6, phdr, &bytes)
        put32(4, phdr + 4, &bytes)
        put64(64, phdr + 8, &bytes)
        put64(0x40, phdr + 16, &bytes)
        put64(0, phdr + 24, &bytes)
        put64(168, phdr + 32, &bytes)
        put64(168, phdr + 40, &bytes)
        put64(8, phdr + 48, &bytes)

        let dynamic = load + 112
        let dynamicCount = 4 + (includeDependency ? 1 : 0)
            + (textRelocations ? 1 : 0) + (includeFinalizerArray ? 1 : 0)
        put32(2, dynamic, &bytes)
        put32(6, dynamic + 4, &bytes)
        put64(0x400, dynamic + 8, &bytes)
        put64(0x400, dynamic + 16, &bytes)
        put64(0, dynamic + 24, &bytes)
        put64(UInt64(dynamicCount * 16), dynamic + 32, &bytes)
        put64(UInt64(dynamicCount * 16), dynamic + 40, &bytes)
        put64(8, dynamic + 48, &bytes)

        var entries: [(UInt64, UInt64)] = []
        if includeDependency { entries.append((1, 0)) }
        entries += [(7, 0x500), (8, 24), (9, 24)]
        if textRelocations { entries.append((30, 0x4)) } // DT_FLAGS / DF_TEXTREL
        if includeFinalizerArray { entries.append((28, 8)) } // DT_FINI_ARRAYSZ
        entries.append((0, 0))
        for (index, entry) in entries.enumerated() {
            put64(entry.0, 0x400 + index * 16, &bytes)
            put64(entry.1, 0x408 + index * 16, &bytes)
        }
        put64(0x600, 0x500, &bytes)
        put64(UInt64(relocationType), 0x508, &bytes)
        put64(0x700, 0x510, &bytes)
        return Data(bytes)
    }

    static func makePIEWithRELR(invalidLeadingBitmap: Bool = false,
                                  outOfRangeBitmap: Bool = false,
                                  overflowAddend: Bool = false,
                                  outOfOrderTarget: Bool = false,
                                  duplicateTarget: Bool = false,
                                  directInsideBitmapWindow: Bool = false,
                                  relaOverlap: Bool = false,
                                  relaPartialOverlap: Bool = false,
                                  duplicateRelaTarget: Bool = false,
                                  overlappingRelaTargets: Bool = false) -> Data {
        var bytes = [UInt8](makePIE().prefix(4096))
        var dynamicEntries: [(UInt64, UInt64)] = [
            (36, 0x500), // DT_RELR
            (35, 24),    // DT_RELRSZ
            (37, 8)      // DT_RELRENT
        ]
        if relaOverlap || relaPartialOverlap || duplicateRelaTarget || overlappingRelaTargets {
            let relaSize: UInt64 = duplicateRelaTarget || overlappingRelaTargets ? 48 : 24
            dynamicEntries += [
                (7, 0xA00), // DT_RELA
                (8, relaSize),
                (9, 24)     // DT_RELAENT
            ]
        }
        dynamicEntries.append((0, 0))
        let dynamicProgramHeader = 64 + 112
        put64(UInt64(dynamicEntries.count * 16), dynamicProgramHeader + 32, &bytes)
        put64(UInt64(dynamicEntries.count * 16), dynamicProgramHeader + 40, &bytes)
        for (index, entry) in dynamicEntries.enumerated() {
            put64(entry.0, 0x400 + index * 16, &bytes)
            put64(entry.1, 0x408 + index * 16, &bytes)
        }

        let relrEntries: [UInt64]
        if invalidLeadingBitmap {
            relrEntries = [1, 0x600, 1]
        } else if outOfRangeBitmap {
            // The direct entry advances to 0x1000; the bitmap then targets
            // the first byte beyond this fixture's PT_LOAD memory range.
            relrEntries = [0xFF8, 3, 0x600]
        } else if outOfOrderTarget {
            // The final direct target precedes the last bitmap target.
            relrEntries = [0x600, 0b1011, 0x610]
        } else if duplicateTarget {
            // The final direct target repeats the last bitmap target.
            relrEntries = [0x600, 0b1011, 0x618]
        } else if directInsideBitmapWindow {
            // 0x620 follows the last set bit at 0x618 but is still inside the
            // bitmap's reserved 0x608..<0x800 cursor window.
            relrEntries = [0x600, 0b1011, 0x620]
        } else {
            // Direct target 0x600; bitmap targets 0x608 and 0x618;
            // the next direct entry exercises bitmap cursor advancement.
            relrEntries = [0x600, 0b1011, 0x800]
        }
        for (index, entry) in relrEntries.enumerated() {
            put64(entry, 0x500 + index * 8, &bytes)
        }

        put64(0x700, 0x600, &bytes)
        put64(0x710, 0x608, &bytes)
        put64(0x720, 0x618, &bytes)
        put64(0x730, 0x800, &bytes)
        if outOfRangeBitmap {
            put64(0, 0xFF8, &bytes)
        }
        if overflowAddend {
            put64(UInt64.max - 0x400000 + 1, 0x600, &bytes)
        }
        if relaOverlap || relaPartialOverlap || duplicateRelaTarget || overlappingRelaTargets {
            let firstTarget: UInt64 = relaPartialOverlap ? 0x604
                : (duplicateRelaTarget || overlappingRelaTargets ? 0x900 : 0x600)
            put64(firstTarget, 0xA00, &bytes)
            put64(8, 0xA08, &bytes) // R_X86_64_RELATIVE, symbol index zero.
            put64(0x700, 0xA10, &bytes)
            if duplicateRelaTarget || overlappingRelaTargets {
                let secondTarget: UInt64 = duplicateRelaTarget ? 0x900 : 0x904
                put64(secondTarget, 0xA18, &bytes)
                put64(8, 0xA20, &bytes)
                put64(0x710, 0xA28, &bytes)
            }
        }
        return Data(bytes)
    }

    static func rejectsPIE(_ data: Data) -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pie")
        do {
            try data.write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            _ = try ELF64Loader().load(url, into: GuestMemory(size: 16 * 1024 * 1024),
                                       expectedArchitecture: .x86_64)
            return false
        } catch {
            try? FileManager.default.removeItem(at: url)
            return true
        }
    }

    static func testExecutePrefixPermissionBoundary() {
        let memory = GuestMemory(size: 8192)
        precondition(memory.write(Data([0x90, 0x91, 0x92, 0x93]), offset: 4094))
        precondition(memory.beginMapping())
        precondition(memory.map(offset: 0, length: 4096, permissions: 5))
        precondition(memory.map(offset: 4096, length: 4096, permissions: 1))

        var window = [UInt8](repeating: 0, count: 4)
        precondition(memory.readPrefix(offset: 4094, maximumLength: 4, into: &window) == 2,
                     "Executable-prefix reads must stop at the first non-executable page")
        precondition(Array(window.prefix(2)) == [0x90, 0x91])
        precondition(memory.readExecuteByte(offset: 4096) == nil)
        precondition(memory.readPrefix(offset: 4096, maximumLength: 4, into: &window) == nil,
                     "A non-executable first byte must be reported as a fetch fault")
        precondition(memory.readPrefix(offset: 4096, maximumLength: 0, into: &window) == 0)
        precondition(memory.readPrefix(offset: 8192, maximumLength: 4, into: &window) == 0)
        precondition(memory.readPrefix(offset: 4094, maximumLength: -1, into: &window) == nil)
        print("Guest execute-prefix permission boundary contract passed")
    }

    static func testByteImmediateInstructions() throws {
        func run(_ code: [UInt8], register: Int, expectedValue: UInt64) throws {
            let memory = GuestMemory(size: 4096)
            precondition(memory.write(Data(code), offset: 0))
#if KENRAN_BUTO_AOT_TESTS
            let aotExecutor = KenranButoAOTExecutor()
            precondition(aotExecutor.refreshAvailability(),
                         "ARM64 AOT test host must provide executable memory")
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
#else
            let interpreter = X86_64Interpreter(memory: memory)
#endif
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 8)
            precondition(exit == .halted, "MOV r8, imm8 sequence did not halt")
            precondition(interpreter.registerValue(register) == expectedValue,
                         "MOV r8, imm8 produced the wrong register value")
            precondition(interpreter.conditionFlags == 0x2,
                         "MOV r8, imm8 must preserve RFLAGS")
#if KENRAN_BUTO_AOT_TESTS
            precondition(aotExecutor.blocksExecuted > 0,
                         "MOV r8, imm8 sequence did not execute through AOT")
#endif
        }

        let baseRAX: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11
        ]
        let baseRSP: [UInt8] = [
            0x48, 0xBC, 0x00, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        let baseR12: [UInt8] = [
            0x49, 0xBC, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88
        ]
        let baseR15: [UInt8] = [
            0x49, 0xBF, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88
        ]

        // Start directly at B0 to verify AOT block-entry eligibility.
        try run([0xB0, 0x7F, 0xF4], register: 0, expectedValue: 0x7F)
        // AH is selected only without REX and changes bits 8...15 of RAX.
        try run(baseRAX + [0xB4, 0xAA, 0xF4],
                register: 0, expectedValue: 0x112233445566AA88)
        // REX.B selects R12B/R15B; all upper bits remain unchanged.
        try run(baseR12 + [0x41, 0xB4, 0x5A, 0xF4],
                register: 12, expectedValue: 0x887766554433225A)
        try run(baseR15 + [0x41, 0xB7, 0xAB, 0xF4],
                register: 15, expectedValue: 0x88776655443322AB)
        // Any REX prefix disables AH; B4 becomes SPL, including REX.R-only.
        try run(baseRSP + [0x40, 0xB4, 0x42, 0xF4],
                register: 4, expectedValue: 0x842)
        try run(baseRSP + [0x44, 0xB4, 0x42, 0xF4],
                register: 4, expectedValue: 0x842)

        print("MOV r8, imm8 register selection, AOT execution and RFLAGS tests passed")
    }

    static func testByteSwapInstructions() throws {
        func run(_ code: [UInt8], register: Int, expectedValue: UInt64,
                 sideExitAddress: UInt64) throws {
            let memory = GuestMemory(size: 4096)
            precondition(memory.write(Data(code), offset: 0))
#if KENRAN_BUTO_AOT_TESTS
            let aotExecutor = KenranButoAOTExecutor()
            precondition(aotExecutor.refreshAvailability(),
                         "ARM64 AOT test host must provide executable memory")

            // Prove BSWAP is in the translated block. A nonzero block count alone
            // is insufficient because the leading MOV could be translated while
            // the interpreter handles BSWAP after an AOT side-exit.
            var directRegisters = [UInt64](repeating: 0, count: 16)
            let directResult = aotExecutor.execute(
                guestCode: Data(code),
                registers: &directRegisters,
                rip: 0,
                rflags: 0x202,
                fsBase: 0,
                gsBase: 0,
                memory: memory,
                maximumInstructions: 4
            )
            precondition(directResult != nil, "AOT BSWAP block must compile and execute")
            let aotResult = directResult!
            precondition(aotResult.guestBytesConsumed == Int(sideExitAddress),
                         "AOT must consume MOV plus BSWAP before the UD2")
            precondition(aotResult.instructionCount == 2,
                         "AOT must execute exactly MOV plus BSWAP")
            precondition(aotResult.exitRip == sideExitAddress,
                         "AOT must side-exit at the UD2 address")
            precondition(aotResult.exitReason == .unsupportedInstruction,
                         "AOT must report the UD2 side-exit")
            precondition(directRegisters[register] == expectedValue,
                         "AOT BSWAP register result mismatch")
            // The executor rejects any block that changes RFLAGS from 0x202.
            precondition(aotExecutor.blocksExecuted == 1,
                         "Direct BSWAP execution must account for one AOT block")
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
#else
            let interpreter = X86_64Interpreter(memory: memory)
#endif
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 4)
            precondition(exit == .unsupportedInstruction(address: sideExitAddress),
                         "BSWAP must side-exit at the following UD2")
            precondition(interpreter.registerValue(register) == expectedValue,
                         "BSWAP produced the wrong register value")
            precondition(interpreter.conditionFlags == 0x2,
                         "BSWAP must preserve RFLAGS")
            precondition(interpreter.instructionCount == 2,
                         "MOV and BSWAP must be the only guest instructions executed")
#if KENRAN_BUTO_AOT_TESTS
            precondition(aotExecutor.blocksExecuted == 2,
                         "Hybrid interpreter must execute the BSWAP block through AOT")
#endif
        }

        let baseRAX: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11
        ]
        let baseR9: [UInt8] = [
            0x49, 0xB9, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11
        ]
        let baseR8: [UInt8] = [
            0x49, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11
        ]

        // BSWAP EAX reverses the low 32 bits and zero-extends RAX.
        try run(baseRAX + [0x0F, 0xC8, 0x0F, 0x0B],
                register: 0, expectedValue: 0x88776655, sideExitAddress: 12)
        // REX.W+B selects the full 64-bit R9 register.
        try run(baseR9 + [0x49, 0x0F, 0xC9, 0x0F, 0x0B],
                register: 9, expectedValue: 0x8877665544332211, sideExitAddress: 13)
        // REX.B without REX.W selects R8D and must zero-extend.
        try run(baseR8 + [0x41, 0x0F, 0xC8, 0x0F, 0x0B],
                register: 8, expectedValue: 0x88776655, sideExitAddress: 13)
        // REX.R alone does not extend the opcode-embedded register number.
        try run(baseRAX + [0x44, 0x0F, 0xC8, 0x0F, 0x0B],
                register: 0, expectedValue: 0x88776655, sideExitAddress: 13)

        print("BSWAP EAX/R8D/R9 AOT execution, side-exit and RFLAGS tests passed")
    }

    static func testSSE2InterpreterFallback() throws {
        let memory = GuestMemory(size: 4096)
        let initialLow: UInt64 = 0x0123456789ABCDEF
        let initialHigh: UInt64 = 0xFEDCBA9876543210
        precondition(memory.writeUInt64Pair(initialLow, initialHigh, offset: 0x100))

        // AOT can translate the leading MOV, but must side-exit at MOVDQU.
        let code: [UInt8] = [
            0x48, 0xB8, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x00,
            0x66, 0x0F, 0xEF, 0xC0,
            0xF3, 0x0F, 0x7F, 0x40, 0x10,
            0xF4
        ]
        precondition(memory.write(Data(code), offset: 0))

#if KENRAN_BUTO_AOT_TESTS
        let directAOTExecutor = KenranButoAOTExecutor()
        precondition(directAOTExecutor.refreshAvailability(),
                     "SSE2 AOT fallback test requires executable memory")
        var directRegisters = [UInt64](repeating: 0, count: 16)
        let directResult = directAOTExecutor.execute(
            guestCode: Data(code),
            registers: &directRegisters,
            rip: 0,
            rflags: 0x2,
            fsBase: 0,
            gsBase: 0,
            memory: memory,
            maximumInstructions: 4
        )
        precondition(directResult != nil, "AOT must execute the supported MOV prefix")
        precondition(directResult!.guestBytesConsumed == 10,
                     "AOT must side-exit exactly at the first MOVDQU")
        precondition(directResult!.instructionCount == 1,
                     "Only the leading MOV may execute in AOT")
        precondition(directResult!.exitRip == 10 &&
                     directResult!.exitReason == .unsupportedInstruction,
                     "AOT must report the SSE2 instruction as unsupported")
        precondition(directRegisters[0] == 0x100,
                     "AOT prefix did not preserve the MOV RAX result")

        let hybridAOTExecutor = KenranButoAOTExecutor()
        precondition(hybridAOTExecutor.refreshAvailability())
        let interpreter = X86_64Interpreter(memory: memory, aotExecutor: hybridAOTExecutor)
#else
        let interpreter = X86_64Interpreter(memory: memory)
#endif
        try interpreter.reset(entryPoint: 0)

        let loadExit = try interpreter.run(maxInstructions: 2)
        precondition(loadExit == .instructionLimit,
                     "MOVDQU load should complete before the next interpreter budget")
        precondition(interpreter.instructionCount == 2,
                     "AOT MOV plus interpreter MOVDQU should execute two instructions")
        precondition(interpreter.xmmRegisterValue(0) ==
                     X86_64SIMD128(low: initialLow, high: initialHigh),
                     "Interpreter fallback did not load the complete 128-bit SSE2 value")
#if KENRAN_BUTO_AOT_TESTS
        precondition(hybridAOTExecutor.blocksExecuted > 0,
                     "Hybrid execution did not execute the supported AOT prefix")
#endif

        let finishExit = try interpreter.run(maxInstructions: 3)
        precondition(finishExit == .halted,
                     "PXOR/MOVDQU store did not complete through interpreter fallback")
        precondition(interpreter.instructionCount == 5,
                     "SSE2 fallback executed an unexpected instruction count")
        precondition(interpreter.xmmRegisterValue(0) == .zero,
                     "PXOR did not clear XMM0")
        precondition(memory.readUInt64(offset: 0x110) == 0 &&
                     memory.readUInt64(offset: 0x118) == 0,
                     "MOVDQU store did not persist the zeroed XMM value")
        print("SSE2 AOT side-exit and interpreter fallback tests passed")
    }

    static func testRFlagsInstructions() throws {
        let stackMemory = GuestMemory(size: 4096)
        precondition(stackMemory.write(Data([0xF9, 0x9C, 0xF8, 0x9D, 0xF4]), offset: 0))
#if KENRAN_BUTO_AOT_TESTS
        let aotExecutor = KenranButoAOTExecutor()
        precondition(aotExecutor.refreshAvailability(),
                     "ARM64 RFLAGS fallback test must provide executable memory")
        let stackInterpreter = X86_64Interpreter(memory: stackMemory, aotExecutor: aotExecutor)
#else
        let stackInterpreter = X86_64Interpreter(memory: stackMemory)
#endif
        try stackInterpreter.reset(entryPoint: 0)
        try stackInterpreter.setInitialStackPointer(0x800)
        let stackExit = try stackInterpreter.run(maxInstructions: 8)
        precondition(stackExit == .halted, "PUSHFQ/POPFQ sequence did not halt")
        precondition(stackInterpreter.conditionFlags == 0x3,
                     "POPFQ did not restore the saved carry flag")
        precondition(stackInterpreter.registerValue(4) == 0x800,
                     "PUSHFQ/POPFQ did not restore RSP")
        precondition(stackMemory.readUInt64(offset: 0x7F8) == 0x3,
                     "PUSHFQ did not save the architectural RFLAGS image")
#if KENRAN_BUTO_AOT_TESTS
        precondition(aotExecutor.blocksExecuted == 0,
                     "Unsupported RFLAGS instructions must use the interpreter fallback")
#endif

        let transferMemory = GuestMemory(size: 4096)
        precondition(transferMemory.write(
            Data([0xF9, 0x9F, 0xF8, 0x9E, 0xF5, 0xFC, 0xFD, 0xF4]), offset: 0
        ))
        let transferInterpreter = X86_64Interpreter(memory: transferMemory)
        try transferInterpreter.reset(entryPoint: 0)
        let transferExit = try transferInterpreter.run(maxInstructions: 12)
        precondition(transferExit == .halted, "LAHF/SAHF/CMC/CLD/STD sequence did not halt")
        precondition(transferInterpreter.conditionFlags == 0x402,
                     "LAHF/SAHF or carry/direction flag controls produced the wrong RFLAGS")

        let privilegeMemory = GuestMemory(size: 4096)
        precondition(privilegeMemory.writeUInt64(UInt64.max, offset: 0x800))
        precondition(privilegeMemory.write(Data([0x9D, 0xF4]), offset: 0))
        let privilegeInterpreter = X86_64Interpreter(memory: privilegeMemory)
        try privilegeInterpreter.reset(entryPoint: 0)
        try privilegeInterpreter.setInitialStackPointer(0x800)
        let privilegeExit = try privilegeInterpreter.run(maxInstructions: 4)
        precondition(privilegeExit == .halted, "POPFQ privilege-mask sequence did not halt")
        precondition(privilegeInterpreter.conditionFlags == 0x0024_0DD7,
                     "POPFQ modified privileged/reserved flags or lost user-modifiable flags")
        precondition(privilegeInterpreter.registerValue(4) == 0x808,
                     "POPFQ did not advance the guest stack pointer")

        let unsupportedMemory = GuestMemory(size: 4096)
        precondition(unsupportedMemory.write(Data([0x66, 0x9C]), offset: 0))
        let unsupportedInterpreter = X86_64Interpreter(memory: unsupportedMemory)
        try unsupportedInterpreter.reset(entryPoint: 0)
        let unsupportedExit = try unsupportedInterpreter.run(maxInstructions: 1)
        precondition(unsupportedExit == .unsupportedInstruction(address: 0),
                     "16-bit PUSHF must remain explicitly unsupported in 64-bit mode")
        precondition(unsupportedInterpreter.instructionPointer == 0,
                     "Unsupported 16-bit PUSHF did not preserve the side-exit RIP")

        print("PUSHFQ/POPFQ, LAHF/SAHF and flag-control interpreter fallback tests passed")
    }

    static func testDescriptorBoundELFSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            _ = try ELF64Loader.OpenedFileSnapshot(url: directory)
            preconditionFailure("A directory must not be accepted as an ELF executable")
        } catch ELF64Loader.LoadError.unreadable {
            print("Non-regular ELF source rejection passed")
        }

        let executableURL = directory.appendingPathComponent("guest.elf")
        let replacementURL = directory.appendingPathComponent("replacement.elf")
        let displacedURL = directory.appendingPathComponent("displaced.elf")
        let original = Data([0x7F, 0x45, 0x4C, 0x46, 0x01, 0x02, 0x03])
        let replacement = Data([0xDE, 0xAD, 0xBE, 0xEF])
        try original.write(to: executableURL)

        // Open and size the guest, then replace its path before consuming bytes.
        let snapshot = try ELF64Loader.OpenedFileSnapshot(url: executableURL)
        try replacement.write(to: replacementURL)
        try FileManager.default.moveItem(at: executableURL, to: displacedURL)
        try FileManager.default.moveItem(at: replacementURL, to: executableURL)

        let loaded = try snapshot.read()
        precondition(loaded == original, "ELF bytes must come from the descriptor that was size-checked")

        let growthURL = directory.appendingPathComponent("growing.elf")
        try original.write(to: growthURL)
        let growthSnapshot = try ELF64Loader.OpenedFileSnapshot(url: growthURL)
        let growthWriter = try FileHandle(forWritingTo: growthURL)
        try growthWriter.seekToEnd()
        try growthWriter.write(contentsOf: Data([0xAA]))
        try growthWriter.close()
        do {
            _ = try growthSnapshot.read()
            preconditionFailure("ELF snapshot must reject file growth after its size check")
        } catch ELF64Loader.LoadError.unreadable {}

        let truncationURL = directory.appendingPathComponent("truncated.elf")
        try original.write(to: truncationURL)
        let truncationSnapshot = try ELF64Loader.OpenedFileSnapshot(url: truncationURL)
        let truncationWriter = try FileHandle(forWritingTo: truncationURL)
        try truncationWriter.truncate(atOffset: 2)
        try truncationWriter.close()
        do {
            _ = try truncationSnapshot.read()
            preconditionFailure("ELF snapshot must reject file truncation after its size check")
        } catch ELF64Loader.LoadError.unreadable {}
        print("Descriptor-bound ELF snapshot path-replacement, growth and truncation regressions passed")
    }

    static func testRejectsNonRegularELFSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        do {
            _ = try ELF64Loader.OpenedFileSnapshot(url: directory)
            preconditionFailure("A directory must not be accepted as an ELF executable")
        } catch ELF64Loader.LoadError.unreadable {
            print("Non-regular ELF source rejection passed")
        }
    }

    static func testStaticPIERELR() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-relr.pie")
        try makePIEWithRELR().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        precondition(image.entryPoint == 0x400200)
        precondition(memory.readUInt64(offset: 0x400600) == 0x400700,
                     "RELR direct relocation did not add the image load bias")
        precondition(memory.readUInt64(offset: 0x400608) == 0x400710,
                     "RELR bitmap bit 1 did not relocate the first following word")
        precondition(memory.readUInt64(offset: 0x400618) == 0x400720,
                     "RELR bitmap bit 3 did not skip and relocate the correct word")
        precondition(memory.readUInt64(offset: 0x400800) == 0x400730,
                     "RELR direct entry after a bitmap used the wrong cursor")

        precondition(rejectsPIE(makePIEWithRELR(invalidLeadingBitmap: true)),
                     "RELR must reject a bitmap before any direct address")
        precondition(rejectsPIE(makePIEWithRELR(outOfRangeBitmap: true)),
                     "RELR must reject a bitmap target outside PT_LOAD")
        precondition(rejectsPIE(makePIEWithRELR(overflowAddend: true)),
                     "RELR must reject load-bias addition overflow")
        precondition(rejectsPIE(makePIEWithRELR(outOfOrderTarget: true)),
                     "RELR must reject out-of-order decoded relocation targets")
        precondition(rejectsPIE(makePIEWithRELR(duplicateTarget: true)),
                     "RELR must reject duplicate decoded relocation targets")
        precondition(rejectsPIE(makePIEWithRELR(directInsideBitmapWindow: true)),
                     "RELR must reject a direct entry inside the preceding bitmap window")
        precondition(rejectsPIE(makePIEWithRELR(relaOverlap: true)),
                     "RELA must reject a target already relocated by RELR")
        precondition(rejectsPIE(makePIEWithRELR(relaPartialOverlap: true)),
                     "RELA must reject a relocation word partially overlapping a RELR target")
        precondition(rejectsPIE(makePIEWithRELR(duplicateRelaTarget: true)),
                     "RELA must reject duplicate relocation target words")
        precondition(rejectsPIE(makePIEWithRELR(overlappingRelaTargets: true)),
                     "RELA must reject partially overlapping relocation target words")

        let failedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-invalid-relr.pie")
        try makePIEWithRELR(outOfRangeBitmap: true).write(to: failedURL)
        defer { try? FileManager.default.removeItem(at: failedURL) }
        let failedMemory = GuestMemory(size: 16 * 1024 * 1024)
        do {
            _ = try ELF64Loader().load(failedURL, into: failedMemory,
                                       expectedArchitecture: .x86_64)
            preconditionFailure("An out-of-range RELR bitmap must fail the ELF load")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {
            // The direct RELR entry is applied before the bitmap is rejected.
        }
        precondition(failedMemory.readUInt64(offset: 0x400FF8) == 0,
                     "A failed RELR load must clear partially relocated guest memory")
        print("Static PIE RELR direct/bitmap decoding, ordering, overlap, bounds, overflow and transactional cleanup passed")
    }

    static func testRejectsUnsupportedStaticPIEDynamicMetadata() throws {
        for (label, image) in [
            ("DF_TEXTREL", makePIE(textRelocations: true)),
            ("DT_FINI_ARRAYSZ", makePIE(includeFinalizerArray: true))
        ] {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "-unsupported-pie.elf")
            try image.write(to: url)
            let memory = GuestMemory(size: 16 * 1024 * 1024)
            do {
                _ = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
                preconditionFailure("The static PIE loader must reject unsupported metadata: \\(label)")
            } catch ELF64Loader.LoadError.unsupportedDynamicImage {
                // Expected: unsupported semantics must not be silently ignored.
            }
            precondition(memory.readUInt64(offset: 0x400600) == 0,
                         "A rejected \\(label) image must not leave partial guest memory")
            try? FileManager.default.removeItem(at: url)
        }
        print("Static PIE rejects DF_TEXTREL and unsupported finalizer-array metadata")
    }

    static func testFailedPIERelocationClearsGuestMemory() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".invalid-pie")
        try makePIE(relocationType: 1).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let memory = GuestMemory(size: 16 * 1024 * 1024)
        do {
            _ = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
            preconditionFailure("An unsupported PIE relocation must fail the ELF load")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {
            // The failure occurs after PT_LOAD bytes are copied into guest memory.
        }

        precondition(memory.readUInt64(offset: 0x400600) == 0,
                     "A failed ELF relocation must clear the partially loaded guest image")
        print("Failed static PIE relocation clears partial guest memory")
    }

    static func testGeneratedSmokeELF(at url: URL) throws {
        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        let stack = try LinuxProcessStackBuilder().build(
            executablePath: url.path,
            arguments: [],
            environment: ["PATH": "/bin"],
            memory: memory,
            entryPoint: image.entryPoint,
            programHeaders: .init(
                address: image.programHeaderAddress,
                entrySize: image.programHeaderEntrySize,
                count: image.programHeaderCount
            ),
            maximumImageAddress: image.maximumGuestAddress,
            randomBytes: Data(repeating: 0xA5, count: 16)
        )
        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialStackPointer(stack.stackPointer)
        let (programBreak, overflow) = image.maximumGuestAddress.addingReportingOverflow(4095)
        precondition(!overflow)
        try interpreter.configureLinuxProcess(
            programBreak: programBreak & ~UInt64(4095),
            stackBase: stack.stackBase
        )
        let previousMessageCount = EmulationLog.shared.messages.count
        let exit = try interpreter.run(maxInstructions: 128)
        precondition(exit == .exited(0), "Generated hybrid smoke guest did not exit with status 0")
        let smokeMessages = EmulationLog.shared.messages.dropFirst(previousMessageCount)
        // Guest output is stored as line-normalized log entries without newline delimiters.
        precondition(smokeMessages.contains { $0.contains("KENRAN_BUTO_XCHG_OK") },
                     "Generated hybrid smoke guest did not write its marker")
        print("Generated hybrid XCHG smoke ELF executed through the no-JIT interpreter")
    }

    static func testGeneratedRuntimeSmokeELF(at url: URL) throws {
        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        precondition(image.entryPoint == 0x401000, "Runtime smoke ELF entry point changed")
        precondition(image.programHeaderAddress == 0x400040, "Runtime smoke ELF program headers must be mapped in PT_LOAD")
        precondition(image.programHeaderCount == 2, "Runtime smoke ELF program-header count changed")

        let stack = try LinuxProcessStackBuilder().build(
            executablePath: url.path,
            arguments: [],
            environment: ["PATH": "/bin"],
            memory: memory,
            entryPoint: image.entryPoint,
            programHeaders: .init(
                address: image.programHeaderAddress,
                entrySize: image.programHeaderEntrySize,
                count: image.programHeaderCount
            ),
            maximumImageAddress: image.maximumGuestAddress,
            randomBytes: Data(repeating: 0x5A, count: 16)
        )
        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialStackPointer(stack.stackPointer)
        let (programBreak, overflow) = image.maximumGuestAddress.addingReportingOverflow(4095)
        precondition(!overflow, "Runtime smoke ELF program break overflow")
        try interpreter.configureLinuxProcess(
            programBreak: programBreak & ~UInt64(4095),
            stackBase: stack.stackBase
        )

        let previousMessageCount = EmulationLog.shared.messages.count
        let exit = try interpreter.run(maxInstructions: 256)
        precondition(exit == .exited(0), "Runtime smoke guest did not exit with status 0")
        let output = EmulationLog.shared.messages.dropFirst(previousMessageCount).joined()
        precondition(output.contains("Linux"), "uname sysname was not written to stdout")
        precondition(output.contains("x86_64"), "uname machine was not written to stdout")
        precondition(output.contains("KENRAN_BUTO_RUNTIME_OK"), "Runtime smoke marker was not written")
        precondition(memory.readByte(offset: 0x402000) == 0x4C, "uname sysname buffer was not populated")
        precondition(memory.readByte(offset: 0x402104) == 0x78, "uname machine buffer was not populated")
        print("Generated runtime smoke ELF executed uname, write and exit through the interpreter")
    }


    static func testGeneratedStdinSmokeELF(at url: URL) throws {
        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        precondition(image.entryPoint == 0x401000, "stdin smoke ELF entry point changed")
        precondition(image.programHeaderAddress == 0x400040, "stdin smoke ELF program headers must be mapped in PT_LOAD")
        precondition(image.programHeaderCount == 2, "stdin smoke ELF program-header count changed")

        let stack = try LinuxProcessStackBuilder().build(
            executablePath: url.path,
            arguments: [],
            environment: ["PATH": "/bin"],
            memory: memory,
            entryPoint: image.entryPoint,
            programHeaders: .init(
                address: image.programHeaderAddress,
                entrySize: image.programHeaderEntrySize,
                count: image.programHeaderCount
            ),
            maximumImageAddress: image.maximumGuestAddress,
            randomBytes: Data(repeating: 0x3C, count: 16)
        )
#if KENRAN_BUTO_AOT_TESTS
        let aotExecutor = KenranButoAOTExecutor()
        precondition(aotExecutor.refreshAvailability(), "ARM64 runner must provide executable memory for stdin smoke")
        let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
#else
        let interpreter = X86_64Interpreter(memory: memory)
#endif
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialStackPointer(stack.stackPointer)
        let (programBreak, overflow) = image.maximumGuestAddress.addingReportingOverflow(4095)
        precondition(!overflow, "stdin smoke ELF program break overflow")
        try interpreter.configureLinuxProcess(
            programBreak: programBreak & ~UInt64(4095),
            stackBase: stack.stackBase
        )

        let input = Data("hello\n".utf8)
        precondition(interpreter.enqueueStandardInput(input) == input.count,
                     "stdin smoke input was not accepted by the interpreter")
        let previousMessageCount = EmulationLog.shared.messages.count
        let exit = try interpreter.run(maxInstructions: 512)
        precondition(exit == .exited(0), "stdin smoke guest did not exit with status 0")
        let outputMessages = Array(EmulationLog.shared.messages.dropFirst(previousMessageCount))
        let output = outputMessages.joined(separator: "\n")
        precondition(output.contains("KENRAN_BUTO_STDIN_READY"), "stdin smoke guest did not announce its read")
        precondition(output.contains("KENRAN_BUTO_STDIN_OK"), "stdin smoke guest did not write its completion marker")
        guard let readBack = memory.read(offset: stack.stackPointer - 128, length: input.count) else {
            preconditionFailure("stdin smoke input buffer was not readable after guest execution")
        }
        precondition(readBack == input, "stdin smoke input bytes were not written to guest stack memory")
        // A terminal write is a byte stream, but EmulationLog deliberately records
        // each write(1, ...) call as a separate message.
        let echoPrefixIndex = outputMessages.firstIndex { $0.contains("KENRAN_BUTO_STDIN_ECHO:") }
        let echoInputIndex = outputMessages.firstIndex { $0.contains("hello") }
        precondition(
            echoPrefixIndex != nil && echoInputIndex != nil && echoPrefixIndex! < echoInputIndex!,
            "stdin smoke guest did not echo queued input after its prefix"
        )
#if KENRAN_BUTO_AOT_TESTS
        precondition(aotExecutor.blocksExecuted > 0, "stdin smoke guest did not execute any native AOT blocks")
#endif
        print("Generated stdin smoke ELF read queued input, echoed it and exited through the interpreter")
    }

    static func testSignExtensionInstructions() throws {
        func run(_ code: Data, label: String, expectedRAX: UInt64, expectedRDX: UInt64) throws {
            let memory = GuestMemory(size: 4096)
            precondition(memory.write(code, offset: 0))
#if KENRAN_BUTO_AOT_TESTS
            let aotExecutor = KenranButoAOTExecutor()
            precondition(aotExecutor.refreshAvailability(), "ARM64 AOT test host must provide executable memory")
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
#else
            let interpreter = X86_64Interpreter(memory: memory)
#endif
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 4)
            precondition(exit == .halted, "Sign-extension instruction sequence did not halt")
            guard let actualRAX = interpreter.registerValue(0) else {
                preconditionFailure("\(label): RAX register unavailable")
            }
            precondition(actualRAX == expectedRAX,
                         "\(label): expected RAX=0x\(String(expectedRAX, radix: 16)), got 0x\(String(actualRAX, radix: 16))")
            guard let actualRDX = interpreter.registerValue(2) else {
                preconditionFailure("\(label): RDX register unavailable")
            }
            precondition(actualRDX == expectedRDX,
                         "\(label): expected RDX=0x\(String(expectedRDX, radix: 16)), got 0x\(String(actualRDX, radix: 16))")
            precondition(interpreter.conditionFlags == 0x2, "\(label): sign-extension instructions modified RFLAGS")
#if KENRAN_BUTO_AOT_TESTS
            precondition(aotExecutor.blocksExecuted > 0, "\(label): sign-extension block did not execute through AOT")
#endif
        }

        // CWDE: sign-extend AX into EAX, then CDQ: sign-extend EAX into EDX.
        try run(Data([0xB8, 0x00, 0x80, 0x00, 0x00, 0x98, 0x99, 0xF4]), label: "CWDE/CDQ",
                expectedRAX: 0x00000000FFFF8000,
                expectedRDX: 0x00000000FFFFFFFF)
        // CDQE: sign-extend EAX into RAX, then CQO: sign-extend RAX into RDX.
        try run(Data([0xB8, 0x00, 0x00, 0x00, 0x80, 0x48, 0x98, 0x48, 0x99, 0xF4]), label: "CDQE/CQO",
                expectedRAX: 0xFFFFFFFF80000000,
                expectedRDX: UInt64.max)
        // CBW writes only AX: upper RAX bits must survive the 8-to-16-bit extension.
        try run(Data([0xB8, 0x80, 0x00, 0xAD, 0xDE, 0x66, 0x98, 0xF4]), label: "CBW",
                expectedRAX: 0x00000000DEADFF80, expectedRDX: 0)
        // CWD copies AX bit 15 into DX and preserves RDX bits above bit 15.
        try run(Data([0xB8, 0x00, 0x80, 0x34, 0x12, 0xBA, 0x34, 0x12, 0xCD, 0xAB, 0x66, 0x99, 0xF4]), label: "CWD-negative",
                expectedRAX: 0x0000000012348000, expectedRDX: 0x00000000ABCDFFFF)
        try run(Data([0xB8, 0x34, 0x12, 0x00, 0x00, 0xBA, 0x34, 0x12, 0xCD, 0xAB, 0x66, 0x99, 0xF4]), label: "CWD-positive",
                expectedRAX: 0x0000000000001234, expectedRDX: 0x00000000ABCD0000)
        // REX.W overrides 0x66 and retains the 64-bit CDQE/CQO forms.
        try run(Data([0xB8, 0x00, 0x00, 0x00, 0x80, 0x66, 0x48, 0x98, 0x66, 0x48, 0x99, 0xF4]), label: "REX.W-over-66",
                expectedRAX: 0xFFFFFFFF80000000, expectedRDX: UInt64.max)

        // 16-bit operand-size override selects AX arithmetic and preserves upper RAX bits.
        let wordArithmeticMemory = GuestMemory(size: 4096)
        let wordArithmeticCode = Data([
            0xB8, 0x34, 0x12, 0xCD, 0xAB, // mov eax, 0xABCD1234
            0xB9, 0x03, 0x00, 0x78, 0x56, // mov ecx, 0x56780003
            0x66, 0x01, 0xC8,             // add ax, cx
            0xF4                            // hlt
        ])
        precondition(wordArithmeticMemory.write(wordArithmeticCode, offset: 0))
        let wordArithmeticInterpreter = X86_64Interpreter(memory: wordArithmeticMemory)
        try wordArithmeticInterpreter.reset(entryPoint: 0)
        let wordArithmeticExit = try wordArithmeticInterpreter.run(maxInstructions: 4)
        precondition(wordArithmeticExit == .halted, "16-bit ADD did not complete")
        precondition(wordArithmeticInterpreter.registerValue(0) == 0xABCD1237,
                     "16-bit ADD did not preserve upper RAX bits")
        precondition(wordArithmeticInterpreter.registerValue(1) == 0x56780003,
                     "16-bit ADD modified the source register")
        precondition(wordArithmeticInterpreter.conditionFlags == 0x2,
                     "16-bit ADD produced incorrect flags")

        // REX.W overrides 0x66, so this remains a 64-bit ADD rather than a 16-bit fallback.
        let rexOverrideMemory = GuestMemory(size: 4096)
        let rexOverrideCode = Data([
            0x48, 0xB8, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB9, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0x48, 0x01, 0xC8, 0xF4
        ])
        precondition(rexOverrideMemory.write(rexOverrideCode, offset: 0))
        let rexOverrideInterpreter = X86_64Interpreter(memory: rexOverrideMemory)
        try rexOverrideInterpreter.reset(entryPoint: 0)
        let rexOverrideExit = try rexOverrideInterpreter.run(maxInstructions: 4)
        precondition(rexOverrideExit == .halted, "REX.W must override 0x66 for 64-bit ADD")
        precondition(rexOverrideInterpreter.registerValue(0) == 3, "REX.W-prefixed ADD produced the wrong result")

        print("CBW/CWD/CWDE/CDQE/CDQ/CQO, 16-bit ADD and REX.W override interpreter tests passed")
    }

    static func testMoffsMemoryInstructions() throws {
        let memory = GuestMemory(size: 16 * 1024)
        let code: [UInt8] = [
            0xB0, 0x5A,
            0xA2, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xA0, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB8, 0x34, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0xA3, 0x08, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0xA1, 0x08, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0xA3, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xA1, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB8, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x48, 0xA3, 0x18, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xA1, 0x18, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF4
        ]
        precondition(memory.write(Data(code), offset: 0))
        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: 0)
        let exit = try interpreter.run(maxInstructions: 16)
        precondition(exit == .halted, "Accumulator moffs forms did not complete")
        precondition(memory.readByte(offset: 0x2000) == 0x5A, "MOV moffs8 store failed")
        precondition(memory.readUInt16(offset: 0x2008) == 0x1234, "MOV moffs16 store failed")
        precondition(memory.readUInt32(offset: 0x2010) == 0x12345678, "MOV moffs32 store failed")
        precondition(memory.readUInt64(offset: 0x2018) == 0x8877665544332211,
                     "MOV moffs64 store failed")
        precondition(interpreter.registerValue(0) == 0x8877665544332211,
                     "MOV moffs64 load returned the wrong accumulator value")
        print("x86-64 accumulator moffs 8/16/32/64-bit load/store tests passed")
    }

    static func makeTLSGuestELF(includeResultStores: Bool = false) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0...3] = [0x7F, 0x45, 0x4C, 0x46]
        bytes[4] = 2
        bytes[5] = 1
        bytes[6] = 1
        put16(2, 16, &bytes)
        put16(62, 18, &bytes)
        put32(1, 20, &bytes)
        put64(0x400200, 24, &bytes)
        put64(64, 32, &bytes)
        put16(64, 52, &bytes)
        put16(56, 54, &bytes)
        put16(2, 56, &bytes)

        put32(1, 64, &bytes)
        put32(7, 68, &bytes)
        put64(0, 72, &bytes)
        put64(0x400000, 80, &bytes)
        put64(0, 88, &bytes)
        put64(0x808, 96, &bytes)
        put64(4096, 104, &bytes)
        put64(4096, 112, &bytes)

        put32(7, 120, &bytes)
        put32(4, 124, &bytes)
        put64(0x800, 128, &bytes)
        put64(0x400800, 136, &bytes)
        put64(0, 144, &bytes)
        put64(8, 152, &bytes)
        put64(16, 160, &bytes)
        put64(16, 168, &bytes)
        bytes.replaceSubrange(0x800..<0x808, with: [1, 2, 3, 4, 5, 6, 7, 8])

        let code: [UInt8] = [
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0xBF, 0x03, 0x10, 0x00, 0x00,
            0xBE, 0x00, 0x09, 0x40, 0x00,
            0x0F, 0x05,
            0x49, 0x89, 0xC4,
            0x64, 0x48, 0x8B, 0x04, 0x25,
            0xF0, 0xFF, 0xFF, 0xFF,
            0x64, 0x48, 0x8B, 0x1C, 0x25,
            0xF8, 0xFF, 0xFF, 0xFF
        ]
        var executableCode = code
        if includeResultStores {
            executableCode += [
                0xBF, 0x10, 0x09, 0x40, 0x00,
                0x48, 0x89, 0x07,
                0xBF, 0x18, 0x09, 0x40, 0x00,
                0x48, 0x89, 0xD8,
                0x48, 0x89, 0x07,
                0xBF, 0x10, 0x09, 0x40, 0x00,
                0x48, 0x8B, 0x07
            ]
        }
        executableCode.append(0xF4)
        bytes.replaceSubrange(0x200..<(0x200 + executableCode.count), with: executableCode)
        return Data(bytes)
    }

    static func testStaticELFGuestTLS() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-tls.elf")
        try makeTLSGuestELF().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        precondition(image.entryPoint == 0x400200)
        precondition(memory.read(offset: 0x400800, length: 16)
                     == Data([1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0]),
                     "PT_LOAD must zero-fill the PT_TLS BSS tail")
        guard let initialFSBase = image.initialFSBase else {
            preconditionFailure("The static PT_TLS image did not receive an initial x86-64 thread pointer")
        }
        precondition(initialFSBase >= 16 && initialFSBase < memory.size,
                     "The initial FS base must leave room for its TLS block and remain mapped")
        precondition(memory.read(offset: initialFSBase - 16, length: 16)
                     == Data([1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0]),
                     "The allocated TLS block must contain its template and zero-filled BSS")
        precondition(memory.readUInt64(offset: initialFSBase) == initialFSBase,
                     "The TCB self pointer must equal the initial FS base")
        guard let dtv = memory.readUInt64(offset: initialFSBase + 8) else {
            preconditionFailure("The TCB must contain a readable DTV pointer")
        }
        precondition(dtv == initialFSBase + 0x100, "The TCB must point at the allocated DTV")
        precondition(memory.readUInt64(offset: dtv - 8) == 2, "The DTV length must include module zero and one")
        precondition(memory.readUInt64(offset: dtv) == 1, "The DTV generation must be initialized")
        precondition(memory.readUInt64(offset: dtv + 8) == initialFSBase - 16,
                     "The DTV main-module entry must point to the static TLS block")
        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialFSBase(initialFSBase)
        let exit = try interpreter.run(maxInstructions: 16)
        precondition(exit == .halted, "The guest did not execute with the loader-provided initial TLS")
        precondition(memory.readUInt64(offset: 0x400900) == initialFSBase,
                     "ARCH_GET_FS must observe the loader-provided initial FS base")
        precondition(interpreter.registerValue(12) == 0,
                     "ARCH_GET_FS must return success for the mapped guest output pointer")
        precondition(interpreter.registerValue(0) == 0x0807060504030201,
                     "Guest FS-relative load did not read the allocated PT_TLS template")
        precondition(interpreter.registerValue(3) == 0,
                     "Guest FS-relative load did not read zero-filled PT_TLS BSS")
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialFSBase(initialFSBase)
        let secondExit = try interpreter.run(maxInstructions: 16)
        precondition(secondExit == .halted, "Repeated initial TLS startup did not halt")
        precondition(memory.readUInt64(offset: 0x400900) == initialFSBase,
                     "A repeat launch must restore the loader-provided FS base")
        precondition(interpreter.registerValue(12) == 0)
        precondition(interpreter.registerValue(0) == 0x0807060504030201)
        precondition(interpreter.registerValue(3) == 0)
        print("Static ELF PT_TLS allocation, TCB/DTV, initial FS, template/BSS and repeat startup passed")
    }


#if GUEST_MACHINE_TLS_TESTS
    static func testStaticELFGuestTLSThroughGuestMachine() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-tls-machine.elf")
        try makeTLSGuestELF(includeResultStores: true).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let configuration = VMConfiguration(
            id: UUID(), name: "Static TLS guest", architecture: .x86_64,
            memoryMB: 256, cpuCount: 1, accelerator: .tcg, gpu: .virtioGPU,
            displayWidth: 320, displayHeight: 240, displayFPS: 30,
            bootWindows: false, bootUEFI: false
        )
        let machine = GuestMachine(configuration: configuration, memorySize: 16 * 1024 * 1024)
        precondition(machine.initializationError == nil,
                     "GuestMachine failed to allocate its test address space")
        let image = try machine.loadELFImage(
            at: url,
            arguments: [url.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: url.deletingLastPathComponent()
        )
        precondition(image.entryPoint == 0x400200)
        guard let initialFSBase = image.initialFSBase else {
            preconditionFailure("The static PT_TLS image did not receive an initial x86-64 thread pointer")
        }
        precondition(initialFSBase & 0xF == 0 && initialFSBase < machine.memory.size,
                     "The initial FS base must be aligned and inside guest memory")
        precondition(machine.memory.readUInt64(offset: initialFSBase) == initialFSBase,
                     "GuestMachine must preserve the initial TCB self pointer")
        guard let dtv = machine.memory.readUInt64(offset: initialFSBase + 8) else {
            preconditionFailure("GuestMachine must preserve the initial DTV pointer")
        }
        precondition(dtv == initialFSBase + 0x100)
        precondition(machine.memory.readUInt64(offset: dtv + 8) == initialFSBase - 16,
                     "GuestMachine must preserve the initial static TLS module mapping")
        let exit = try machine.runBatch(maxInstructions: 32)
        precondition(exit == .halted, "GuestMachine did not execute the static TLS ELF to HLT")
        precondition(machine.memory.readUInt64(offset: 0x400900) == initialFSBase,
                     "GuestMachine did not seed the initial FS base from the PT_TLS image")
        precondition(machine.memory.readUInt64(offset: 0x400910) == 0x0807060504030201,
                     "GuestMachine did not execute the FS-relative PT_TLS template load")
        precondition(machine.memory.readUInt64(offset: 0x400918) == 0,
                     "GuestMachine did not execute the zero-filled PT_TLS BSS load")

        try machine.reset(entryPoint: image.entryPoint)
        let secondExit = try machine.runBatch(maxInstructions: 32)
        precondition(secondExit == .halted, "GuestMachine did not restore static TLS on repeat launch")
        precondition(machine.memory.readUInt64(offset: 0x400900) == initialFSBase,
                     "A repeat launch must restore the loader-provided initial FS base")
        precondition(machine.memory.readUInt64(offset: 0x400910) == 0x0807060504030201)
        precondition(machine.memory.readUInt64(offset: 0x400918) == 0)
        machine.stop()
        print("GuestMachine static ELF PT_TLS template/BSS, initial FS base and repeat-launch restoration passed")
    }
#endif


#if LINUX_RUNTIME_SMOKE_GUEST_TESTS
    static func testBuiltInLinuxRuntimeSmokeGuest() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + "-linux-runtime-smoke.elf")
        let guestData = LinuxRuntimeSmokeGuest.makeELF()
        precondition(guestData.count == 0x1001, "Built-in Linux smoke ELF size changed")
        precondition((guestData[68] & 0x3) == 0x1, "Built-in smoke code segment must be RX, not RWX")
        precondition((guestData[124] & 0x3) == 0x2, "Built-in smoke data segment must be RW, not executable")
        try guestData.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }

        try ELFValidator.validate(url: url)
        let memory = GuestMemory(size: 16 * 1024 * 1024)
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        precondition(image.entryPoint == 0x400200)
        precondition(image.programHeaderCount == 2)

        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: image.entryPoint)
        let exit = try interpreter.run(maxInstructions: 32)
        precondition(exit == .exited(0), "Built-in Linux smoke guest did not exit successfully")
        let expectedUtsFields = [
            "Linux", "akatsubaki", "6.0.0-akatsubaki",
            "Kenran Buto", "x86_64", "localdomain"
        ]
        for (fieldIndex, field) in expectedUtsFields.enumerated() {
            let fieldBase = UInt64(0x401000 + fieldIndex * 65)
            for (byteIndex, expectedByte) in field.utf8.enumerated() {
                let address = fieldBase + UInt64(byteIndex)
                precondition(memory.readByte(offset: address) == expectedByte,
                             "uname field \\(fieldIndex) has incorrect content at byte \\(byteIndex)")
            }
            precondition(memory.readByte(offset: fieldBase + UInt64(field.utf8.count)) == 0,
                         "uname field \\(fieldIndex) is not NUL-terminated")
            precondition(memory.readByte(offset: fieldBase + 64) == 0,
                         "uname field \\(fieldIndex) does not preserve its 65-byte ABI width")
        }
        precondition(memory.readByte(offset: 0x400300) == 0x4B, "Runtime marker is missing from the RX segment")
        print("Built-in Linux smoke ELF validated, executed uname/write/exit, and respected guest W^X")
    }
#endif

    static func testInterpreterFallbackWhenAOTUnavailable() throws {
        let memory = GuestMemory(size: 4096)
        let code = Data([0xB8, 0x2A, 0x00, 0x00, 0x00, 0xF4]) // mov eax, 42; hlt
        precondition(memory.write(code, offset: 0))
        let aotExecutor = UnavailableAOTExecutorForNoJITTest()
        let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
        try interpreter.reset(entryPoint: 0)
        let exit = try interpreter.run(maxInstructions: 8)
        precondition(exit == .halted, "Interpreter did not run when AOT executable memory was unavailable")
        precondition(interpreter.registerValue(0) == 42, "No-JIT interpreter fallback produced the wrong result")
        precondition(aotExecutor.refreshCount == 1, "Interpreter did not refresh AOT availability before execution")
        precondition(aotExecutor.executeCount == 0, "AOT executor was invoked despite unavailable executable memory")
        print("No-JIT mode correctly fell back to the x86-64 interpreter")
    }

    static func main() throws {
        let transferMemory = GuestMemory(size: 4096)
        let transferPayload = Data([0x10, 0x20, 0x30, 0x40])
        precondition(transferMemory.write(transferPayload, offset: 0x100))
        var transferDestination = Data(count: 6)
        precondition(transferMemory.read(offset: 0x100, length: 4, into: &transferDestination, destinationOffset: 1))
        precondition(transferDestination == Data([0, 0x10, 0x20, 0x30, 0x40, 0]))
        precondition(!transferMemory.read(offset: 0x100, length: 4, into: &transferDestination, destinationOffset: 4))
        precondition(transferMemory.read(offset: 0x100, length: 0, into: &transferDestination, destinationOffset: 6))

        try testInterpreterFallbackWhenAOTUnavailable()
        testExecutePrefixPermissionBoundary()
        try testMoffsMemoryInstructions()
        try testStaticELFGuestTLS()
#if LINUX_RUNTIME_SMOKE_GUEST_TESTS
        try testBuiltInLinuxRuntimeSmokeGuest()
#endif
#if GUEST_MACHINE_TLS_TESTS
        try testStaticELFGuestTLSThroughGuestMachine()
#endif
        try testSignExtensionInstructions()
        try testByteImmediateInstructions()
        try testByteSwapInstructions()
        try testSSE2InterpreterFallback()
        try testRFlagsInstructions()
        try testDescriptorBoundELFSnapshot()
        try testRejectsNonRegularELFSnapshot()
        try testFailedPIERelocationClearsGuestMemory()
        try testRejectsUnsupportedStaticPIEDynamicMetadata()
        try testStaticPIERELR()
        if let smokePath = CommandLine.arguments.dropFirst().first {
            try testGeneratedSmokeELF(at: URL(fileURLWithPath: smokePath))
        }
        if let runtimeSmokePath = CommandLine.arguments.dropFirst(2).first {
            try testGeneratedRuntimeSmokeELF(at: URL(fileURLWithPath: runtimeSmokePath))
        }
        if let stdinSmokePath = CommandLine.arguments.dropFirst(3).first {
            try testGeneratedStdinSmokeELF(at: URL(fileURLWithPath: stdinSmokePath))
        }
        let (elfData, expectedOutput) = makeELF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".elf")
        try elfData.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        // Linux PROT_EXEC is independent of PROT_READ. Keep the test double
        // aligned with NativeGuestMemory.cpp and verify actual interpreter fetch.
        let executeOnlyMemory = GuestMemory(size: 4096)
        let executeOnlyCode = Data([0xB8, 0x2A, 0x00, 0x00, 0x00, 0xF4])
        precondition(executeOnlyMemory.write(executeOnlyCode, offset: 0))
        precondition(executeOnlyMemory.beginMapping())
        precondition(executeOnlyMemory.map(offset: 0, length: 4096, permissions: 4))
        precondition(executeOnlyMemory.readExecuteByte(offset: 0) == 0xB8)
        precondition(executeOnlyMemory.readByte(offset: 0) == nil)
        var executeOnlyPrefix = [UInt8](repeating: 0, count: 15)
        precondition(executeOnlyMemory.readPrefix(offset: 0, maximumLength: 15, into: &executeOnlyPrefix) == 15)
        let executeOnlyInterpreter = X86_64Interpreter(memory: executeOnlyMemory)
        try executeOnlyInterpreter.reset(entryPoint: 0)
        let executeOnlyExit = try executeOnlyInterpreter.run(maxInstructions: 4)
        precondition(executeOnlyExit == .halted)
        precondition(executeOnlyInterpreter.registerValue(0) == 42)

        let memory = GuestMemory(size: 16 * 1024 * 1024)
        precondition(memory.writeByte(0xA5, offset: memory.size - 1))
        precondition(memory.readByte(offset: memory.size - 1) == 0xA5)
        precondition(!memory.writeByte(0xA5, offset: memory.size))
        let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
        let stack = try LinuxProcessStackBuilder().build(
            executablePath: url.path,
            arguments: [],
            environment: ["PATH": "/bin"],
            memory: memory,
            entryPoint: image.entryPoint,
            programHeaders: .init(address: image.programHeaderAddress,
                                  entrySize: image.programHeaderEntrySize,
                                  count: image.programHeaderCount),
            maximumImageAddress: image.maximumGuestAddress,
            randomBytes: Data(repeating: 0xA5, count: 16)
        )

#if KENRAN_BUTO_AOT_TESTS
        let aotExecutor = KenranButoAOTExecutor()
        precondition(aotExecutor.refreshAvailability(), "ARM64 runner must provide executable memory")
        let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aotExecutor)
#else
        let interpreter = X86_64Interpreter(memory: memory)
#endif
        try interpreter.reset(entryPoint: image.entryPoint)
        try interpreter.setInitialStackPointer(stack.stackPointer)
        let (programBreak, overflow) = image.maximumGuestAddress.addingReportingOverflow(4095)
        precondition(!overflow)
        try interpreter.configureLinuxProcess(programBreak: programBreak & ~UInt64(4095),
                                               stackBase: stack.stackBase)
        let exit = try interpreter.run(maxInstructions: 64)
        precondition(exit == .exited(0), "Static ELF guest did not exit with status 0")
        precondition(EmulationLog.shared.messages.contains { $0.contains(expectedOutput) })
#if KENRAN_BUTO_AOT_TESTS
        precondition(aotExecutor.blocksExecuted > 0)
        print("STATIC_ELF_AOT blocks=\(aotExecutor.blocksExecuted) unsupported_syscall_side_exit=verified")
#endif
        let pieURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pie")
        try makePIE().write(to: pieURL)
        defer { try? FileManager.default.removeItem(at: pieURL) }
        let pieMemory = GuestMemory(size: 16 * 1024 * 1024)
        let pieImage = try ELF64Loader().load(pieURL, into: pieMemory, expectedArchitecture: .x86_64)
        precondition(pieImage.entryPoint == 0x400200)
        precondition(pieImage.programHeaderAddress == 0x400040)
        precondition(pieMemory.readUInt64(offset: 0x400600) == 0x400700)
        precondition(rejectsPIE(makePIE(includeDependency: true)))
        precondition(rejectsPIE(makePIE(relocationType: 1)))
        precondition(rejectsPIE(makePIE(loadAlignment: 8 * 1024 * 1024)))
        print("Static ET_EXEC execution and static PIE load-bias/relative-relocation checks passed")
    }
}
