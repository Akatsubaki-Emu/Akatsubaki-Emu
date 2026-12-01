import Foundation

#if os(Linux)
extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}
#endif

@main
struct ELFValidatorTests {
    enum ExpectedResult {
        case accepted
        case unsupportedDynamicImage
        case invalidProgramHeaderTable
    }

    static func put16(_ value: UInt16, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<2 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func put32(_ value: UInt32, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<4 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func put64(_ value: UInt64, _ offset: Int, _ bytes: inout [UInt8]) {
        for shift in 0..<8 { bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8)) }
    }

    static func makeImage(fileType: UInt16 = 3, includeNeeded: Bool = false,
                          includeFiniArraySize: Bool = false,
                          includeTextRelocations: Bool = false,
                          includeInterpreter: Bool = false) -> Data {
        var bytes = [UInt8](repeating: 0, count: 4096)
        bytes[0...6] = [0x7F, 0x45, 0x4C, 0x46, 2, 1, 1]
        put16(fileType, 16, &bytes)
        put16(62, 18, &bytes)
        put32(1, 20, &bytes)
        put64(0x200, 24, &bytes)
        put64(64, 32, &bytes)
        put16(64, 52, &bytes)
        put16(56, 54, &bytes)
        let hasDynamicSegment = fileType == 3
        let dynamicEntries: [(UInt64, UInt64)] = (includeNeeded ? [(1, 0)] : [])
            + (includeFiniArraySize ? [(28, 0)] : [])
            + (includeTextRelocations ? [(30, 0x4)] : [])
            + [(7, 0x500), (8, 24), (9, 24), (0, 0)]
        let count = UInt16((hasDynamicSegment ? 3 : 2) + (includeInterpreter ? 1 : 0))
        put16(count, 56, &bytes)

        let load = 64
        put32(1, load, &bytes)
        put32(7, load + 4, &bytes)
        put64(0, load + 8, &bytes)
        put64(0, load + 16, &bytes)
        put64(0, load + 24, &bytes)
        put64(4096, load + 32, &bytes)
        put64(4096, load + 40, &bytes)
        put64(4096, load + 48, &bytes)

        let phdr = load + 56
        put32(6, phdr, &bytes)
        put32(4, phdr + 4, &bytes)
        put64(64, phdr + 8, &bytes)
        put64(0x40, phdr + 16, &bytes)
        put64(0, phdr + 24, &bytes)
        put64(UInt64(count) * 56, phdr + 32, &bytes)
        put64(UInt64(count) * 56, phdr + 40, &bytes)
        put64(8, phdr + 48, &bytes)

        if hasDynamicSegment {
            let dynamic = load + 112
            put32(2, dynamic, &bytes)
            put32(6, dynamic + 4, &bytes)
            put64(0x400, dynamic + 8, &bytes)
            put64(0x400, dynamic + 16, &bytes)
            put64(0, dynamic + 24, &bytes)
            put64(UInt64(dynamicEntries.count * 16), dynamic + 32, &bytes)
            put64(UInt64(dynamicEntries.count * 16), dynamic + 40, &bytes)
            put64(8, dynamic + 48, &bytes)
            for (index, entry) in dynamicEntries.enumerated() {
                put64(entry.0, 0x400 + index * 16, &bytes)
                put64(entry.1, 0x408 + index * 16, &bytes)
            }
            put64(0x600, 0x500, &bytes)
        }

        if includeInterpreter {
            let interpreterIndex = hasDynamicSegment ? 3 : 2
            let interpreter = load + interpreterIndex * 56
            let name = Array("/lib64/ld-linux-x86-64.so.2\0".utf8)
            put32(3, interpreter, &bytes)
            put32(4, interpreter + 4, &bytes)
            put64(0x600, interpreter + 8, &bytes)
            put64(0x600, interpreter + 16, &bytes)
            put64(0, interpreter + 24, &bytes)
            put64(UInt64(name.count), interpreter + 32, &bytes)
            put64(UInt64(name.count), interpreter + 40, &bytes)
            put64(1, interpreter + 48, &bytes)
            bytes.replaceSubrange(0x600..<(0x600 + name.count), with: name)
        }
        return Data(bytes)
    }

    static func makeMalformedProgramHeaderTable() -> Data {
        var bytes = Array(makeImage())
        put64(UInt64(bytes.count - 8), 32, &bytes)
        return Data(bytes)
    }

    static func check(_ data: Data, expected: ExpectedResult, label: String) throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".elf")
        try data.write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }

        do {
            try ELFValidator.validate(url: url)
            if case .accepted = expected { return }
            preconditionFailure("\(label) should have been rejected")
        } catch let error as ELFValidator.ValidationError {
            switch (expected, error) {
            case (.unsupportedDynamicImage, .unsupportedDynamicImage),
                 (.invalidProgramHeaderTable, .invalidProgramHeaderTable):
                return
            case (.accepted, _):
                preconditionFailure("\(label) should be accepted, got \(error)")
            default:
                preconditionFailure("\(label) returned the wrong validation error: \(error)")
            }
        }
    }

    static func main() throws {
        try check(makeImage(fileType: 2), expected: .accepted, label: "static ET_EXEC")
        try check(makeImage(), expected: .accepted, label: "self-contained static PIE")
        try check(makeImage(includeNeeded: true), expected: .unsupportedDynamicImage, label: "DT_NEEDED image")
        try check(makeImage(includeFiniArraySize: true), expected: .unsupportedDynamicImage, label: "DT_FINI_ARRAYSZ image")
        try check(makeImage(includeTextRelocations: true), expected: .unsupportedDynamicImage, label: "DF_TEXTREL image")
        try check(makeImage(includeInterpreter: true), expected: .unsupportedDynamicImage, label: "PT_INTERP image")
        try check(makeMalformedProgramHeaderTable(), expected: .invalidProgramHeaderTable, label: "truncated program-header table")
        print("ELF validator static-only, dynamic-link rejection and malformed-header tests passed")
    }
}
