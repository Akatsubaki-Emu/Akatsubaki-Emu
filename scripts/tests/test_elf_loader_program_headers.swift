import Foundation

#if os(Linux)
extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}
#endif

enum VMConfiguration {
    enum Architecture { case x86_64, arm64, riscv64 }
}

final class GuestMemory {
    let size: UInt64
    private var bytes: [UInt8]
    private var permissionsEnabled = false
    private var pagePermissions: [UInt64: UInt8] = [:]
    init(size: UInt64) { self.size = size; bytes = [UInt8](repeating: 0, count: Int(size)) }
    func clear() {
        bytes = [UInt8](repeating: 0, count: Int(size))
        pagePermissions.removeAll(keepingCapacity: true)
        permissionsEnabled = false
    }
    func beginMapping() -> Bool {
        pagePermissions.removeAll(keepingCapacity: true)
        permissionsEnabled = true
        return true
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
        guard (first...last).allSatisfy({ pagePermissions[$0] != nil }) else { return false }
        for page in first...last { pagePermissions[page] = permissions }
        return true
    }
    func hasPermission(offset: UInt64, length: UInt64, required: UInt8) -> Bool {
        guard offset <= size, length <= size - offset else { return false }
        if !permissionsEnabled || length == 0 { return true }
        let first = offset / 4096
        let last = (offset + length - 1) / 4096
        for page in first...last where (pagePermissions[page] ?? 0) & required != required { return false }
        return true
    }
    func zero(offset: UInt64, length: UInt64) -> Bool {
        guard offset <= size, length <= size - offset else { return false }
        let start = Int(offset), end = start + Int(length)
        bytes.replaceSubrange(start..<end, with: repeatElement(0, count: end - start))
        return true
    }
    func write(_ data: Data, sourceRange: Range<Int>, offset: UInt64) -> Bool {
        guard sourceRange.lowerBound >= 0, sourceRange.upperBound <= data.count,
              sourceRange.lowerBound <= sourceRange.upperBound else { return false }
        return write(data.subdata(in: sourceRange), offset: offset)
    }
    func write(_ data: Data, offset: UInt64) -> Bool {
        guard offset <= size, UInt64(data.count) <= size - offset else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
        return true
    }
    func writeUInt64(_ value: UInt64, offset: UInt64) -> Bool {
        guard offset <= size, 8 <= size - offset else { return false }
        for shift in 0..<8 {
            bytes[Int(offset) + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8))
        }
        return true
    }

    func readUInt64(offset: UInt64) -> UInt64? {
        guard offset <= size, 8 <= size - offset else { return nil }
        var value: UInt64 = 0
        for shift in 0..<8 { value |= UInt64(bytes[Int(offset) + shift]) << (shift * 8) }
        return value
    }
    func readByte(offset: UInt64) -> UInt8? {
        guard offset < size else { return nil }
        return bytes[Int(offset)]
    }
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

