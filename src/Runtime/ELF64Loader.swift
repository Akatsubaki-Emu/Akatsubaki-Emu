import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Loads ELF64 ET_EXEC images and self-contained ET_DYN static PIE images.
/// PIE support is limited to bounded R_X86_64_RELATIVE RELA and packed DT_RELR relocations; dynamic linking is not implemented.
final class ELF64Loader {
    private typealias LoadSegmentMapping = (virtualAddress: UInt64, fileOffset: UInt64, fileSize: UInt64, memorySize: UInt64)
    private static let pageSize: UInt64 = 4096

    struct Segment {
        let guestAddress: UInt64
        let fileSize: UInt64
        let memorySize: UInt64
        let flags: UInt32
    }

    struct Image {
        let entryPoint: UInt64
        let machine: UInt16
        let segments: [Segment]
        let loadedByteCount: UInt64
        let programHeaderAddress: UInt64
        let programHeaderEntrySize: UInt16
        let programHeaderCount: UInt16
        let maximumGuestAddress: UInt64
        /// Initial x86-64 thread pointer for a bounded static PT_TLS image.
        let initialFSBase: UInt64?
    }

    enum LoadError: LocalizedError {
        case unreadable, invalidMagic, unsupportedClassOrEndian
        case truncatedHeader, invalidProgramHeaderTable, noLoadableSegments
        case invalidSegment, segmentOutsideGuestMemory, memoryMappingFailed, unsupportedMachine(UInt16)
        case unsupportedFileType(UInt16), unsupportedDynamicImage, programHeadersNotMapped, fileTooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: return "The ELF image could not be read."
            case .fileTooLarge: return "The ELF image exceeds the 512 MiB inspection limit."
            case .invalidMagic: return "The file is not an ELF image."
            case .unsupportedClassOrEndian: return "Only little-endian ELF64 images are supported."
            case .truncatedHeader: return "The ELF64 header is truncated or invalid."
            case .invalidProgramHeaderTable: return "The ELF program-header table is outside the file."
            case .noLoadableSegments: return "The ELF image contains no loadable segments."
            case .invalidSegment: return "An ELF load segment has invalid file or memory sizes."
            case .segmentOutsideGuestMemory: return "An ELF load segment does not fit in guest memory."
            case .memoryMappingFailed: return "ELF load-segment page permissions could not be installed."
            case .unsupportedMachine(let machine): return "Unsupported ELF machine type: \(machine)."
            case .unsupportedFileType(let type): return "Unsupported ELF file type: \(type). Only ET_EXEC and self-contained static ET_DYN images are supported."
            case .unsupportedDynamicImage: return "Dynamic interpreters, dependencies, dynamic TLS and non-relative relocations are not supported."
            case .programHeadersNotMapped: return "The ELF program-header table is not mapped inside a loadable segment."
            }
        }
    }

    /// A descriptor-bound, size-limited snapshot of a regular executable file.
    /// Reads use positional I/O so path replacement and shared file offsets cannot
    /// redirect the bytes after the initial metadata check.
    final class OpenedFileSnapshot {
        private let descriptor: Int32
        let byteCount: Int

        init(url: URL) throws {
            let openedDescriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return open(path, O_RDONLY | O_CLOEXEC)
            }
            guard openedDescriptor >= 0 else { throw LoadError.unreadable }

            var metadata = stat()
            guard fstat(openedDescriptor, &metadata) == 0,
                  (metadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                  metadata.st_size >= 0 else {
                _ = close(openedDescriptor)
                throw LoadError.unreadable
            }

            let length = UInt64(metadata.st_size)
            guard length <= 512 * 1024 * 1024, length <= UInt64(Int.max) else {
                _ = close(openedDescriptor)
                throw LoadError.fileTooLarge
            }

            descriptor = openedDescriptor
            byteCount = Int(length)
        }

        func read() throws -> Data {
            var snapshot = Data(count: byteCount)
            let complete = snapshot.withUnsafeMutableBytes { destination -> Bool in
                guard let base = destination.baseAddress else { return byteCount == 0 }
                var position = 0
                while position < byteCount {
                    let amount = min(1_048_576, byteCount - position)
                    let result = pread(descriptor, base.advanced(by: position),
                                       amount, off_t(position))
                    if result < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    guard result > 0 else { return false }
                    position += result
                }
                return true
            }
            guard complete else { throw LoadError.unreadable }

            var finalMetadata = stat()
            guard fstat(descriptor, &finalMetadata) == 0,
                  finalMetadata.st_size >= 0,
                  UInt64(finalMetadata.st_size) == UInt64(byteCount) else {
                throw LoadError.unreadable
            }
            return snapshot
        }

        deinit { _ = close(descriptor) }
    }

    func load(_ url: URL, into memory: GuestMemory,
              expectedArchitecture: VMConfiguration.Architecture) throws -> Image {
        // Once the old address space is cleared, any later write, relocation or
        // permission-mapping failure must not leave a partial guest image behind.
        var didClearGuestMemory = false
        var didCommitGuestMemory = false
        defer {
            if didClearGuestMemory && !didCommitGuestMemory {
                memory.clear()
            }
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Capture the size and bytes through one already-open descriptor. A path
        // replacement between metadata lookup and Data(contentsOf:) must not swap
        // the executable after validation has begun.
        let data = try OpenedFileSnapshot(url: url).read()
        func traceInvalidSegment(_ detail: String) {
            FileHandle.standardError.write(Data(("ELF64Loader invalidSegment: " + detail + "\n").utf8))
        }

        guard data.count >= 64, data[0] == 0x7F, data[1] == 0x45,
              data[2] == 0x4C, data[3] == 0x46 else { throw LoadError.invalidMagic }
        guard data[4] == 2, data[5] == 1, data[6] == 1 else { throw LoadError.unsupportedClassOrEndian }

        guard let fileType = u16(data, 16), let machine = u16(data, 18),
              let entry = u64(data, 24), let phoff = u64(data, 32),
              let version = u32(data, 20),
              let ehsize = u16(data, 52), let phentsize = u16(data, 54),
              let phnum = u16(data, 56), version == 1, ehsize >= 64, phentsize >= 56 else {
            throw LoadError.truncatedHeader
        }
        guard fileType == 2 || fileType == 3 else {
            throw LoadError.unsupportedFileType(fileType)
        }
        let loadBias: UInt64 = fileType == 3 ? 0x400000 : 0

        let expectedMachine: UInt16
        switch expectedArchitecture {
        case .x86_64: expectedMachine = 62
        case .arm64: expectedMachine = 183
        case .riscv64: expectedMachine = 243
        }
        guard machine == expectedMachine else { throw LoadError.unsupportedMachine(machine) }

        guard phoff <= UInt64(data.count), phoff <= UInt64(Int.max) else {
            throw LoadError.invalidProgramHeaderTable
        }
        let tableOffset = Int(phoff)
        let entrySize = Int(phentsize)
        let entryCount = Int(phnum)
        let programHeaderTableSize = UInt64(entrySize) * UInt64(entryCount)
        guard entryCount == 0 || entrySize <= (data.count - tableOffset) / entryCount else {
            throw LoadError.invalidProgramHeaderTable
        }

        var segments: [Segment] = []
        var pending: [(Segment, Int)] = []
        var rawLoadSegments: [LoadSegmentMapping] = []
        var dynamicSegment: (virtualAddress: UInt64, fileOffset: UInt64, fileSize: UInt64, memorySize: UInt64)?
        var relroSegment: (virtualAddress: UInt64, fileOffset: UInt64, fileSize: UInt64, memorySize: UInt64)?
        var tlsSegment: (virtualAddress: UInt64, fileOffset: UInt64, fileSize: UInt64, memorySize: UInt64, alignment: UInt64)?
        var total: UInt64 = 0
        var mappedProgramHeaderAddress: UInt64?
        var declaredProgramHeaderAddress: UInt64?
        for index in 0..<entryCount {
            let base = tableOffset + index * entrySize
            guard let type = u32(data, base), let flags = u32(data, base + 4),
                  let fileOffset = u64(data, base + 8), let virtualAddress = u64(data, base + 16),
                  let fileSize = u64(data, base + 32), let memorySize = u64(data, base + 40) else {
                throw LoadError.invalidProgramHeaderTable
            }
            if type == 6 {
                guard fileOffset == phoff,
                      fileOffset <= UInt64(data.count),
                      fileSize >= programHeaderTableSize,
                      fileSize <= UInt64(data.count) - fileOffset,
                      memorySize >= fileSize,
                      declaredProgramHeaderAddress == nil else {
                    throw LoadError.invalidProgramHeaderTable
                }
                let (biasedAddress, biasOverflow) = virtualAddress.addingReportingOverflow(loadBias)
                guard !biasOverflow else { throw LoadError.invalidProgramHeaderTable }
                declaredProgramHeaderAddress = biasedAddress
                continue
            }
            if type == 2 {
                guard fileType == 3, dynamicSegment == nil,
                      fileOffset <= UInt64(data.count),
                      fileSize > 0, fileSize <= UInt64(data.count) - fileOffset,
                      fileSize % 16 == 0, fileSize <= 16 * 1024 * 1024,
                      memorySize >= fileSize else {
                    throw LoadError.unsupportedDynamicImage
                }
                dynamicSegment = (virtualAddress: virtualAddress, fileOffset: fileOffset,
                                  fileSize: fileSize, memorySize: memorySize)
                continue
            }
            if type == 7 {
                let alignment = u64(data, base + 48) ?? 0
                guard tlsSegment == nil,
                      fileSize <= memorySize,
                      fileOffset <= UInt64(data.count),
                      fileSize <= UInt64(data.count) - fileOffset,
                      fileSize <= 16 * 1024 * 1024,
                      memorySize <= 16 * 1024 * 1024,
                      virtualAddress <= UInt64.max - memorySize,
                      alignment <= 16 * 1024 * 1024,
                      alignment <= 1 || (
                        alignment & (alignment - 1) == 0
                        && virtualAddress % alignment == fileOffset % alignment
                      ) else {
                    throw LoadError.unsupportedDynamicImage
                }
                // PT_TLS must describe a template already covered by PT_LOAD.
                // The static main-module template is copied into a private TLS block
                // and paired with a bounded x86-64 TCB/DTV after segment mapping.
                tlsSegment = (virtualAddress: virtualAddress, fileOffset: fileOffset,
                              fileSize: fileSize, memorySize: memorySize, alignment: alignment)
                continue
            }
            if type == 0x6474E552 { // PT_GNU_RELRO
                let (_, endOverflow) = virtualAddress.addingReportingOverflow(memorySize)
                guard relroSegment == nil, memorySize > 0, fileSize <= memorySize,
                      fileOffset <= UInt64(data.count),
                      fileSize <= UInt64(data.count) - fileOffset,
                      memorySize <= 16 * 1024 * 1024, !endOverflow else {
                    throw LoadError.invalidSegment
                }
                relroSegment = (virtualAddress: virtualAddress, fileOffset: fileOffset,
                                fileSize: fileSize, memorySize: memorySize)
                continue
            }
            if type == 3 {
                throw LoadError.unsupportedDynamicImage
            }
            guard type == 1 else { continue }
            guard memorySize > 0, fileSize <= memorySize, fileOffset <= UInt64(data.count),
                  fileSize <= UInt64(data.count) - fileOffset else {
                traceInvalidSegment("PT_LOAD[" + String(index) + "] sizes offset=" + String(fileOffset) + " filesz=" + String(fileSize) + " memsz=" + String(memorySize))
                throw LoadError.invalidSegment
            }
            if phoff >= fileOffset {
                let offsetInSegment = phoff - fileOffset
                if offsetInSegment <= fileSize && programHeaderTableSize <= fileSize - offsetInSegment {
                    guard virtualAddress <= UInt64.max - offsetInSegment else { throw LoadError.invalidSegment }
                    let (virtualMapping, mappingOverflow) = virtualAddress.addingReportingOverflow(offsetInSegment)
                    let (mappedAddress, biasOverflow) = virtualMapping.addingReportingOverflow(loadBias)
                    guard !mappingOverflow, !biasOverflow else { throw LoadError.invalidProgramHeaderTable }
                    if let existing = mappedProgramHeaderAddress, existing != mappedAddress {
                        throw LoadError.invalidProgramHeaderTable
                    }
                    mappedProgramHeaderAddress = mappedAddress
                }
            }
            let (loadAddress, addressOverflow) = virtualAddress.addingReportingOverflow(loadBias)
            guard !addressOverflow, loadAddress <= memory.size, memorySize <= memory.size - loadAddress,
                  fileSize <= UInt64(Int.max), loadAddress <= UInt64(Int.max),
                  total <= UInt64.max - memorySize else {
                throw LoadError.segmentOutsideGuestMemory
            }
            guard let alignment = u64(data, base + 48) else {
                traceInvalidSegment("PT_LOAD[" + String(index) + "] missing alignment field")
                throw LoadError.invalidSegment
            }
            let alignmentValid = alignment <= 1 || (
                alignment & (alignment - 1) == 0
                && virtualAddress % alignment == fileOffset % alignment
                && loadBias % alignment == 0
            )
            guard alignmentValid else {
                traceInvalidSegment("PT_LOAD[" + String(index) + "] alignment=" + String(alignment) + " vaddr=0x" + String(virtualAddress, radix: 16) + " offset=0x" + String(fileOffset, radix: 16) + " bias=0x" + String(loadBias, radix: 16))
                throw LoadError.invalidSegment
            }
            rawLoadSegments.append((virtualAddress: virtualAddress, fileOffset: fileOffset,
                                    fileSize: fileSize, memorySize: memorySize))
            let segment = Segment(guestAddress: loadAddress, fileSize: fileSize,
                                  memorySize: memorySize, flags: flags)
            segments.append(segment)
            pending.append((segment, Int(fileOffset)))
            total += memorySize
        }

        if let tlsSegment {
            let tlsIsMapped = rawLoadSegments.contains { segment in
                guard tlsSegment.fileOffset >= segment.fileOffset,
                      tlsSegment.virtualAddress >= segment.virtualAddress else { return false }
                let fileDelta = tlsSegment.fileOffset - segment.fileOffset
                let virtualDelta = tlsSegment.virtualAddress - segment.virtualAddress
                guard fileDelta == virtualDelta,
                      fileDelta <= segment.fileSize,
                      tlsSegment.fileSize <= segment.fileSize - fileDelta,
                      virtualDelta <= segment.memorySize,
                      tlsSegment.memorySize <= segment.memorySize - virtualDelta else { return false }
                return true
            }
            guard tlsIsMapped else { throw LoadError.unsupportedDynamicImage }
        }

        if let relroSegment {
            let relroIsMapped = rawLoadSegments.contains { segment in
                guard relroSegment.virtualAddress >= segment.virtualAddress else { return false }
                let delta = relroSegment.virtualAddress - segment.virtualAddress
                guard delta <= segment.memorySize,
                      relroSegment.memorySize <= segment.memorySize - delta else { return false }
                guard relroSegment.fileSize > 0 else { return true }
                return relroSegment.fileOffset >= segment.fileOffset
                    && relroSegment.fileOffset - segment.fileOffset == delta
                    && delta <= segment.fileSize
                    && relroSegment.fileSize <= segment.fileSize - delta
            }
            guard relroIsMapped else { throw LoadError.invalidSegment }
        }

        guard !segments.isEmpty else { throw LoadError.noLoadableSegments }
        let (loadedEntryPoint, entryOverflow) = entry.addingReportingOverflow(loadBias)
        guard !entryOverflow else { throw LoadError.invalidSegment }
        if let dynamicSegment {
            let dynamicIsMapped = rawLoadSegments.contains { segment in
                dynamicSegment.fileOffset >= segment.fileOffset
                    && dynamicSegment.fileOffset - segment.fileOffset <= segment.fileSize
                    && dynamicSegment.fileSize <= segment.fileSize - (dynamicSegment.fileOffset - segment.fileOffset)
                    && dynamicSegment.virtualAddress >= segment.virtualAddress
                    && dynamicSegment.virtualAddress - segment.virtualAddress
                        == dynamicSegment.fileOffset - segment.fileOffset
                    && dynamicSegment.memorySize <= segment.memorySize
                        - (dynamicSegment.virtualAddress - segment.virtualAddress)
            }
            guard dynamicIsMapped else { throw LoadError.unsupportedDynamicImage }
        }
        let orderedSegments = segments.sorted { $0.guestAddress < $1.guestAddress }
        let phdrAddress: UInt64
        if let declaredProgramHeaderAddress {
            guard mappedProgramHeaderAddress == declaredProgramHeaderAddress else {
                throw LoadError.programHeadersNotMapped
            }
            phdrAddress = declaredProgramHeaderAddress
        } else if let mappedProgramHeaderAddress {
            phdrAddress = mappedProgramHeaderAddress
        } else {
            throw LoadError.programHeadersNotMapped
        }
        guard phdrAddress <= memory.size,
              programHeaderTableSize <= memory.size - phdrAddress,
              orderedSegments.contains(where: {
                  phdrAddress >= $0.guestAddress
                      && phdrAddress - $0.guestAddress <= $0.fileSize
                      && programHeaderTableSize <= $0.fileSize - (phdrAddress - $0.guestAddress)
              }) else {
            throw LoadError.programHeadersNotMapped
        }
        for pair in zip(orderedSegments, orderedSegments.dropFirst()) {
            guard pair.0.memorySize <= UInt64.max - pair.0.guestAddress,
                  pair.0.guestAddress + pair.0.memorySize <= pair.1.guestAddress else {
                traceInvalidSegment("overlap first=0x" + String(pair.0.guestAddress, radix: 16) + "+0x" + String(pair.0.memorySize, radix: 16) + " second=0x" + String(pair.1.guestAddress, radix: 16))
                throw LoadError.invalidSegment
            }
        }
        // The entry point must land inside a loadable executable segment.
        // Merely being within a writable/data PT_LOAD region is not sufficient.
        let entryIsExecutable = segments.contains(where: {
            ($0.flags & 0x1) != 0
                && loadedEntryPoint >= $0.guestAddress
                && loadedEntryPoint - $0.guestAddress < $0.memorySize
        })
        guard entryIsExecutable else {
            let segmentSummary = segments.map { "[0x" + String($0.guestAddress, radix: 16) + ",size=0x" + String($0.memorySize, radix: 16) + ",flags=0x" + String($0.flags, radix: 16) + "]" }.joined(separator: ",")
            traceInvalidSegment("entry=0x" + String(loadedEntryPoint, radix: 16) + " segments=" + segmentSummary)
            throw LoadError.invalidSegment
        }

        // Start from a clean address space so bytes from a previously loaded image
        // cannot survive outside the new PT_LOAD ranges. Newly allocated native
        // pages are value-initialized to zero, so clearing the sparse page map is
        // sufficient; walking every untouched BSS page would be redundant.
        memory.clear()
        didClearGuestMemory = true
        for (segment, fileOffset) in pending where segment.fileSize > 0 {
            let sourceEnd = fileOffset + Int(segment.fileSize)
            guard memory.write(data, sourceRange: fileOffset..<sourceEnd,
                               offset: segment.guestAddress) else {
                throw LoadError.segmentOutsideGuestMemory
            }
        }
        if let dynamicSegment {
            try applyStaticPIERelocations(
                data: data,
                fileOffset: dynamicSegment.fileOffset,
                fileSize: dynamicSegment.fileSize,
                loadBias: loadBias,
                loadSegments: rawLoadSegments,
                memory: memory
            )
        }

        // File bytes and relocations are written before guest permissions are
        // enabled. Map every PT_LOAD page using ELF PF_R/PF_W/PF_X, merging
        // permissions where distinct segments share a hardware page.
        guard memory.beginMapping() else {
            memory.clear()
            throw LoadError.memoryMappingFailed
        }
        for segment in segments {
            let pageStart = segment.guestAddress & ~(Self.pageSize - 1)
            let (segmentEnd, endOverflow) = segment.guestAddress.addingReportingOverflow(segment.memorySize)
            let (roundedEnd, roundingOverflow) = segmentEnd.addingReportingOverflow(Self.pageSize - 1)
            guard !endOverflow, !roundingOverflow else {
                memory.clear()
                throw LoadError.memoryMappingFailed
            }
            let pageEnd = min(roundedEnd & ~(Self.pageSize - 1), memory.size)
            guard pageEnd > pageStart else {
                memory.clear()
                throw LoadError.memoryMappingFailed
            }
            var permissions: UInt8 = 0
            if segment.flags & 0x7 != 0 { permissions |= 0x1 } // x86 present pages are readable
            if segment.flags & 0x2 != 0 { permissions |= 0x2 } // PF_W
            if segment.flags & 0x1 != 0 { permissions |= 0x4 } // PF_X
            guard memory.map(offset: pageStart, length: pageEnd - pageStart,
                             permissions: permissions, merge: true) else {
                memory.clear()
                throw LoadError.memoryMappingFailed
            }
        }
        let imageMaximumGuestAddress = orderedSegments.reduce(UInt64(0)) { max($0, $1.guestAddress + $1.memorySize) }
        let initialTLS = try installInitialTLS(
            tlsSegment, data: data, imageMaximumAddress: imageMaximumGuestAddress, memory: memory
        )
        if let relroSegment {
            let (biasedStart, startOverflow) = relroSegment.virtualAddress.addingReportingOverflow(loadBias)
            let (relroEnd, endOverflow) = biasedStart.addingReportingOverflow(relroSegment.memorySize)
            guard !startOverflow, !endOverflow else { throw LoadError.invalidSegment }
            let firstPage = biasedStart & ~(Self.pageSize - 1)
            let pageEnd = relroEnd & ~(Self.pageSize - 1)

            // A RELRO start in the middle of a writable PT_LOAD page must not
            // revoke writes to live data before the declared RELRO interval.
            // Keep the leading-slack optimization only when no writable segment
            // contributes bytes to that prefix.
            let hasWritableOrExecutablePrefix = biasedStart > firstPage && segments.contains { segment in
                // A whole-page RELRO protection must not revoke writes to live
                // data or execution from code before the declared RELRO start.
                guard segment.flags & (0x2 | 0x1) != 0,
                      segment.guestAddress < biasedStart else {
                    return false
                }
                let (segmentEnd, overflow) = segment.guestAddress.addingReportingOverflow(segment.memorySize)
                return !overflow && segmentEnd > firstPage
            }
            let protectionStart: UInt64
            if hasWritableOrExecutablePrefix {
                let (nextPage, overflow) = firstPage.addingReportingOverflow(Self.pageSize)
                guard !overflow else { throw LoadError.invalidSegment }
                protectionStart = nextPage
            } else {
                protectionStart = firstPage
            }
            if pageEnd > protectionStart {
                guard memory.protect(offset: protectionStart, length: pageEnd - protectionStart,
                                     permissions: 0x1) else {
                    throw LoadError.memoryMappingFailed
                }
            }
        }
        let maximumGuestAddress = initialTLS?.maximumGuestAddress ?? imageMaximumGuestAddress
        didCommitGuestMemory = true
        return Image(entryPoint: loadedEntryPoint, machine: machine, segments: segments, loadedByteCount: total,
                     programHeaderAddress: phdrAddress, programHeaderEntrySize: phentsize,
                     programHeaderCount: phnum, maximumGuestAddress: maximumGuestAddress,
                     initialFSBase: initialTLS?.fsBase)
    }


    /// Installs the main executable's static TLS module using the x86-64
    /// variant-II layout. This does not implement dynamic TLS or DTV growth.
    private func installInitialTLS(
        _ segment: (virtualAddress: UInt64, fileOffset: UInt64, fileSize: UInt64,
                    memorySize: UInt64, alignment: UInt64)?,
        data: Data,
        imageMaximumAddress: UInt64,
        memory: GuestMemory
    ) throws -> (fsBase: UInt64, maximumGuestAddress: UInt64)? {
        guard let segment, segment.memorySize > 0 else { return nil }
        let tlsAlignment = max(segment.alignment, UInt64(16))
        let allocationAlignment = max(Self.pageSize, tlsAlignment)
        func alignUp(_ value: UInt64, to alignment: UInt64) -> UInt64? {
            guard alignment > 0, alignment & (alignment - 1) == 0 else { return nil }
            let (sum, overflow) = value.addingReportingOverflow(alignment - 1)
            guard !overflow else { return nil }
            return sum & ~(alignment - 1)
        }
        guard let tlsSize = alignUp(segment.memorySize, to: tlsAlignment),
              tlsSize > 0,
              let tlsBase = alignUp(imageMaximumAddress, to: allocationAlignment) else {
            throw LoadError.segmentOutsideGuestMemory
        }
        let (fsBase, fsOverflow) = tlsBase.addingReportingOverflow(tlsSize)
        let (requiredBytes, requiredOverflow) = tlsSize.addingReportingOverflow(Self.pageSize)
        guard !fsOverflow, !requiredOverflow, fsBase & 0xF == 0,
              let allocationLength = alignUp(requiredBytes, to: Self.pageSize) else {
            throw LoadError.segmentOutsideGuestMemory
        }
        let (regionEnd, regionOverflow) = tlsBase.addingReportingOverflow(allocationLength)
        guard !regionOverflow, tlsBase <= memory.size,
              allocationLength <= memory.size - tlsBase else {
            throw LoadError.segmentOutsideGuestMemory
        }
        guard memory.map(offset: tlsBase, length: allocationLength, permissions: 0x3) else {
            throw LoadError.memoryMappingFailed
        }
        if segment.fileSize > 0 {
            guard segment.fileOffset <= UInt64(data.count),
                  segment.fileSize <= UInt64(data.count) - segment.fileOffset,
                  segment.fileOffset <= UInt64(Int.max),
                  segment.fileSize <= UInt64(Int.max) - segment.fileOffset else {
                throw LoadError.unsupportedDynamicImage
            }
            let start = Int(segment.fileOffset)
            let end = start + Int(segment.fileSize)
            guard memory.write(data, sourceRange: start..<end, offset: tlsBase) else {
                throw LoadError.memoryMappingFailed
            }
        }
        // Minimal single-thread x86-64 TCB head. The DTV pointer addresses
        // DTV[0]; the preceding word stores the DTV length (module 0 + module 1).
        let dtv = fsBase + 0x100
        var random = SystemRandomNumberGenerator()
        let stackGuard = UInt64.random(in: 0...UInt64.max, using: &random) & ~UInt64(0xFF)
        let pointerGuard = UInt64.random(in: 0...UInt64.max, using: &random)
        let tcbWords: [(UInt64, UInt64)] = [
            (fsBase, fsBase),             // tcb
            (fsBase + 8, dtv),            // dtv
            (fsBase + 16, fsBase),        // self
            (fsBase + 24, 0),             // multiple_threads + gscope_flag
            (fsBase + 32, 0),             // sysinfo
            (fsBase + 40, stackGuard),    // stack_guard
            (fsBase + 48, pointerGuard)   // pointer_guard
        ]
        for (address, value) in tcbWords {
            guard memory.writeUInt64(value, offset: address) else {
                throw LoadError.memoryMappingFailed
            }
        }
        // DTV[-1] = length, DTV[0] = generation, DTV[1] = main TLS block.
        guard memory.writeUInt64(2, offset: dtv - 8),
              memory.writeUInt64(1, offset: dtv),
              memory.writeUInt64(tlsBase, offset: dtv + 8) else {
            throw LoadError.memoryMappingFailed
        }
        return (fsBase: fsBase, maximumGuestAddress: regionEnd)
    }

    private func applyStaticPIERelocations(
        data: Data,
        fileOffset: UInt64,
        fileSize: UInt64,
        loadBias: UInt64,
        loadSegments: [LoadSegmentMapping],
        memory: GuestMemory
    ) throws {
        guard fileOffset <= UInt64(data.count),
              fileSize <= UInt64(data.count) - fileOffset,
              fileSize > 0, fileSize % 16 == 0,
              fileSize <= 16 * 1024 * 1024 else {
            throw LoadError.unsupportedDynamicImage
        }

        var relaAddress: UInt64?
        var relaSize: UInt64?
        var relaEntrySize: UInt64?
        var relrAddress: UInt64?
        var relrSize: UInt64?
        var relrEntrySize: UInt64?
        var foundTerminator = false
        let dynamicEntryCount = Int(fileSize / 16)
        for index in 0..<dynamicEntryCount {
            let offset = Int(fileOffset) + index * 16
            guard let tag = u64(data, offset), let value = u64(data, offset + 8) else {
                throw LoadError.unsupportedDynamicImage
            }
            if tag == 0 {
                foundTerminator = true
                break
            }
            switch tag {
            case 1, 2, 12, 13, 17, 18, 19, 20, 22, 23, 25, 26, 27, 28, 32, 33:
                // The bounded static-PIE loader does not run init/fini arrays.
                // Reject both array pointers and their size tags rather than
                // silently starting an image with skipped lifecycle callbacks.
                throw LoadError.unsupportedDynamicImage
            case 30:
                // DT_FLAGS may request text relocations (DF_TEXTREL). This
                // loader does not implement that permission transition.
                guard value & 0x4 == 0 else {
                    throw LoadError.unsupportedDynamicImage
                }
            case 7:
                guard relaAddress == nil else { throw LoadError.unsupportedDynamicImage }
                relaAddress = value
            case 8:
                guard relaSize == nil else { throw LoadError.unsupportedDynamicImage }
                relaSize = value
            case 9:
                guard relaEntrySize == nil else { throw LoadError.unsupportedDynamicImage }
                relaEntrySize = value
            case 35:
                guard relrSize == nil else { throw LoadError.unsupportedDynamicImage }
                relrSize = value
            case 36:
                guard relrAddress == nil else { throw LoadError.unsupportedDynamicImage }
                relrAddress = value
            case 37:
                guard relrEntrySize == nil else { throw LoadError.unsupportedDynamicImage }
                relrEntrySize = value
            default:
                break
            }
        }
        guard foundTerminator else { throw LoadError.unsupportedDynamicImage }
        let orderedLoadSegments = loadSegments.sorted { $0.virtualAddress < $1.virtualAddress }

        let maximumRelativeRelocationCount = 1_048_576
        var relativeRelocationCount = 0
        var relrTargets: [UInt64] = []

        // ELF gABI §8 requires DT_RELR processing before DT_REL/DT_RELA.
        if let relrAddress, let relrSize {
            guard relrEntrySize == 8, relrSize % 8 == 0,
                  relrSize <= 16 * 1024 * 1024 else {
                throw LoadError.unsupportedDynamicImage
            }
            if relrSize > 0 {
                guard let relrFileOffset = self.fileOffset(
                    forVirtualAddress: relrAddress,
                    byteCount: relrSize,
                    in: orderedLoadSegments
                ),
                relrFileOffset <= UInt64(data.count),
                relrSize <= UInt64(data.count) - relrFileOffset else {
                    throw LoadError.unsupportedDynamicImage
                }

                relrTargets.reserveCapacity(min(Int(relrSize / 8), 65_536))
                func relocate(_ target: UInt64) -> Bool {
                    guard relativeRelocationCount < maximumRelativeRelocationCount,
                          target & 7 == 0,
                          containsGuestRange(target, byteCount: 8, in: orderedLoadSegments) else {
                        return false
                    }
                    if let previousTarget = relrTargets.last, target <= previousTarget {
                        return false
                    }
                    let (targetAddress, targetOverflow) = target.addingReportingOverflow(loadBias)
                    guard !targetOverflow, let original = memory.readUInt64(offset: targetAddress) else {
                        return false
                    }
                    let (relocated, valueOverflow) = original.addingReportingOverflow(loadBias)
                    guard !valueOverflow, memory.writeUInt64(relocated, offset: targetAddress) else {
                        return false
                    }
                    relrTargets.append(target)
                    relativeRelocationCount += 1
                    return true
                }

                var nextAddress: UInt64?
                let entryCount = Int(relrSize / 8)
                for index in 0..<entryCount {
                    guard let entry = u64(data, Int(relrFileOffset) + index * 8) else {
                        throw LoadError.unsupportedDynamicImage
                    }
                    if entry & 1 == 0 {
                        // A direct entry must begin after the full window reserved
                        // by the preceding bitmap, not merely after its last set bit.
                        if let nextAddress, entry < nextAddress {
                            throw LoadError.unsupportedDynamicImage
                        }
                        guard relocate(entry) else { throw LoadError.unsupportedDynamicImage }
                        let (next, overflow) = entry.addingReportingOverflow(8)
                        guard !overflow else { throw LoadError.unsupportedDynamicImage }
                        nextAddress = next
                    } else {
                        guard let base = nextAddress else { throw LoadError.unsupportedDynamicImage }
                        for bit in 1..<64 where entry & (UInt64(1) << bit) != 0 {
                            let displacement = UInt64(bit - 1) * 8
                            let (target, overflow) = base.addingReportingOverflow(displacement)
                            guard !overflow, relocate(target) else {
                                throw LoadError.unsupportedDynamicImage
                            }
                        }
                        let (next, overflow) = base.addingReportingOverflow(63 * 8)
                        guard !overflow else { throw LoadError.unsupportedDynamicImage }
                        nextAddress = next
                    }
                }
            }
        } else if relrAddress != nil || relrSize != nil || relrEntrySize != nil {
            throw LoadError.unsupportedDynamicImage
        }

        func relrOverlaps(_ target: UInt64) -> Bool {
            var lowerBound = 0
            var upperBound = relrTargets.count
            while lowerBound < upperBound {
                let middle = lowerBound + (upperBound - lowerBound) / 2
                if relrTargets[middle] < target {
                    lowerBound = middle + 1
                } else {
                    upperBound = middle
                }
            }
            if lowerBound > 0 {
                let previous = relrTargets[lowerBound - 1]
                if target - previous < 8 { return true }
            }
            if lowerBound < relrTargets.count {
                let next = relrTargets[lowerBound]
                if next - target < 8 { return true }
            }
            return false
        }

        if let relaAddress, let relaSize {
            guard relaEntrySize == 24, relaSize % 24 == 0,
                  relaSize <= 16 * 1024 * 1024 else {
                throw LoadError.unsupportedDynamicImage
            }
            if relaSize > 0 {
                guard let relaFileOffset = self.fileOffset(
                    forVirtualAddress: relaAddress,
                    byteCount: relaSize,
                    in: orderedLoadSegments
                ),
                relaFileOffset <= UInt64(data.count),
                relaSize <= UInt64(data.count) - relaFileOffset else {
                    throw LoadError.unsupportedDynamicImage
                }
                let relocationCount = Int(relaSize / 24)
                var relaTargets: [UInt64] = []
                relaTargets.reserveCapacity(min(relocationCount, 65_536))
                let relocationsApplied = data.withUnsafeBytes { raw -> Bool in
                    guard raw.baseAddress != nil else { return false }
                    for index in 0..<relocationCount {
                        let offset = Int(relaFileOffset) + index * 24
                        let target = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                        let information = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                        let addendBits = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self))
                        let relocationType = UInt32(truncatingIfNeeded: information)
                        let symbolIndex = UInt32(information >> 32)
                        guard relativeRelocationCount < maximumRelativeRelocationCount,
                              relocationType == 8, symbolIndex == 0,
                              !relrOverlaps(target),
                              containsGuestRange(target, byteCount: 8, in: orderedLoadSegments) else {
                            return false
                        }
                        let (targetAddress, targetOverflow) = target.addingReportingOverflow(loadBias)
                        let (relocatedValue, valueOverflow) = Int64(bitPattern: loadBias)
                            .addingReportingOverflow(Int64(bitPattern: addendBits))
                        guard !targetOverflow, !valueOverflow, relocatedValue >= 0,
                              memory.writeUInt64(UInt64(relocatedValue), offset: targetAddress) else {
                            return false
                        }
                        relaTargets.append(target)
                        relativeRelocationCount += 1
                    }
                    return true
                }
                guard relocationsApplied else { throw LoadError.unsupportedDynamicImage }
                relaTargets.sort()
                for (previous, next) in zip(relaTargets, relaTargets.dropFirst()) {
                    guard next - previous >= 8 else {
                        throw LoadError.unsupportedDynamicImage
                    }
                }
            }
        } else if relaAddress != nil || relaSize != nil || relaEntrySize != nil {
            throw LoadError.unsupportedDynamicImage
        }
    }

    private func loadSegment(containing address: UInt64,
                              in segments: [LoadSegmentMapping]) -> LoadSegmentMapping? {
        var lowerBound = 0
        var upperBound = segments.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if segments[middle].virtualAddress <= address {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        guard lowerBound > 0 else { return nil }
        let candidate = segments[lowerBound - 1]
        return address - candidate.virtualAddress < candidate.memorySize ? candidate : nil
    }

    private func containsGuestRange(_ address: UInt64, byteCount: UInt64,
                                    in segments: [LoadSegmentMapping]) -> Bool {
        guard let segment = loadSegment(containing: address, in: segments) else { return false }
        let delta = address - segment.virtualAddress
        return delta <= segment.memorySize && byteCount <= segment.memorySize - delta
    }

    private func fileOffset(forVirtualAddress address: UInt64, byteCount: UInt64,
                            in segments: [LoadSegmentMapping]) -> UInt64? {
        guard let segment = loadSegment(containing: address, in: segments) else { return nil }
        let delta = address - segment.virtualAddress
        guard delta <= segment.fileSize, byteCount <= segment.fileSize - delta else { return nil }
        let (offset, overflow) = segment.fileOffset.addingReportingOverflow(delta)
        return overflow ? nil : offset
    }

    private func u16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 2 else { return nil }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
        }
    }

    private func u32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 4 else { return nil }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var value: UInt32 = 0
            return isteam_read_le32(bytes, raw.count, offset, &value) ? value : nil
        }
    }

    private func u64(_ data: Data, _ offset: Int) -> UInt64? {
        guard offset >= 0, offset <= data.count, data.count - offset >= 8 else { return nil }
        return data.withUnsafeBytes { raw in
            guard let bytes = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            var value: UInt64 = 0
            return isteam_read_le64(bytes, raw.count, offset, &value) ? value : nil
        }
    }
}
