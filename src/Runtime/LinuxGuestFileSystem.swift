import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Sandboxed Linux file descriptors for the diagnostic x86-64 guest runtime.
/// Guest absolute paths and absolute symlink targets are rooted at the imported
/// game's directory. Parent traversal is clamped at that guest root.
final class LinuxGuestFileSystem {
    // RLIMIT_NOFILE=1024 means valid descriptor numbers are 0...1023.
    private static let maximumGuestFileDescriptor = 1023
    private final class OpenFileStatus {
        var append: Bool
        var nonBlocking: Bool

        init(append: Bool, nonBlocking: Bool) {
            self.append = append
            self.nonBlocking = nonBlocking
        }
    }

    private struct Descriptor {
        var handle: FileHandle?
        let url: URL
        let readable: Bool
        let writable: Bool
        let status: OpenFileStatus
        var closeOnExec: Bool
        let isDirectory: Bool

        var append: Bool {
            get { status.append }
            set { status.append = newValue }
        }

        var nonBlocking: Bool {
            get { status.nonBlocking }
            set { status.nonBlocking = newValue }
        }
    }

    private let lock = NSLock()
    private var rootURL: URL?
    private var initialWorkingDirectoryURL: URL?
    private var workingDirectoryURL: URL?
    private var descriptors: [UInt64: Descriptor] = [:]
    private var directoryOffsets: [UInt64: Int] = [:]
    private var directorySnapshots: [UInt64: [String]] = [:]

    func configure(rootDirectory: URL, workingDirectory: URL) throws {
        let root = rootDirectory.standardizedFileURL.resolvingSymlinksInPath()
        let working = workingDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard Self.isDirectory(root), Self.isDirectory(working), Self.isWithinRoot(working, root) else {
            throw NSError(domain: "LinuxGuestFileSystem", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "The guest working directory must be an existing directory inside its sandbox root."
            ])
        }

