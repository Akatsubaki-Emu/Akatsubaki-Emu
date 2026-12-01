import Foundation

enum ELFValidator {
    enum ValidationError: LocalizedError {
        case notELF
        case not64Bit
        case notX86_64
        case unsupportedFileType
        case unsupportedDynamicImage
        case invalidProgramHeaderTable
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notELF: return "The selected file is not an ELF executable."
            case .not64Bit: return "Only 64-bit ELF executables are supported."
            case .notX86_64: return "Only x86-64 ELF executables are currently supported."
            case .unsupportedFileType: return "Only ET_EXEC and self-contained static PIE ELF images are supported; dynamic linking is not implemented."
            case .unsupportedDynamicImage: return "Dynamic interpreters and shared-library dependencies are not supported by the static ELF runtime."
            case .invalidProgramHeaderTable: return "The ELF program-header table is truncated or invalid."
            case .tooLarge: return "The selected ELF executable exceeds the 512 MiB inspection limit."
            }
        }
    }

    static let maximumFileSize = 512 * 1024 * 1024
    private static let maximumDynamicSectionSize: UInt64 = 16 * 1024 * 1024
    // Keep this set aligned with ELF64Loader's deliberately supported static-PIE tags.
    private static let unsupportedDynamicTags: Set<UInt64> = [1, 2, 12, 13, 17, 18, 19, 20, 22, 23, 25, 26, 27, 28, 32, 33]

    private static func u16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 2 else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func u32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 4 else { return nil }
        return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    private static func u64(_ data: Data, at offset: Int) -> UInt64? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 8 else { return nil }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(data[offset + index]) << (index * 8) }
        return value
    }

    private static func validateStaticLinkage(
        handle: FileHandle,
        fileSize: UInt64,
        fileType: UInt16,
        programHeaderOffset: UInt64,
        programHeaderEntrySize: UInt16,
        programHeaderCount: UInt16
    ) throws {
        guard programHeaderCount > 0,
              programHeaderEntrySize >= 56,
              programHeaderOffset <= fileSize,
              programHeaderOffset <= UInt64(Int.max) else {
            throw ValidationError.invalidProgramHeaderTable
        }
        let (tableSize, tableOverflow) = UInt64(programHeaderEntrySize)
            .multipliedReportingOverflow(by: UInt64(programHeaderCount))
        guard !tableOverflow,
              tableSize <= fileSize - programHeaderOffset,
              tableSize <= UInt64(Int.max) else {
            throw ValidationError.invalidProgramHeaderTable
        }

        try handle.seek(toOffset: programHeaderOffset)
        let table = try handle.read(upToCount: Int(tableSize)) ?? Data()
        guard table.count == Int(tableSize) else { throw ValidationError.invalidProgramHeaderTable }

        var foundDynamicSegment = false
        let entrySize = Int(programHeaderEntrySize)
        for index in 0..<Int(programHeaderCount) {
            let base = index * entrySize
            guard let type = u32(table, at: base) else {
                throw ValidationError.invalidProgramHeaderTable
            }
            if type == 3 { // PT_INTERP
                throw ValidationError.unsupportedDynamicImage
            }
            guard type == 2 else { continue } // PT_DYNAMIC
            guard fileType == 3, !foundDynamicSegment,
                  let fileOffset = u64(table, at: base + 8),
                  let fileBytes = u64(table, at: base + 32),
                  let memoryBytes = u64(table, at: base + 40),
                  fileBytes > 0, fileBytes % 16 == 0,
                  fileBytes <= Self.maximumDynamicSectionSize,
                  memoryBytes >= fileBytes,
                  fileOffset <= fileSize,
                  fileBytes <= fileSize - fileOffset,
                  fileOffset <= UInt64(Int.max), fileBytes <= UInt64(Int.max) else {
                throw ValidationError.unsupportedDynamicImage
            }
            foundDynamicSegment = true
            try handle.seek(toOffset: fileOffset)
            let dynamicData = try handle.read(upToCount: Int(fileBytes)) ?? Data()
            guard dynamicData.count == Int(fileBytes) else {
                throw ValidationError.unsupportedDynamicImage
            }

            var foundTerminator = false
            for dynamicOffset in stride(from: 0, to: dynamicData.count, by: 16) {
                guard let tag = u64(dynamicData, at: dynamicOffset),
                      let value = u64(dynamicData, at: dynamicOffset + 8) else {
                    throw ValidationError.unsupportedDynamicImage
                }
                if tag == 0 {
                    foundTerminator = true
                    break
                }
                // DT_FLAGS / DF_TEXTREL requires text-page permission changes
                // that this static-only preflight and runtime do not implement.
                if tag == 30 && (value & 0x4) != 0 {
                    throw ValidationError.unsupportedDynamicImage
                }
                if Self.unsupportedDynamicTags.contains(tag) {
                    throw ValidationError.unsupportedDynamicImage
                }
            }
            guard foundTerminator else { throw ValidationError.unsupportedDynamicImage }
        }
    }

    static func validate(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let fileSize = values.fileSize, fileSize >= 64 else {
            throw ValidationError.notELF
        }
        guard fileSize <= Self.maximumFileSize else { throw ValidationError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        let data = try handle.read(upToCount: 64) ?? Data()
        guard data.count >= 64 else { throw ValidationError.notELF }

        guard data[0] == 0x7F, data[1] == 0x45, data[2] == 0x4C, data[3] == 0x46 else {
            throw ValidationError.notELF
        }
        guard data[4] == 2 else { throw ValidationError.not64Bit }
        guard data[5] == 1, data[6] == 1 else { throw ValidationError.notELF }

        guard let fileType = u16(data, at: 16),
              fileType == 2 || fileType == 3 else {
            throw ValidationError.unsupportedFileType
        }
        guard let machine = u16(data, at: 18), machine == 62 else {
            throw ValidationError.notX86_64
        }
        guard u32(data, at: 20) == 1,
              let headerSize = u16(data, at: 52), headerSize >= 64,
              let programHeaderOffset = u64(data, at: 32),
              let programHeaderEntrySize = u16(data, at: 54),
              let programHeaderCount = u16(data, at: 56) else {
            throw ValidationError.invalidProgramHeaderTable
        }

        try validateStaticLinkage(
            handle: handle,
            fileSize: UInt64(fileSize),
            fileType: fileType,
            programHeaderOffset: programHeaderOffset,
            programHeaderEntrySize: programHeaderEntrySize,
            programHeaderCount: programHeaderCount
        )
    }
}
