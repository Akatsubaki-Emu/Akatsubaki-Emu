import Foundation

enum GuestEngineError: Error {
    case invalidState(String)
}

@_silgen_name("isteam_guest_memory_set_allocation_failure_countdown")
func setGuestMemoryAllocationFailureCountdown(_ countdown: Int64)

@main
struct LinuxFileIOTransactionTests {
    private static func syscall(_ dispatcher: LinuxSyscallDispatcher,
                                _ number: UInt64,
                                _ arg0: UInt64 = 0,
                                _ arg1: UInt64 = 0,
                                _ arg2: UInt64 = 0,
                                _ arg3: UInt64 = 0,
                                _ arg4: UInt64 = 0,
                                _ arg5: UInt64 = 0) -> Int64 {
        guard case let .returned(value)? = dispatcher.dispatch(
            number: number,
            arguments: [arg0, arg1, arg2, arg3, arg4, arg5]
        ) else {
            preconditionFailure("Expected a returned Linux file-I/O syscall result.")
        }
        return Int64(bitPattern: value)
    }

    private static func iovec(_ base: UInt64, _ length: UInt64) -> Data {
        var bytes = Data()
        for shift in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: base >> (shift * 8))) }
        for shift in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: length >> (shift * 8))) }
        return bytes
    }

    static func main() throws {
        let page = GuestMemory.pageSize
        let memory = GuestMemory(size: page * 8)
        precondition(memory.isAvailable, "Guest memory allocation failed.")
        precondition(memory.beginMapping(), "Guest permission map could not be enabled.")
        for pageIndex in 0..<4 {
            precondition(memory.map(offset: page * UInt64(pageIndex),
                                    length: page,
                                    permissions: 0x3),
                         "Guest test page could not be mapped read/write.")
        }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranFileIO-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inputURL = root.appendingPathComponent("input.bin")
        let outputURL = root.appendingPathComponent("output.bin")
        try Data("ABCD".utf8).write(to: inputURL)

        let dispatcher = LinuxSyscallDispatcher(memory: memory)
        try dispatcher.configure(programBreak: page * 4, stackBase: page * 7)
        try dispatcher.configureFileSystem(rootDirectory: root, workingDirectory: root)

        let inputPath = Data("/input.bin\0".utf8)
        let outputPath = Data("/output.bin\0".utf8)
        precondition(memory.write(inputPath, offset: 0x100))
        precondition(memory.write(outputPath, offset: 0x200))
        let source = Data("DATA".utf8)
        let sourceAddress = page * 3 + 0x100
        precondition(memory.write(source, offset: sourceAddress))
        precondition(memory.protect(offset: page * 3, length: page, permissions: 0x1),
                     "Read-only source page could not be protected.")

        let atFDCWD = UInt64(bitPattern: Int64(-100))
        let inputFD = syscall(dispatcher, 257, atFDCWD, 0x100, 0, 0)
        precondition(inputFD >= 3, "Guest openat could not open the input file.")

        // pread64 reads from its explicit offset without advancing the shared descriptor offset.
        let preadDestination: UInt64 = 0x300
        precondition(syscall(dispatcher, 17, UInt64(inputFD), preadDestination, 4, 0) == 4,
                     "pread64 must read the requested bytes.")
        precondition(memory.read(offset: preadDestination, length: 4) == Data("ABCD".utf8),
                     "pread64 must copy the expected bytes into guest memory.")
        precondition(syscall(dispatcher, 8, UInt64(inputFD), 0, 1) == 0,
                     "pread64 must not change the descriptor's shared file offset.")
        precondition(syscall(dispatcher, 17, UInt64(inputFD), preadDestination, 4, UInt64.max) == -22,
                     "pread64 must reject a negative signed file offset.")
        precondition(syscall(dispatcher, 17, 999, preadDestination, 4, UInt64.max) == -9,
                     "pread64 must report an invalid descriptor before a negative offset.")
        precondition(syscall(dispatcher, 17, UInt64(inputFD), memory.size, 4, 0) == -14,
                     "pread64 must reject an invalid guest destination.")
        precondition(syscall(dispatcher, 8, UInt64(inputFD), 0, 1) == 0,
                     "A failed pread64 must preserve the descriptor offset.")

        // Descriptor validation must win over an invalid guest buffer, including
        // zero-length operations.
        precondition(syscall(dispatcher, 0, 999, memory.size, 4) == -9,
                     "read must return EBADF before inspecting an invalid buffer.")
        precondition(syscall(dispatcher, 1, 999, memory.size, 4) == -9,
                     "write must return EBADF before inspecting an invalid buffer.")
        precondition(syscall(dispatcher, 0, 999, memory.size, 0) == -9,
                     "zero-length read must still validate the descriptor.")
        precondition(syscall(dispatcher, 1, 999, memory.size, 0) == -9,
                     "zero-length write must still validate the descriptor.")

        // A read-only destination must fail without consuming file bytes.
        let readOnlyDestination = page + 0x100
        precondition(memory.protect(offset: page, length: page, permissions: 0x1))
        precondition(!memory.canWrite(offset: readOnlyDestination, length: 4))
        precondition(syscall(dispatcher, 0, UInt64(inputFD),
                             readOnlyDestination, 4) == -14,
                     "read into a read-only guest page must return EFAULT.")
        precondition(memory.protect(offset: page, length: page, permissions: 0x3))

        // The destination crosses two writable guest pages with no backing pages.
        // Fail the second allocation after the host read, then verify that the
        // filesystem transaction restored its original file offset.
        let destination = page * 2 - 2
        precondition(memory.canWrite(offset: destination, length: 4))
        precondition(memory.allocatedPageCount == 2,
                     "Only the pathname and source pages should have backing storage.")
        setGuestMemoryAllocationFailureCountdown(1)
        let allocationFailureRead = syscall(dispatcher, 0, UInt64(inputFD),
                                            destination, 4)
        setGuestMemoryAllocationFailureCountdown(-1)
        precondition(allocationFailureRead == -14,
                     "A guest backing-page allocation failure must return EFAULT.")
        precondition(memory.read(offset: destination, length: 4) == Data(repeating: 0, count: 4),
                     "A failed cross-page guest write must not expose partial bytes.")
        precondition(memory.allocatedPageCount == 3,
                     "The failed write should allocate only the first backing page.")

        let retryRead = syscall(dispatcher, 0, UInt64(inputFD), destination, 4)
        precondition(retryRead == 4,
                     "A failed guest-memory copy must not consume the host file offset.")
        precondition(memory.read(offset: destination, length: 4) == Data("ABCD".utf8),
                     "Retry must receive the original input bytes.")

        // A valid output descriptor must return EFAULT for an invalid guest
        // source, and then accept a valid read-only source buffer.
        let outputFD = syscall(dispatcher, 257, atFDCWD, 0x200, 0x241, 0o644)
        precondition(outputFD >= 3, "Guest openat could not create the output file.")
        precondition(syscall(dispatcher, 1, UInt64(outputFD), memory.size, 4) == -14,
                     "A valid write descriptor with an invalid guest source must return EFAULT.")
        let emptyOutput = try Data(contentsOf: outputURL)
        precondition(emptyOutput.isEmpty,
                     "A failed guest-source read must not write host file bytes.")
        precondition(syscall(dispatcher, 1, UInt64(outputFD), sourceAddress, 4) == 4,
                     "A valid read-only guest source must be writable to the file.")
        let patchAddress: UInt64 = 0x400
        precondition(memory.write(Data("XY".utf8), offset: patchAddress))
        precondition(syscall(dispatcher, 18, UInt64(outputFD), patchAddress, 2, 1) == 2,
                     "pwrite64 must update the explicit file offset.")
        precondition(syscall(dispatcher, 8, UInt64(outputFD), 0, 1) == 4,
                     "pwrite64 must preserve the descriptor's shared file offset.")
        precondition(syscall(dispatcher, 18, UInt64(outputFD), patchAddress, 2, UInt64.max) == -22,
                     "pwrite64 must reject a negative signed file offset.")
        precondition(syscall(dispatcher, 18, 999, patchAddress, 2, UInt64.max) == -9,
                     "pwrite64 must report an invalid descriptor before a negative offset.")

        precondition(syscall(dispatcher, 72, UInt64(outputFD), 3, 0) == 1,
                     "F_GETFL must report the descriptor's access mode.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 4, 0xC00) == 0,
                     "F_SETFL must update O_APPEND and O_NONBLOCK.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 3, 0) == 0xC01,
                     "F_GETFL must return the updated status flags.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 1, 0) == 0,
                     "New guest descriptors must start without FD_CLOEXEC.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 2, 1) == 0,
                     "F_SETFD must set FD_CLOEXEC.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 1, 0) == 1,
                     "F_GETFD must return FD_CLOEXEC.")
        let duplicateFD = syscall(dispatcher, 72, UInt64(outputFD), 0, 10)
        precondition(duplicateFD >= 10, "F_DUPFD must allocate at or above the requested descriptor.")
        precondition(syscall(dispatcher, 72, UInt64(duplicateFD), 3, 0) == 0xC01,
                     "A duplicate must share the original open-file status flags.")
        precondition(syscall(dispatcher, 72, UInt64(duplicateFD), 4, 0x400) == 0)
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 3, 0) == 0x401,
                     "F_SETFL on a duplicate must update shared O_APPEND/O_NONBLOCK state.")
        let cloexecDuplicateFD = syscall(dispatcher, 72, UInt64(outputFD), 1030, 11)
        precondition(cloexecDuplicateFD >= 11, "F_DUPFD_CLOEXEC must allocate a distinct descriptor.")
        precondition(syscall(dispatcher, 72, UInt64(cloexecDuplicateFD), 1, 0) == 1,
                     "F_DUPFD_CLOEXEC must set FD_CLOEXEC on the new descriptor.")
        let maximumDuplicateFD = syscall(dispatcher, 72, UInt64(outputFD), 0, 1023)
        precondition(maximumDuplicateFD == 1023,
                     "F_DUPFD must allow the last descriptor below RLIMIT_NOFILE.")
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 0, 1024) == -24,
                     "RLIMIT_NOFILE is an exclusive descriptor-number bound.")
        precondition(syscall(dispatcher, 8, UInt64(duplicateFD), 1, 0) == 1,
                     "A duplicated descriptor must update the shared open-file offset.")
        precondition(syscall(dispatcher, 8, UInt64(outputFD), 0, 1) == 1,
                     "The original descriptor must observe the duplicate's file offset.")
        precondition(syscall(dispatcher, 8, UInt64(outputFD), 0, 0) == 0)
        precondition(syscall(dispatcher, 72, UInt64(outputFD), 0, UInt64.max) == -22,
                     "F_DUPFD must reject a negative minimum descriptor.")
        precondition(syscall(dispatcher, 72, 999, 999, 0) == -9,
                     "fcntl must validate the descriptor before rejecting a command.")
        precondition(syscall(dispatcher, 3, UInt64(maximumDuplicateFD)) == 0,
                     "The maximum valid duplicate descriptor must close normally.")

        // ioctl exposes a bounded Linux terminal surface and regular-file FIONREAD.
        precondition(syscall(dispatcher, 16, UInt64(inputFD), 0x541B, 0x900) == 0,
                     "FIONREAD must report bytes remaining in a regular guest file.")
        precondition(memory.read(offset: 0x900, length: 4) == Data([0, 0, 0, 0]),
                     "FIONREAD must report zero bytes when the descriptor is at EOF.")
        precondition(syscall(dispatcher, 8, UInt64(inputFD), 0, 0) == 0,
                     "The FIONREAD fixture must rewind the descriptor before checking remaining bytes.")
        precondition(syscall(dispatcher, 16, UInt64(inputFD), 0x541B, 0x900) == 0)
        precondition(memory.read(offset: 0x900, length: 4) == Data([4, 0, 0, 0]),
                     "FIONREAD must write the remaining byte count as little-endian.")
        precondition(syscall(dispatcher, 16, 1, 0x5413, 0x900) == 0,
                     "TIOCGWINSZ must return the default terminal dimensions.")
        precondition(memory.read(offset: 0x900, length: 8) == Data([24, 0, 80, 0, 0, 0, 0, 0]),
                     "The default terminal must be 24 rows by 80 columns.")
        precondition(memory.write(Data([40, 0, 120, 0, 0, 0, 0, 0]), offset: 0xA00))
        precondition(syscall(dispatcher, 16, 1, 0x5414, 0xA00) == 0,
                     "TIOCSWINSZ must update the guest terminal dimensions.")
        precondition(syscall(dispatcher, 16, 1, 0x5413, 0x900) == 0,
                     "TIOCGWINSZ must return updated terminal dimensions.")
        precondition(memory.read(offset: 0x900, length: 8) == Data([40, 0, 120, 0, 0, 0, 0, 0]))
        precondition(syscall(dispatcher, 16, 1, 0x5401, 0x900) == 0,
                     "TCGETS must expose the Linux termios ABI.")
        precondition(memory.read(offset: 0x900, length: 36)?.count == 36,
                     "TCGETS must write the 36-byte Linux x86-64 kernel termios structure.")
        precondition(syscall(dispatcher, 16, 1, 0x5413, memory.size) == -14,
                     "TIOCGWINSZ must report EFAULT for an invalid guest pointer.")
        precondition(syscall(dispatcher, 16, 999, 0x5413, 0x900) == -9,
                     "ioctl must validate a standard descriptor before the request.")
        precondition(syscall(dispatcher, 16, 1, 0xDEADBEEF, 0x900) == -25,
                     "Unknown terminal requests must report ENOTTY.")

        // readv scatters one file's bytes into multiple guest buffers.
        precondition(syscall(dispatcher, 8, UInt64(inputFD), 0, 0) == 0,
                     "The input descriptor must seek back to its start.")
        let readVectors = Self.iovec(0x700, 2) + Self.iovec(0x800, 2)
        precondition(memory.write(readVectors, offset: 0x340))
        precondition(syscall(dispatcher, 19, UInt64(inputFD), 0x340, 2) == 4,
                     "readv must fill each guest iovec from the same file descriptor.")
        precondition(memory.read(offset: 0x700, length: 2) == Data("AB".utf8))
        precondition(memory.read(offset: 0x800, length: 2) == Data("CD".utf8))

        // writev gathers multiple guest buffers into one sandboxed file write.
        precondition(memory.write(Data("WX".utf8), offset: 0x500))
        precondition(memory.write(Data("YZ".utf8), offset: 0x600))
        let writeVectors = Self.iovec(0x500, 2) + Self.iovec(0x600, 2)
        precondition(memory.write(writeVectors, offset: 0x300))
        precondition(syscall(dispatcher, 8, UInt64(outputFD), 0, 0) == 0,
                     "The output descriptor must seek to zero before testing O_APPEND.")
        precondition(syscall(dispatcher, 20, UInt64(outputFD), 0x300, 2) == 4,
                     "writev must write file-backed descriptors, not only stdout/stderr.")
        precondition(syscall(dispatcher, 19, 999, memory.size, 1) == -9,
                     "readv must validate its descriptor before reading an invalid iovec table.")
        precondition(syscall(dispatcher, 20, 999, memory.size, 1) == -9,
                     "writev must validate its descriptor before reading an invalid iovec table.")
        precondition(syscall(dispatcher, 1, UInt64(outputFD), memory.size, 0) == 0,
                     "A zero-length write to a valid descriptor must succeed.")
        precondition(syscall(dispatcher, 3, UInt64(inputFD)) == 0)
        precondition(syscall(dispatcher, 3, UInt64(duplicateFD)) == 0)
        precondition(syscall(dispatcher, 3, UInt64(cloexecDuplicateFD)) == 0)
        precondition(syscall(dispatcher, 3, UInt64(outputFD)) == 0)
        let finalOutput = try Data(contentsOf: outputURL)
        precondition(finalOutput == Data("DXYAWXYZ".utf8),
                     "pwrite64 preserves the shared offset and writev appends at that offset.")

        print("Linux guest file-I/O descriptor ordering, invalid-buffer rollback and allocation-failure offset preservation passed.")
    }
}