        reset()
        lock.lock()
        rootURL = root
        initialWorkingDirectoryURL = working
        workingDirectoryURL = working
        lock.unlock()
    }

    func reset() {
        lock.lock()
        let oldDescriptors = Array(descriptors.values)
        descriptors.removeAll(keepingCapacity: true)
        directoryOffsets.removeAll(keepingCapacity: true)
        directorySnapshots.removeAll(keepingCapacity: true)
        workingDirectoryURL = initialWorkingDirectoryURL
        lock.unlock()
        for descriptor in oldDescriptors {
            try? descriptor.handle?.close()
        }
    }

    deinit {
        reset()
    }

    func openAt(directoryDescriptor: UInt64, path: String, flags: UInt64, mode: UInt64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootURL, let working = workingDirectoryURL else { return -5 }
        guard !path.isEmpty, !path.contains("\0") else { return -22 }

        let accessMode = flags & 0x3
        guard accessMode <= 2, flags & 0x200000 == 0, flags & 0x410000 != 0x410000 else { return -22 }

        let base: URL
        if path.hasPrefix("/") {
            base = root
        } else if Int32(truncatingIfNeeded: directoryDescriptor) == -100 {
            base = working
        } else if let directory = descriptors[directoryDescriptor] {
            guard directory.isDirectory else { return -20 }
            base = directory.url
        } else {
            return -9
        }

        let noFollow = flags & 0x20000 != 0
        let (resolved, resolveError) = resolvePath(
            path,
            base: base,
            root: root,
            followFinalSymlink: !noFollow
        )
        guard let url = resolved else { return resolveError }

        let fileManager = FileManager.default
        if Self.isSymbolicLink(url) { return -40 }
        var isDirectory = ObjCBool(false)
        var exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)

        let create = flags & 0x40 != 0
        let exclusive = flags & 0x80 != 0
        let truncate = flags & 0x200 != 0
        let append = flags & 0x400 != 0
        let requireDirectory = flags & 0x10000 != 0

        if exists && create && exclusive { return -17 }
        if !exists {
            guard create else { return -2 }
            let parent = url.deletingLastPathComponent()
            guard Self.isDirectory(parent) else { return -2 }
            let permissions = NSNumber(value: mode & 0o777)
            guard fileManager.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: permissions]) else {
                return -13
            }
            exists = true
            isDirectory = false
        }

        guard exists else { return -2 }
        if requireDirectory && !isDirectory.boolValue { return -20 }
        if isDirectory.boolValue && accessMode != 0 { return -21 }
        if truncate && accessMode == 0 { return -22 }

        var handle: FileHandle?
        if !isDirectory.boolValue {
            do {
                switch accessMode {
                case 0: handle = try FileHandle(forReadingFrom: url)
                case 1: handle = try FileHandle(forWritingTo: url)
                case 2: handle = try FileHandle(forUpdating: url)
                default: return -22
                }
                if truncate {
                    try handle?.truncate(atOffset: 0)
                    try handle?.seek(toOffset: 0)
                }
            } catch {
                try? handle?.close()
                return -5
            }
        }

        guard let guestDescriptor = (3...Self.maximumGuestFileDescriptor).first(where: { descriptors[UInt64($0)] == nil }) else {
            try? handle?.close()
            return -24
        }
        descriptors[UInt64(guestDescriptor)] = Descriptor(
            handle: handle,
            url: url,
            readable: accessMode == 0 || accessMode == 2,
            writable: accessMode == 1 || accessMode == 2,
            status: OpenFileStatus(
                append: append,
                nonBlocking: flags & 0x800 != 0
            ),
            closeOnExec: flags & 0x80000 != 0,
            isDirectory: isDirectory.boolValue
        )
        if isDirectory.boolValue {
            directoryOffsets[UInt64(guestDescriptor)] = 0
            directorySnapshots.removeValue(forKey: UInt64(guestDescriptor))
        }
        return Int64(guestDescriptor)
    }

    func read(fd: UInt64, count: Int) -> (Int64, Data) {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return (-9, Data()) }
        guard descriptor.readable else { return (-9, Data()) }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return (-21, Data()) }
        guard count >= 0, count <= 1_048_576 else { return (-22, Data()) }
        do {
            let data = try handle.read(upToCount: count) ?? Data()
            return (Int64(data.count), data)
        } catch {
            return (-5, Data())
        }
    }

    func write(fd: UInt64, data: Data) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.writable else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }
        guard data.count <= 1_048_576 else { return -22 }
        do {
            if descriptor.append { _ = try handle.seekToEnd() }
            try handle.write(contentsOf: data)
            return Int64(data.count)
        } catch {
            return -5
        }
    }

    /// Reads a guest file descriptor into guest memory without consuming file
    /// bytes when the guest destination is invalid or cannot be written.
    func readIntoGuest(fd: UInt64, count: UInt64,
                       writeGuest: (Data) -> Bool) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.readable else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }
        guard count <= 1_048_576, count <= UInt64(Int.max) else { return -22 }
        if count == 0 { return 0 }

        let originalOffset = handle.offsetInFile
        do {
            let data = try handle.read(upToCount: Int(count)) ?? Data()
            guard data.isEmpty || writeGuest(data) else {
                do {
                    try handle.seek(toOffset: originalOffset)
                } catch {
                    return -5
                }
                return -14
            }
            return Int64(data.count)
        } catch {
            return -5
        }
    }

    /// Implements Linux pread64 without changing the descriptor's shared file offset.
    /// The descriptor lock spans the seek/read/restore transaction so concurrent
    /// guest syscalls cannot observe the temporary host offset.
    func readAtIntoGuest(fd: UInt64, offset: Int64, count: UInt64,
                         writeGuest: (Data) -> Bool) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.readable else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }
        guard offset >= 0 else { return -22 }
        guard count <= 1_048_576, count <= UInt64(Int.max) else { return -22 }
        if count == 0 { return 0 }

        let originalOffset = handle.offsetInFile
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: Int(count)) ?? Data()
            guard data.isEmpty || writeGuest(data) else {
                do { try handle.seek(toOffset: originalOffset) }
                catch { return -5 }
                return -14
            }
            try handle.seek(toOffset: originalOffset)
            return Int64(data.count)
        } catch {
            try? handle.seek(toOffset: originalOffset)
            return -5
        }
    }

    /// Implements Linux pwrite64 while preserving the descriptor's shared offset.
    /// O_APPEND retains Linux's append behavior even when an explicit offset is supplied.
    func writeAtFromGuest(fd: UInt64, offset: Int64, count: UInt64,
                          readGuest: (Int) -> Data?) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.writable else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }
        guard offset >= 0 else { return -22 }
        guard count <= 1_048_576, count <= UInt64(Int.max) else { return -22 }
        if count == 0 { return 0 }
        guard let data = readGuest(Int(count)), data.count == Int(count) else { return -14 }

        let originalOffset = handle.offsetInFile
        do {
            if descriptor.append { _ = try handle.seekToEnd() }
            else { try handle.seek(toOffset: UInt64(offset)) }
            try handle.write(contentsOf: data)
            try handle.seek(toOffset: originalOffset)
            return Int64(data.count)
        } catch {
            try? handle.seek(toOffset: originalOffset)
            return -5
        }
    }

    /// Validates the guest descriptor before consulting guest memory, preserving
    /// EBADF/EISDIR precedence over EFAULT.
    func writeFromGuest(fd: UInt64, count: UInt64,
                        readGuest: (Int) -> Data?) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.writable else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }
        guard count <= 1_048_576, count <= UInt64(Int.max) else { return -22 }
        if count == 0 { return 0 }
        guard let data = readGuest(Int(count)), data.count == Int(count) else { return -14 }
        do {
            if descriptor.append { _ = try handle.seekToEnd() }
            try handle.write(contentsOf: data)
            return Int64(data.count)
        } catch {
            return -5
        }
    }

    func stat(fd: UInt64) -> (Int64, Data?) {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return (-9, nil) }
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: descriptor.url.path)
            return (0, Self.linuxStatData(attributes))
        } catch {
            return (FileManager.default.fileExists(atPath: descriptor.url.path) ? -13 : -2, nil)
        }
    }

    func statAt(directoryDescriptor: UInt64, path: String, flags: UInt64) -> (Int64, Data?) {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootURL, let working = workingDirectoryURL else { return (-5, nil) }

        let atSymlinkNoFollow: UInt64 = 0x100
        let atNoAutomount: UInt64 = 0x800
        let atEmptyPath: UInt64 = 0x1000
        let allowedFlags = atSymlinkNoFollow | atNoAutomount | atEmptyPath
        guard flags & ~allowedFlags == 0 else { return (-22, nil) }

        let url: URL
        if path.isEmpty {
            guard flags & atEmptyPath != 0 else { return (-2, nil) }
            if Int32(truncatingIfNeeded: directoryDescriptor) == -100 {
                url = working
            } else if let descriptor = descriptors[directoryDescriptor] {
                url = descriptor.url
            } else {
                return (-9, nil)
            }
        } else {
            let base: URL
            if path.hasPrefix("/") {
                base = root
            } else if Int32(truncatingIfNeeded: directoryDescriptor) == -100 {
                base = working
            } else if let directory = descriptors[directoryDescriptor] {
                guard directory.isDirectory else { return (-20, nil) }
                base = directory.url
            } else {
                return (-9, nil)
            }

            let (resolved, resolveError) = resolvePath(
                path,
                base: base,
                root: root,
                followFinalSymlink: flags & atSymlinkNoFollow == 0
            )
            guard let resolved else { return (resolveError, nil) }
            url = resolved
        }

        do {
            let attributes: [FileAttributeKey: Any]
            if flags & atSymlinkNoFollow != 0 {
                attributes = try Self.lstatAttributes(atPath: url.path)
            } else {
                attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            }
            return (0, Self.linuxStatData(attributes))
        } catch {
            return (FileManager.default.fileExists(atPath: url.path) ? -13 : -2, nil)
        }
    }

    func readLinkAt(directoryDescriptor: UInt64, path: String, maxBytes: UInt64) -> (Int64, Data?) {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootURL, let working = workingDirectoryURL else { return (-5, nil) }
        guard !path.isEmpty else { return (-2, nil) }

        let base: URL
        if path.hasPrefix("/") {
            base = root
        } else if Int32(truncatingIfNeeded: directoryDescriptor) == -100 {
            base = working
        } else if let directory = descriptors[directoryDescriptor] {
            guard directory.isDirectory else { return (-20, nil) }
            base = directory.url
        } else {
            return (-9, nil)
        }

        let (resolved, resolveError) = resolvePath(
            path,
            base: base,
            root: root,
            followFinalSymlink: false
        )
        guard let url = resolved else { return (resolveError, nil) }
        guard let attributes = try? Self.lstatAttributes(atPath: url.path) else {
            return (-2, nil)
        }
        guard (attributes[.type] as? FileAttributeType) == .typeSymbolicLink else {
            return (-22, nil)
        }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) else {
            return (-5, nil)
        }

        let capacity = Int(min(maxBytes, UInt64(Int.max)))
        let bytes = Data(target.utf8.prefix(capacity))
        return (Int64(bytes.count), bytes)
    }

    static func standardDescriptorStatData() -> Data {
        linuxStatData([
            .type: FileAttributeType.typeCharacterSpecial,
            .posixPermissions: NSNumber(value: 0o666),
            .size: NSNumber(value: 0)
        ])
    }

    /// Implements Linux x86-64 getdents64. Directory offsets advance only after
    /// the complete record buffer has been copied into guest memory.
    func readDirectoryEntriesIntoGuest(fd: UInt64, count: UInt64,
                                       writeGuest: (Data) -> Bool) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard descriptor.isDirectory else { return -20 }
        guard count <= 1_048_576, count <= UInt64(Int.max) else { return -22 }
        if count == 0 { return 0 }
        guard let root = rootURL, Self.isWithinRoot(descriptor.url, root) else { return -13 }

        let names: [String]
        if let snapshot = directorySnapshots[fd] {
            names = snapshot
        } else {
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: descriptor.url.path) else {
                return -13
            }
            let snapshot = [".", ".."] + children.sorted()
            directorySnapshots[fd] = snapshot
            names = snapshot
        }

        var nextIndex = directoryOffsets[fd] ?? 0
        guard nextIndex <= names.count else { return -5 }
        var output = Data()

        func littleEndianBytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
            var littleEndian = value.littleEndian
            return withUnsafeBytes(of: &littleEndian) { Array($0) }
        }

        while nextIndex < names.count {
            let name = names[nextIndex]
            let nameBytes = Array(name.utf8)
            let recordLength = (19 + nameBytes.count + 1 + 7) & ~7
            guard recordLength <= Int(UInt16.max) else { return -22 }
            if output.count + recordLength > Int(count) {
                if output.isEmpty { return -22 }
                break
            }

            let entryURL: URL
            if name == "." {
                entryURL = descriptor.url
            } else if name == ".." {
                let parent = descriptor.url.deletingLastPathComponent().standardizedFileURL
                entryURL = Self.isWithinRoot(parent, root) ? parent : root
            } else {
                entryURL = descriptor.url.appendingPathComponent(name, isDirectory: false)
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: entryURL.path)
            let inode = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let fileType = attributes?[.type] as? FileAttributeType ?? .typeUnknown
            let directoryType: UInt8
            switch fileType {
            case .typeDirectory: directoryType = 4 // DT_DIR
            case .typeRegular: directoryType = 8 // DT_REG
            case .typeSymbolicLink: directoryType = 10 // DT_LNK
            case .typeCharacterSpecial: directoryType = 2 // DT_CHR
            case .typeBlockSpecial: directoryType = 6 // DT_BLK
            case .typeSocket: directoryType = 12 // DT_SOCK
            default: directoryType = 0 // DT_UNKNOWN
            }

            var record = Data(repeating: 0, count: recordLength)
            record.replaceSubrange(0..<8, with: littleEndianBytes(inode))
            record.replaceSubrange(8..<16, with: littleEndianBytes(UInt64(nextIndex + 1)))
            record.replaceSubrange(16..<18, with: littleEndianBytes(UInt16(recordLength)))
            record[18] = directoryType
            record.replaceSubrange(19..<(19 + nameBytes.count), with: nameBytes)
            output.append(record)
            nextIndex += 1
        }

        guard !output.isEmpty else { return 0 }
        guard writeGuest(output) else { return -14 }
        directoryOffsets[fd] = nextIndex
        return Int64(output.count)
    }

    /// Supports regular-file F_DUPFD/F_DUPFD_CLOEXEC, descriptor flags, and
    /// append/nonblocking status flags. Record locks and directory duplication remain unsupported.
    func fcntl(fd: UInt64, command: UInt64, argument: UInt64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard var descriptor = descriptors[fd] else { return -9 }

        switch command {
        case 0, 1030:
            guard argument <= UInt64(Int32.max) else { return -22 }
            let minimum = max(3, Int(argument))
            guard minimum <= Self.maximumGuestFileDescriptor else { return -24 }
            guard !descriptor.isDirectory, let sourceHandle = descriptor.handle else { return -22 }
            guard let newDescriptor = (minimum...Self.maximumGuestFileDescriptor).first(where: {
                descriptors[UInt64($0)] == nil
            }) else { return -24 }
            let duplicatedFD = dup(sourceHandle.fileDescriptor)
            guard duplicatedFD >= 0 else { return -5 }
            descriptor.handle = FileHandle(fileDescriptor: duplicatedFD, closeOnDealloc: true)
            descriptor.closeOnExec = command == 1030
            descriptors[UInt64(newDescriptor)] = descriptor
            return Int64(newDescriptor)
        case 1:
            return descriptor.closeOnExec ? 1 : 0
        case 2:
            descriptor.closeOnExec = argument & 0x1 != 0
            descriptors[fd] = descriptor
            return 0
        case 3:
            let accessMode: UInt64 = descriptor.readable
                ? (descriptor.writable ? 2 : 0)
                : 1
            let flags = accessMode
                | (descriptor.append ? 0x400 : 0)
                | (descriptor.nonBlocking ? 0x800 : 0)
            return Int64(flags)
        case 4:
            descriptor.append = argument & 0x400 != 0
            descriptor.nonBlocking = argument & 0x800 != 0
            descriptors[fd] = descriptor
            return 0
        default:
            return -22
        }
    }

    /// Returns bytes remaining in a regular guest file for Linux FIONREAD.
    func availableBytes(fd: UInt64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -25 }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: descriptor.url.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value else { return -5 }
        let offset = handle.offsetInFile
        let remaining = size > offset ? size - offset : 0
        return Int64(clamping: remaining)
    }

    func close(fd: UInt64) -> Int64 {
        lock.lock()
        guard let descriptor = descriptors.removeValue(forKey: fd) else {
            lock.unlock()
            return -9
        }
        directoryOffsets.removeValue(forKey: fd)
        directorySnapshots.removeValue(forKey: fd)
        lock.unlock()
        do {
            try descriptor.handle?.close()
            return 0
        } catch {
            return -5
        }
    }

    func seek(fd: UInt64, offset: Int64, whence: UInt64) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let descriptor = descriptors[fd] else { return -9 }
        if descriptor.isDirectory {
            guard offset == 0, whence == 0 else { return -22 }
            directoryOffsets[fd] = 0
            directorySnapshots.removeValue(forKey: fd)
            return 0
        }
        guard let handle = descriptor.handle else { return -21 }

        let base: Int64
        switch whence {
        case 0:
            base = 0
        case 1:
            base = Int64(clamping: handle.offsetInFile)
        case 2:
            let attributes = try? FileManager.default.attributesOfItem(atPath: descriptor.url.path)
            let size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            base = Int64(clamping: size)
        default:
            return -22
        }
        let (target, overflow) = base.addingReportingOverflow(offset)
        guard !overflow, target >= 0 else { return -22 }
        do {
            try handle.seek(toOffset: UInt64(target))
            return target
        } catch {
            return -22
        }
    }

    func changeDirectory(_ path: String) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootURL, let working = workingDirectoryURL else { return -5 }
        let (resolved, error) = resolvePath(path, base: working, root: root)
        guard let url = resolved else { return error }
        guard Self.isDirectory(url) else { return -20 }
        workingDirectoryURL = url
        return 0
    }

    func currentWorkingDirectoryData() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let root = rootURL, let working = workingDirectoryURL,
              Self.isWithinRoot(working, root) else { return nil }
        let suffix = String(working.path.dropFirst(root.path.count))
        let guestPath = suffix.isEmpty ? "/" : suffix
        return Data((guestPath + "\0").utf8)
    }

    private func resolvePath(_ path: String, base: URL, root: URL,
                             followFinalSymlink: Bool = true) -> (URL?, Int64) {
        guard !path.isEmpty, !path.contains("\0") else { return (nil, -22) }
        let rootPath = root.standardizedFileURL.path
        let basePath = base.standardizedFileURL.path
        guard Self.isWithinRoot(base, root) else { return (nil, -13) }

        var resolvedComponents: [String]
        if path.hasPrefix("/") {
            resolvedComponents = []
        } else {
            let relativeBase = basePath == rootPath ? "" : String(basePath.dropFirst(rootPath.count + 1))
            resolvedComponents = relativeBase.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        }
        var pending: [(value: String, fromSymlinkTarget: Bool)] =
            path.split(separator: "/", omittingEmptySubsequences: true)
                .map { (value: String($0), fromSymlinkTarget: false) }
        var symlinkDepth = 0

        while !pending.isEmpty {
            let next = pending.removeFirst()
            let component = next.value
            if component.isEmpty || component == "." { continue }
            if component == ".." {
                guard !resolvedComponents.isEmpty else {
                    return (nil, next.fromSymlinkTarget ? -40 : -13)
                }
                resolvedComponents.removeLast()
                continue
            }

            resolvedComponents.append(component)
            let candidate = Self.guestURL(root: root, components: resolvedComponents)
            guard Self.isWithinRoot(candidate, root) else { return (nil, -13) }
            let isFinalComponent = pending.isEmpty

            if let attributes = try? Self.lstatAttributes(atPath: candidate.path) {
                let type = attributes[.type] as? FileAttributeType ?? .typeUnknown
                if type == .typeSymbolicLink && (followFinalSymlink || !isFinalComponent) {
                    symlinkDepth += 1
                    guard symlinkDepth <= 40,
                          let target = try? FileManager.default.destinationOfSymbolicLink(atPath: candidate.path),
                          !target.isEmpty else { return (nil, -40) }
                    resolvedComponents.removeLast()
                    if target.hasPrefix("/") { resolvedComponents = [] }
                    let targetComponents: [(value: String, fromSymlinkTarget: Bool)] =
                        target.split(separator: "/", omittingEmptySubsequences: true)
                            .map { (value: String($0), fromSymlinkTarget: true) }
                    pending = targetComponents + pending
                    continue
                }
                if !isFinalComponent && type != .typeDirectory && type != .typeSymbolicLink {
                    return (nil, -20)
                }
            } else if !isFinalComponent {
                return (nil, -2)
            }
        }

        let resolved = Self.guestURL(root: root, components: resolvedComponents)
        guard Self.isWithinRoot(resolved, root) else { return (nil, -13) }
        if path.hasSuffix("/") || path.hasSuffix("/.") || path.hasSuffix("/..") {
            guard Self.isDirectory(resolved) else { return (nil, -20) }
        }
        return (resolved, 0)
    }

    /// Uses POSIX lstat rather than Foundation attributesOfItem, which follows
    /// the final symlink on Darwin. Linux lstat and sandbox path traversal must
    /// inspect the link itself before deciding whether to follow it.
    private static func lstatAttributes(atPath path: String) throws -> [FileAttributeKey: Any] {
#if canImport(Darwin)
        var info = Darwin.stat()
        let result = path.withCString { Darwin.lstat($0, &info) }
        let modificationSeconds = info.st_mtimespec.tv_sec
#elseif canImport(Glibc)
        var info = Glibc.stat()
        let result = path.withCString { Glibc.lstat($0, &info) }
        let modificationSeconds = info.st_mtim.tv_sec
#else
        return try FileManager.default.attributesOfItem(atPath: path)
#endif
        guard result == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(code)
        }

        let mode = UInt32(info.st_mode)
        let fileType: FileAttributeType
        switch mode & 0o170000 {
        case 0o100000: fileType = .typeRegular
        case 0o040000: fileType = .typeDirectory
        case 0o120000: fileType = .typeSymbolicLink
        case 0o140000: fileType = .typeSocket
        case 0o020000: fileType = .typeCharacterSpecial
        case 0o060000: fileType = .typeBlockSpecial
        default: fileType = .typeUnknown
        }

        var attributes: [FileAttributeKey: Any] = [:]
        attributes[.type] = fileType
        attributes[.posixPermissions] = NSNumber(value: mode & 0o7777)
        attributes[.size] = NSNumber(value: info.st_size)
        attributes[.systemNumber] = NSNumber(value: info.st_dev)
        attributes[.systemFileNumber] = NSNumber(value: info.st_ino)
        attributes[.referenceCount] = NSNumber(value: info.st_nlink)
        attributes[.ownerAccountID] = NSNumber(value: info.st_uid)
        attributes[.groupOwnerAccountID] = NSNumber(value: info.st_gid)
        attributes[.modificationDate] = Date(timeIntervalSince1970: TimeInterval(modificationSeconds))
        return attributes
    }

    private static func guestURL(root: URL, components: [String]) -> URL {
        var result = root.standardizedFileURL
        for component in components {
            result = result.appendingPathComponent(component, isDirectory: false)
        }
        return result.standardizedFileURL
    }

    /// Encodes the Linux x86-64 144-byte struct stat layout, not Darwin's host layout.
    private static func linuxStatData(_ attributes: [FileAttributeKey: Any]) -> Data {
        var bytes = [UInt8](repeating: 0, count: 144)

        func storeUInt64(_ value: UInt64, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { raw in
                bytes.replaceSubrange(offset..<(offset + 8), with: raw)
            }
        }

        func storeUInt32(_ value: UInt32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { raw in
                bytes.replaceSubrange(offset..<(offset + 4), with: raw)
            }
        }

        func storeTimespec(_ date: Date?, at offset: Int) {
            let interval = (date ?? Date(timeIntervalSince1970: 0)).timeIntervalSince1970
            let seconds = Int64(floor(interval))
            let nanoseconds = Int64((interval - Double(seconds)) * 1_000_000_000)
            storeUInt64(UInt64(bitPattern: seconds), at: offset)
            storeUInt64(UInt64(bitPattern: nanoseconds), at: offset + 8)
        }

        let fileType = attributes[.type] as? FileAttributeType ?? .typeUnknown
        let typeBits: UInt32
        switch fileType {
        case .typeRegular: typeBits = 0o100000
        case .typeDirectory: typeBits = 0o040000
        case .typeSymbolicLink: typeBits = 0o120000
        case .typeSocket: typeBits = 0o140000
        case .typeCharacterSpecial: typeBits = 0o020000
        case .typeBlockSpecial: typeBits = 0o060000
        default: typeBits = 0
        }

        let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint32Value ?? 0o644
        let size = max(Int64(0), (attributes[.size] as? NSNumber)?.int64Value ?? 0)
        // Foundation does not expose Linux atime/ctime; use mtime for all three timestamps.
        let modificationDate = attributes[.modificationDate] as? Date
        let blocks = UInt64(size / 512 + (size % 512 == 0 ? 0 : 1))

        storeUInt64((attributes[.systemNumber] as? NSNumber)?.uint64Value ?? 0, at: 0)
        storeUInt64((attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0, at: 8)
        storeUInt64((attributes[.referenceCount] as? NSNumber)?.uint64Value ?? 1, at: 16)
        storeUInt32(typeBits | (permissions & 0o7777), at: 24)
        storeUInt32((attributes[.ownerAccountID] as? NSNumber)?.uint32Value ?? 0, at: 28)
        storeUInt32((attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value ?? 0, at: 32)
        storeUInt64(0, at: 40)
        storeUInt64(UInt64(bitPattern: size), at: 48)
        storeUInt64(4096, at: 56)
        storeUInt64(blocks, at: 64)
        storeTimespec(modificationDate, at: 72)
        storeTimespec(modificationDate, at: 88)
        storeTimespec(modificationDate, at: 104)
        return Data(bytes)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        guard let attributes = try? Self.lstatAttributes(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType else { return false }
        return type == .typeSymbolicLink
    }

    private static func isWithinRoot(_ candidate: URL, _ root: URL) -> Bool {
        let path = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }
}
