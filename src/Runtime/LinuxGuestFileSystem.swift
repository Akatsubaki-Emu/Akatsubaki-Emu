import Foundation

/// Sandboxed Linux file descriptors for the diagnostic x86-64 guest runtime.
/// Guest absolute paths are rooted at the imported game's directory; ".." and
/// symbolic-link traversal are rejected so a guest cannot escape its app-owned files.
final class LinuxGuestFileSystem {
    private struct Descriptor {
        let handle: FileHandle?
        let url: URL
        let readable: Bool
        let writable: Bool
        let append: Bool
        let isDirectory: Bool
    }

    private let lock = NSLock()
    private var rootURL: URL?
    private var initialWorkingDirectoryURL: URL?
    private var workingDirectoryURL: URL?
    private var descriptors: [UInt64: Descriptor] = [:]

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

        let (resolved, resolveError) = resolvePath(path, base: base, root: root)
        guard let url = resolved else { return resolveError }

        let fileManager = FileManager.default
        var isDirectory = false
        var exists = fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if exists && Self.isSymbolicLink(url) { return -40 }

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
        if requireDirectory && !isDirectory { return -20 }
        if isDirectory && accessMode != 0 { return -21 }
        if truncate && accessMode == 0 { return -22 }

        var handle: FileHandle?
        if !isDirectory {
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

        guard let guestDescriptor = (3...1024).first(where: { descriptors[UInt64($0)] == nil }) else {
            try? handle?.close()
            return -24
        }
        descriptors[UInt64(guestDescriptor)] = Descriptor(
            handle: handle,
            url: url,
            readable: accessMode == 0 || accessMode == 2,
            writable: accessMode == 1 || accessMode == 2,
            append: append,
            isDirectory: isDirectory
        )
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

    func close(fd: UInt64) -> Int64 {
        lock.lock()
        guard let descriptor = descriptors.removeValue(forKey: fd) else {
            lock.unlock()
            return -9
        }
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
        guard !descriptor.isDirectory, let handle = descriptor.handle else { return -21 }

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

    private func resolvePath(_ path: String, base: URL, root: URL) -> (URL?, Int64) {
        guard !path.isEmpty, !path.contains("\0") else { return (nil, -22) }
        var current = path.hasPrefix("/") ? root : base
        guard Self.isWithinRoot(current, root) else { return (nil, -13) }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        for component in components {
            let name = String(component)
            if name == "." { continue }
            if name == ".." { return (nil, -13) }
            current = current.appendingPathComponent(name, isDirectory: false).standardizedFileURL
            guard Self.isWithinRoot(current, root) else { return (nil, -13) }
            if Self.isSymbolicLink(current) { return (nil, -40) }
        }
        return (current, 0)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attributes[.type] as? FileAttributeType else { return false }
        return type == .typeSymbolicLink
    }

    private static func isWithinRoot(_ candidate: URL, _ root: URL) -> Bool {
        let path = candidate.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }
}