@main
struct ELFProgramHeaderTests {
    static func put16(_ value: UInt16, _ offset: Int, _ bytes: inout [UInt8]) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
    static func put32(_ value: UInt32, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<4 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }
    static func put64(_ value: UInt64, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<8 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }
    static func makeELF(phdrAddress: UInt64 = 0x400040, phdrOffset: UInt64 = 64,
                        phdrFileSize: UInt64 = 112, phdrMemorySize: UInt64 = 112,
                        includePHDR: Bool = true, loadFlags: UInt32 = 5,
                        loadMemorySize: UInt64 = 4096) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0] = 0x7F; bytes[1] = 0x45; bytes[2] = 0x4C; bytes[3] = 0x46
        bytes[4] = 2; bytes[5] = 1; bytes[6] = 1
        put16(2, 16, &bytes); put16(62, 18, &bytes); put32(1, 20, &bytes)
        put64(0x400200, 24, &bytes); put64(64, 32, &bytes)
        put16(64, 52, &bytes); put16(56, 54, &bytes)
        put16(includePHDR ? 2 : 1, 56, &bytes)
        let load = 64
        put32(1, load, &bytes); put32(loadFlags, load + 4, &bytes)
        put64(0, load + 8, &bytes); put64(0x400000, load + 16, &bytes)
        put64(0, load + 24, &bytes); put64(4096, load + 32, &bytes)
        put64(loadMemorySize, load + 40, &bytes); put64(4096, load + 48, &bytes)
        if includePHDR {
            let phdr = load + 56
            put32(6, phdr, &bytes); put32(4, phdr + 4, &bytes)
            put64(phdrOffset, phdr + 8, &bytes); put64(phdrAddress, phdr + 16, &bytes)
            put64(0, phdr + 24, &bytes); put64(phdrFileSize, phdr + 32, &bytes)
            put64(phdrMemorySize, phdr + 40, &bytes); put64(8, phdr + 48, &bytes)
        }
        bytes[0x200] = 0xC3
        return Data(bytes)
    }
    static func makeELFWithExtraProgramHeader(type: UInt32 = 7,
                                                offset: UInt64 = 0x300,
                                                address: UInt64 = 0x400300,
                                                fileSize: UInt64 = 16,
                                                memorySize: UInt64 = 32,
                                                alignment: UInt64 = 16,
                                                loadFlags: UInt32 = 5,
                                                loadMemorySize: UInt64 = 4096) -> Data {
        var bytes = [UInt8](makeELF(phdrFileSize: 168, phdrMemorySize: 168,
                                    loadFlags: loadFlags, loadMemorySize: loadMemorySize))
        put16(3, 56, &bytes)
        let header = 64 + 2 * 56
        put32(type, header, &bytes)
        put32(4, header + 4, &bytes)
        put64(offset, header + 8, &bytes)
        put64(address, header + 16, &bytes)
        put64(0, header + 24, &bytes)
        put64(fileSize, header + 32, &bytes)
        put64(memorySize, header + 40, &bytes)
        put64(alignment, header + 48, &bytes)
        for index in 0..<16 { bytes[0x300 + index] = UInt8(index + 1) }
        return Data(bytes)
    }
    static func makePIEWithRELR(bitmapWithoutBase: Bool = false) -> Data {
        var bytes = [UInt8](makeELF(phdrFileSize: 168, phdrMemorySize: 168))
        put16(3, 16, &bytes) // ET_DYN
        put64(0x200, 24, &bytes)
        put64(0, 64 + 16, &bytes) // PT_LOAD virtual address
        put64(0x40, 64 + 56 + 16, &bytes) // PT_PHDR virtual address
        put16(3, 56, &bytes)
        let dynamic = 64 + 112
        put32(2, dynamic, &bytes) // PT_DYNAMIC
        put32(6, dynamic + 4, &bytes)
        put64(0x300, dynamic + 8, &bytes)
        put64(0x300, dynamic + 16, &bytes)
        put64(0, dynamic + 24, &bytes)
        put64(64, dynamic + 32, &bytes)
        put64(64, dynamic + 40, &bytes)
        put64(8, dynamic + 48, &bytes)
        put64(36, 0x300, &bytes); put64(0x380, 0x308, &bytes) // DT_RELR
        put64(35, 0x310, &bytes); put64(16, 0x318, &bytes) // DT_RELRSZ
        put64(37, 0x320, &bytes); put64(8, 0x328, &bytes) // DT_RELRENT
        put64(0, 0x330, &bytes); put64(0, 0x338, &bytes) // DT_NULL
        put64(bitmapWithoutBase ? 3 : 0x3A0, 0x380, &bytes)
        put64(3, 0x388, &bytes) // bitmap relocates the next word
        put64(0x1234, 0x3A0, &bytes)
        put64(0x2345, 0x3A8, &bytes)
        return Data(bytes)
    }
    static func makeELFWithWriteAndExecuteOnlyLoads() -> Data {
        var bytes = [UInt8](makeELF(phdrFileSize: 168, phdrMemorySize: 168, loadFlags: 2))
        put16(3, 56, &bytes)
        put64(0x401000, 24, &bytes)

        // A second, execute-only PT_LOAD supplies the entry point. The first
        // PT_LOAD is writable-only and must still be readable on x86-64.
        let load = 64 + 2 * 56
        put32(1, load, &bytes)
        put32(1, load + 4, &bytes)
        put64(0, load + 8, &bytes)
        put64(0x401000, load + 16, &bytes)
        put64(0, load + 24, &bytes)
        put64(0, load + 32, &bytes)
        put64(4096, load + 40, &bytes)
        put64(4096, load + 48, &bytes)
        return Data(bytes)
    }

    static var loadCount = 0
    static func load(_ data: Data) throws -> (ELF64Loader.Image, GuestMemory) {
        loadCount += 1
        let fixture = loadCount
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".elf")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let memory = GuestMemory(size: 8 * 1024 * 1024)
        do {
            let image = try ELF64Loader().load(url, into: memory, expectedArchitecture: .x86_64)
            FileHandle.standardError.write(Data("ELF loader fixture #\(fixture) loaded\n".utf8))
            return (image, memory)
        } catch {
            FileHandle.standardError.write(Data("ELF loader fixture #\(fixture) failed: \(error)\n".utf8))
            throw error
        }
    }
    static func main() throws {
        // DT_RELR direct entries and bitmap entries both add the PIE load bias.
        let (relrImage, relrMemory) = try load(makePIEWithRELR())
        precondition(relrImage.entryPoint == 0x400200)
        precondition(relrMemory.readUInt64(offset: 0x4003A0) == 0x401234)
        precondition(relrMemory.readUInt64(offset: 0x4003A8) == 0x402345)
        do {
            _ = try load(makePIEWithRELR(bitmapWithoutBase: true))
            preconditionFailure("A DT_RELR bitmap without a preceding direct base was accepted")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}
        // x86-64 present pages are readable even when PF_R is clear.
        let (accessImage, accessMemory) = try load(makeELFWithWriteAndExecuteOnlyLoads())
        precondition(accessImage.entryPoint == 0x401000)
        precondition(accessMemory.readByte(offset: accessImage.entryPoint) == 0,
                     "The executable PT_LOAD zero-filled tail was not initialised")
        precondition(accessMemory.hasPermission(offset: 0x400200, length: 1, required: 0x1),
                     "PF_W-only PT_LOAD was incorrectly made unreadable")
        precondition(accessMemory.hasPermission(offset: 0x400200, length: 1, required: 0x2))
        precondition(!accessMemory.hasPermission(offset: 0x400200, length: 1, required: 0x4))
        precondition(accessMemory.hasPermission(offset: 0x401000, length: 1, required: 0x1),
                     "PF_X-only PT_LOAD was incorrectly made unreadable")
        precondition(!accessMemory.hasPermission(offset: 0x401000, length: 1, required: 0x2))
        precondition(accessMemory.hasPermission(offset: 0x401000, length: 1, required: 0x4))

        let (valid, validMemory) = try load(makeELF())
        precondition(valid.programHeaderAddress == 0x400040)
        precondition(valid.entryPoint == 0x400200)
        precondition(validMemory.hasPermission(offset: valid.entryPoint, length: 1, required: 0x5))
        precondition(!validMemory.hasPermission(offset: valid.entryPoint, length: 1, required: 0x2))
        do {
            _ = try load(makeELF(loadFlags: 4))
            preconditionFailure("An entry point in a non-executable PT_LOAD was accepted")
        } catch ELF64Loader.LoadError.invalidSegment {}
        let (fallback, _) = try load(makeELF(includePHDR: false))
        precondition(fallback.programHeaderAddress == 0x400040)
        do {
            _ = try load(makeELF(phdrAddress: 0x400100))
            preconditionFailure("Mismatched PT_PHDR virtual address was accepted")
        } catch ELF64Loader.LoadError.programHeadersNotMapped {}
        do {
            _ = try load(makeELF(phdrOffset: 128))
            preconditionFailure("Mismatched PT_PHDR file offset was accepted")
        } catch ELF64Loader.LoadError.invalidProgramHeaderTable {}
        do {
            _ = try load(makeELF(phdrFileSize: 56))
            preconditionFailure("Truncated PT_PHDR table size was accepted")
        } catch ELF64Loader.LoadError.invalidProgramHeaderTable {}
        do {
            _ = try load(makeELF(phdrMemorySize: 56))
            preconditionFailure("Truncated PT_PHDR memory size was accepted")
        } catch ELF64Loader.LoadError.invalidProgramHeaderTable {}
        // PT_GNU_RELRO is applied only after relocations and TLS setup. A writable
        // PT_LOAD prefix before the declared start remains writable when the
        // RELRO interval begins in the middle of a guest page.
        let (_, relroMemory) = try load(makeELFWithExtraProgramHeader(
            type: 0x6474E552, offset: 0x800, address: 0x400800,
            fileSize: 0x800, memorySize: 0x1800, alignment: 1,
            loadFlags: 7, loadMemorySize: 0x3000
        ))
        precondition(relroMemory.hasPermission(offset: 0x400200, length: 1, required: 0x5))
        precondition(relroMemory.hasPermission(offset: 0x400200, length: 1, required: 0x2),
                     "PT_GNU_RELRO removed write permission from live data before its declared start")
        precondition(relroMemory.hasPermission(offset: 0x401000, length: 1, required: 0x1),
                     "PT_GNU_RELRO removed read permission from the complete interior page")
        precondition(!relroMemory.hasPermission(offset: 0x401000, length: 1, required: 0x2),
                     "PT_GNU_RELRO did not remove write permission from the complete interior page")
        precondition(!relroMemory.hasPermission(offset: 0x401000, length: 1, required: 0x4),
                     "PT_GNU_RELRO did not remove execute permission from its read-only page")
        precondition(relroMemory.hasPermission(offset: 0x402000, length: 1, required: 0x2),
                     "PT_GNU_RELRO protected the partial trailing page")

        // A read/execute-only PT_LOAD prefix sharing a page with GNU_RELRO
        // must retain execute permission; protection must not make live code NX.
        let (_, executablePrefixMemory) = try load(makeELFWithExtraProgramHeader(
            type: 0x6474E552, offset: 0x800, address: 0x400800,
            fileSize: 0x800, memorySize: 0x1800, alignment: 1,
            loadFlags: 5, loadMemorySize: 0x3000
        ))
        precondition(executablePrefixMemory.hasPermission(offset: 0x400200, length: 1, required: 0x5),
                     "PT_GNU_RELRO removed execute permission from live code before its declared start")
        precondition(!executablePrefixMemory.hasPermission(offset: 0x400200, length: 1, required: 0x2),
                     "Read/execute prefix unexpectedly gained write permission")
        precondition(executablePrefixMemory.hasPermission(offset: 0x401000, length: 1, required: 0x1),
                     "PT_GNU_RELRO removed read permission from the complete interior page")
        precondition(!executablePrefixMemory.hasPermission(offset: 0x401000, length: 1, required: 0x2),
                     "PT_GNU_RELRO did not remove write permission from the complete interior page")
        precondition(!executablePrefixMemory.hasPermission(offset: 0x401000, length: 1, required: 0x4),
                     "PT_GNU_RELRO did not remove execute permission from its read-only page")

        do {
            _ = try load(makeELFWithExtraProgramHeader(
                type: 0x6474E552, offset: 0x800, address: 0x500800,
                fileSize: 0x800, memorySize: 0x800, alignment: 1,
                loadFlags: 7, loadMemorySize: 0x3000
            ))
            preconditionFailure("PT_GNU_RELRO outside PT_LOAD was accepted")
        } catch ELF64Loader.LoadError.invalidSegment {}

        // A static PT_TLS template may be present inside a mapped PT_LOAD segment.
        // Verify the actual variant-II block, file template, zero-filled BSS,
        // TCB self pointers, DTV and stack-canary alignment, not just acceptance.
        let (withTLS, tlsMemory) = try load(makeELFWithExtraProgramHeader())
        precondition(withTLS.entryPoint == 0x400200)
        guard let fsBase = withTLS.initialFSBase else {
            preconditionFailure("A valid static PT_TLS image did not receive an initial FS base")
        }
        let tlsBase = fsBase - 32 // 16 file bytes + 16 zero-filled bytes, aligned to 16.
        precondition(fsBase & 0xF == 0)
        for index in 0..<16 {
            precondition(tlsMemory.readByte(offset: tlsBase + UInt64(index)) == UInt8(index + 1),
                         "The PT_TLS initialisation image was not copied to the TLS block")
        }
        for index in 16..<32 {
            precondition(tlsMemory.readByte(offset: tlsBase + UInt64(index)) == 0,
                         "The PT_TLS .tbss tail was not zero-initialised")
        }
        let dtv = fsBase + 0x100
        precondition(tlsMemory.readUInt64(offset: fsBase) == fsBase,
                     "The x86-64 TCB self pointer is invalid")
        precondition(tlsMemory.readUInt64(offset: fsBase + 8) == dtv,
                     "The x86-64 TCB does not point to DTV[0]")
        precondition(tlsMemory.readUInt64(offset: fsBase + 16) == fsBase,
                     "The x86-64 TCB thread pointer is invalid")
        precondition(tlsMemory.readUInt64(offset: fsBase + 24) == 0)
        precondition(tlsMemory.readUInt64(offset: fsBase + 32) == 0)
        guard let stackGuard = tlsMemory.readUInt64(offset: fsBase + 40),
              tlsMemory.readUInt64(offset: fsBase + 48) != nil else {
            preconditionFailure("The x86-64 TCB guard fields were not initialised")
        }
        precondition(stackGuard & 0xFF == 0, "The x86-64 stack guard is not terminator-aligned")
        precondition(tlsMemory.readUInt64(offset: dtv - 8) == 2,
                     "The DTV length does not describe the main TLS module")
        precondition(tlsMemory.readUInt64(offset: dtv) == 1,
                     "The DTV generation was not initialised")
        precondition(tlsMemory.readUInt64(offset: dtv + 8) == tlsBase,
                     "The DTV main-module entry does not point to the TLS block")

        let (bssTLS, bssTLSMemory) = try load(
            makeELFWithExtraProgramHeader(fileSize: 0, memorySize: 32, alignment: 1)
        )
        precondition(bssTLS.entryPoint == 0x400200)
        guard let bssFSBase = bssTLS.initialFSBase else {
            preconditionFailure("A BSS-only PT_TLS image did not receive an initial FS base")
        }
        let bssTLSBase = bssFSBase - 32
        for index in 0..<32 {
            precondition(bssTLSMemory.readByte(offset: bssTLSBase + UInt64(index)) == 0,
                         "A BSS-only PT_TLS block was not zero-initialised")
        }

        do {
            _ = try load(makeELFWithExtraProgramHeader(alignment: 3))
            preconditionFailure("A non-power-of-two PT_TLS alignment was accepted")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}
        do {
            _ = try load(makeELFWithExtraProgramHeader(address: 0x400301))
            preconditionFailure("A non-congruent PT_TLS file/virtual address was accepted")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}
        do {
            _ = try load(makeELFWithExtraProgramHeader(address: 0x401000))
            preconditionFailure("A PT_TLS template outside PT_LOAD was accepted")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}
        do {
            _ = try load(makeELFWithExtraProgramHeader(fileSize: 64, memorySize: 32))
            preconditionFailure("A PT_TLS file size larger than its memory size was accepted")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}
        do {
            _ = try load(makeELFWithExtraProgramHeader(type: 3))
            preconditionFailure("PT_INTERP was accepted by the static ELF loader")
        } catch ELF64Loader.LoadError.unsupportedDynamicImage {}

        print("ELF PT_PHDR, PT_TLS, PT_GNU_RELRO metadata, permission and fallback tests passed")
    }
}
