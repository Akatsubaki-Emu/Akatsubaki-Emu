import Foundation

struct LinuxAlternateSignalStackSnapshot {
    let base: UInt64
    let size: UInt64
    let flags: UInt32
    let activeDepth: Int
}

struct LinuxSignalActionSnapshot {
    let handler: UInt64
    let flags: UInt64
    let restorer: UInt64
    let mask: UInt64
}

final class LinuxSyscallDispatcher {
    private struct AlternateSignalStackState {
        struct Snapshot {
            let base: UInt64
            let size: UInt64
            let flags: UInt32
        }

        var base: UInt64 = 0
        var size: UInt64 = 0
        var flags: UInt32 = 2 // SS_DISABLE
        var activeDepth = 0
        var autodisarmedPrevious: Snapshot?

        static let disabled = AlternateSignalStackState()

        var reported: (base: UInt64, size: UInt64, flags: UInt32) {
            if flags & 2 != 0 {
                return (0, 0, 2)
            }
            if activeDepth > 0 && autodisarmedPrevious == nil {
                return (base, size, 1) // SS_ONSTACK
            }
            return (base, size, flags)
        }

        mutating func beginDelivery() {
            if activeDepth == 0 && flags & 2 == 0 && flags & 0x8000_0000 != 0 {
                autodisarmedPrevious = Snapshot(base: base, size: size, flags: flags)
                base = 0
                size = 0
                flags = 2
            }
            activeDepth += 1
        }

        mutating func endDelivery() {
            guard activeDepth > 0 else { return }
            activeDepth -= 1
            if activeDepth == 0, let previous = autodisarmedPrevious {
                base = previous.base
                size = previous.size
                flags = previous.flags
                autodisarmedPrevious = nil
            }
        }

        mutating func replace(base: UInt64, size: UInt64, flags: UInt32) {
            self.base = base
            self.size = size
            self.flags = flags
        }
    }

    enum Outcome {
        case returned(UInt64)
        case exited(Int32)
        case paused
    }

    private struct PendingSleep {
        let syscallNumber: UInt64
        let clock: UInt64
        let flags: UInt64
        let requestAddress: UInt64
        let remainingAddress: UInt64
        var deadline: TimeInterval
    }

    private let memory: GuestMemory
    private let log: EmulationLog
    private let fileSystem: LinuxGuestFileSystem
    private var initialProgramBreak: UInt64 = 0
    private var programBreak: UInt64 = 0
    private var mmapCursor: UInt64 = 0
    private var minimumMmapCursor: UInt64 = 0
    private var stackBase: UInt64 = 0
    private var mappedRanges: [Range<UInt64>] = []
    private var closedStandardDescriptorMask: UInt8 = 0
    private var standardDescriptorCloseOnExecMask: UInt8 = 0
    private var standardDescriptorNonBlockingMask: UInt8 = 0
    private let standardInputCondition = NSCondition()
    private var standardInputBuffer = Data()
    private var standardInputClosed = false
    private var standardInputInterrupted = false
    private var standardInputPauseRequested = false
    private var sleepInterrupted = false
    private var sleepStopPending = false
    private var sleepPauseRequested = false
    private var sleepPauseStartedAt: TimeInterval?
    private var pendingSleep: PendingSleep?
    private var signalActions: [UInt64: Data] = [:]
    private var blockedSignalMask: UInt64 = 0
    private var alternateSignalStack = AlternateSignalStackState.disabled
    private var clearChildTIDAddress: UInt64 = 0
    private var robustListHeadAddress: UInt64 = 0
    private var robustListLength: UInt64 = 0
    private static let maximumStandardInputBytes = 65_536
    private static let kernelSignalActionSize = 32
    private static let kernelSignalSetSize: UInt64 = 8
    private static let unmaskableSignalMask: UInt64 = (UInt64(1) << 8) | (UInt64(1) << 18)
    private static let defaultLinuxTermios: Data = {
        var data = Data()
        for value: UInt32 in [0x500, 0x5, 0xBF, 0x8A3B] {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(0)
        data.append(contentsOf: [3, 28, 127, 21, 4, 0, 1, 0, 17, 19, 26, 0, 18, 15, 23, 22, 0, 0, 0])
        return data
    }()

    private var terminalWindowSize = Data([24, 0, 80, 0, 0, 0, 0, 0])
    private var terminalAttributes = LinuxSyscallDispatcher.defaultLinuxTermios

    init(memory: GuestMemory, log: EmulationLog = .shared) {
        self.memory = memory
        self.log = log
        self.fileSystem = LinuxGuestFileSystem()
    }

    func configure(programBreak: UInt64, stackBase: UInt64) throws {
        let initial = Self.alignUp(programBreak)
        guard initial <= memory.size, stackBase <= memory.size,
              initial <= stackBase, stackBase >= 4096 else {
            throw GuestEngineError.invalidState("The Linux heap/stack layout is outside guest memory.")
        }
        initialProgramBreak = initial
        self.programBreak = initial
        self.stackBase = stackBase
        let (rawCursor, overflow) = initial.addingReportingOverflow(0x10000)
        let minimumCursor = overflow ? UInt64.max : Self.alignUp(rawCursor)
        minimumMmapCursor = minimumCursor
        let preferred = max(minimumCursor, 0x10000000)
        mmapCursor = preferred < stackBase ? preferred : minimumCursor
        mappedRanges.removeAll(keepingCapacity: true)
        closedStandardDescriptorMask = 0
        standardDescriptorCloseOnExecMask = 0
        standardDescriptorNonBlockingMask = 0
        signalActions.removeAll(keepingCapacity: true)
        blockedSignalMask = 0
        alternateSignalStack = .disabled
        clearChildTIDAddress = 0
        robustListHeadAddress = 0
        robustListLength = 0
        fileSystem.reset()
        resetStandardInputState()
    }

    func reset() {
        let heapStart = Self.alignUp(initialProgramBreak)
        let heapEnd = Self.alignUp(programBreak)
        if heapEnd > heapStart {
            _ = memory.unmap(offset: heapStart, length: heapEnd - heapStart)
        }
        for range in mappedRanges {
            _ = memory.unmap(offset: range.lowerBound, length: range.upperBound - range.lowerBound)
        }
        programBreak = initialProgramBreak
        mappedRanges.removeAll(keepingCapacity: true)
        closedStandardDescriptorMask = 0
        standardDescriptorCloseOnExecMask = 0
        standardDescriptorNonBlockingMask = 0
        signalActions.removeAll(keepingCapacity: true)
        blockedSignalMask = 0
        alternateSignalStack = .disabled
        clearChildTIDAddress = 0
        robustListHeadAddress = 0
        robustListLength = 0
        fileSystem.reset()
        resetStandardInputState()
        let (rawCursor, overflow) = initialProgramBreak.addingReportingOverflow(0x10000)
        let minimumCursor = overflow ? UInt64.max : Self.alignUp(rawCursor)
        minimumMmapCursor = minimumCursor
        let preferred = max(minimumCursor, 0x10000000)
        mmapCursor = preferred < stackBase ? preferred : minimumCursor
    }

    func configureFileSystem(rootDirectory: URL, workingDirectory: URL) throws {
        try fileSystem.configure(rootDirectory: rootDirectory, workingDirectory: workingDirectory)
    }

    func resetFileSystem() {
        fileSystem.reset()
    }

    private func resetStandardInputState() {
        standardInputCondition.lock()
        standardInputBuffer.removeAll(keepingCapacity: true)
        standardInputClosed = false
        standardInputInterrupted = false
        standardInputPauseRequested = false
        sleepInterrupted = false
        sleepStopPending = false
        sleepPauseRequested = false
        sleepPauseStartedAt = nil
        pendingSleep = nil
        terminalWindowSize = Data([24, 0, 80, 0, 0, 0, 0, 0])
        terminalAttributes = Self.defaultLinuxTermios
        standardInputCondition.broadcast()
        standardInputCondition.unlock()
    }

    private func writeIoctlData(_ data: Data, at address: UInt64) -> UInt64 {
        guard memory.canWrite(offset: address, length: data.count),
              memory.write(data, offset: address) else { return errno(14) }
        return 0
    }

    /// Bounded Linux terminal/file ioctl support; host file descriptors never escape the sandbox.
    private func ioctl(fd: UInt64, request: UInt64, argument: UInt64) -> UInt64 {
        if fd > 2 {
            guard request == 0x541B else {
                let validation = fileSystem.availableBytes(fd: fd)
                return validation < 0 ? UInt64(bitPattern: validation) : errno(25)
            }
            let available = fileSystem.availableBytes(fd: fd)
            guard available >= 0 else { return UInt64(bitPattern: available) }
            var value = UInt32(clamping: available).littleEndian
            let data = withUnsafeBytes(of: &value) { Data($0) }
            return writeIoctlData(data, at: argument)
        }

        guard !isStandardDescriptorClosed(fd) else { return errno(9) }
        switch request {
        case 0x5413: // TIOCGWINSZ
            return writeIoctlData(terminalWindowSize, at: argument)
        case 0x5414: // TIOCSWINSZ
            guard let data = memory.read(offset: argument, length: 8) else { return errno(14) }
            terminalWindowSize = data
            return 0
        case 0x541B: // FIONREAD
            let available: Int
            if fd == 0 {
                standardInputCondition.lock()
                available = standardInputBuffer.count
                standardInputCondition.unlock()
            } else {
                available = 0
            }
            var value = UInt32(clamping: available).littleEndian
            let data = withUnsafeBytes(of: &value) { Data($0) }
            return writeIoctlData(data, at: argument)
        case 0x5401: // TCGETS
            return writeIoctlData(terminalAttributes, at: argument)
        case 0x5402, 0x5403, 0x5404: // TCSETS, TCSETSW, TCSETSF
            guard let data = memory.read(offset: argument, length: Self.defaultLinuxTermios.count) else {
                return errno(14)
            }
            terminalAttributes = data
            return 0
        default:
            return errno(25) // ENOTTY
        }
    }

    /// Queue bytes for guest file descriptor 0 without allowing unbounded host memory growth.
    @discardableResult
    func enqueueStandardInput(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        standardInputCondition.lock()
        defer { standardInputCondition.unlock() }
        guard !standardInputClosed else { return 0 }
        let remaining = Self.maximumStandardInputBytes - standardInputBuffer.count
        guard data.count <= remaining else { return 0 }
        standardInputBuffer.append(data)
        standardInputCondition.signal()
        return data.count
    }

    /// Deliver EOF after any queued bytes have been consumed.
    func closeStandardInput() {
        standardInputCondition.lock()
        standardInputClosed = true
        standardInputCondition.broadcast()
        standardInputCondition.unlock()
    }

    /// Wake a guest blocked in read(0, ...) when the runtime is stopped.
    func interruptStandardInputRead() {
        standardInputCondition.lock()
        standardInputInterrupted = true
        standardInputPauseRequested = false
        sleepInterrupted = true
        sleepStopPending = pendingSleep != nil
        sleepPauseRequested = false
        sleepPauseStartedAt = nil
        standardInputCondition.broadcast()
        standardInputCondition.unlock()
    }

    /// Wake a guest blocked in read(0) for a pause without delivering EINTR.
    func pauseStandardInputRead() {
        standardInputCondition.lock()
        if !standardInputInterrupted {
            standardInputPauseRequested = true
            sleepPauseRequested = true
            if sleepPauseStartedAt == nil {
                sleepPauseStartedAt = ProcessInfo.processInfo.systemUptime
            }
        }
        standardInputCondition.broadcast()
        standardInputCondition.unlock()
    }

    func clearStandardInputPause() {
        standardInputCondition.lock()
        standardInputPauseRequested = false
        sleepPauseRequested = false
        if let pauseStartedAt = sleepPauseStartedAt, var pending = pendingSleep {
            pending.deadline += max(0, ProcessInfo.processInfo.systemUptime - pauseStartedAt)
            pendingSleep = pending
        }
        sleepPauseStartedAt = nil
        standardInputCondition.broadcast()
        standardInputCondition.unlock()
    }

    func clearStandardInputInterrupt() {
        standardInputCondition.lock()
        standardInputInterrupted = false
        sleepInterrupted = false
        standardInputCondition.unlock()
    }

    private func readStandardInput(address: UInt64, requested: UInt64) -> Outcome {
        guard requested <= UInt64(Int.max) else { return .returned(errno(22)) }
        if requested == 0 { return .returned(0) }
        standardInputCondition.lock()
        while standardInputBuffer.isEmpty && !standardInputClosed &&
              !standardInputInterrupted && !standardInputPauseRequested {
            if standardDescriptorNonBlockingMask & 0x1 != 0 {
                standardInputCondition.unlock()
                return .returned(errno(11))
            }
            standardInputCondition.wait()
        }
        if standardInputInterrupted {
            standardInputInterrupted = false
            standardInputCondition.unlock()
            return .returned(errno(4))
        }
        if standardInputPauseRequested {
            standardInputPauseRequested = false
            standardInputCondition.unlock()
            return .paused
        }
        guard !standardInputBuffer.isEmpty else {
            standardInputCondition.unlock()
            return .returned(0)
        }
        let count = min(Int(requested), standardInputBuffer.count)
        let bytes = Data(standardInputBuffer.prefix(count))
        guard memory.write(bytes, offset: address) else {
            standardInputCondition.unlock()
            return .returned(errno(14))
        }
        standardInputBuffer.removeSubrange(0..<count)
        standardInputCondition.unlock()
        return .returned(UInt64(count))
    }

    func dispatch(number: UInt64, arguments: [UInt64]) -> Outcome? {
        guard arguments.count >= 6 else { return nil }
        return dispatch(number: number, arg0: arguments[0], arg1: arguments[1],
                        arg2: arguments[2], arg3: arguments[3],
                        arg4: arguments[4], arg5: arguments[5])
    }

    func dispatch(number: UInt64, arg0: UInt64, arg1: UInt64, arg2: UInt64,
                  arg3: UInt64, arg4: UInt64, arg5: UInt64) -> Outcome? {
        switch number {
        case 4, 6:
            guard let path = readCString(at: arg0) else { return .returned(errno(14)) }
            let atFDCWD = UInt64(bitPattern: Int64(-100))
            let flags: UInt64 = number == 6 ? 0x100 : 0
            let (result, data) = fileSystem.statAt(directoryDescriptor: atFDCWD, path: path, flags: flags)
            guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
            guard memory.canWrite(offset: arg1, length: data.count),
                  memory.write(data, offset: arg1) else { return .returned(errno(14)) }
            return .returned(0)
        case 5:
            let statData: Data
            if arg0 <= 2 {
                guard !isStandardDescriptorClosed(arg0) else { return .returned(errno(9)) }
                statData = LinuxGuestFileSystem.standardDescriptorStatData()
            } else {
                let (result, data) = fileSystem.stat(fd: arg0)
                guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
                statData = data
            }
            guard memory.canWrite(offset: arg1, length: statData.count),
                  memory.write(statData, offset: arg1) else { return .returned(errno(14)) }
            return .returned(0)
        case 262:
            guard let path = readCString(at: arg1) else { return .returned(errno(14)) }
            let statData: Data
            if path.isEmpty && arg0 <= 2 && arg3 & 0x1000 != 0 {
                guard !isStandardDescriptorClosed(arg0) else { return .returned(errno(9)) }
                statData = LinuxGuestFileSystem.standardDescriptorStatData()
            } else {
                let (result, data) = fileSystem.statAt(directoryDescriptor: arg0, path: path, flags: arg3)
                guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
                statData = data
            }
            guard memory.canWrite(offset: arg2, length: statData.count),
                  memory.write(statData, offset: arg2) else { return .returned(errno(14)) }
            return .returned(0)
        case 332:
            guard let path = readCString(at: arg1) else { return .returned(errno(14)) }
            let allowedFlags: UInt64 = 0x100 | 0x800 | 0x1000 | 0x2000 | 0x4000
            guard arg2 & ~allowedFlags == 0, arg2 & 0x6000 != 0x6000 else {
                return .returned(errno(22))
            }
            let statData: Data
            if path.isEmpty && arg0 <= 2 && arg2 & 0x1000 != 0 {
                guard !isStandardDescriptorClosed(arg0) else { return .returned(errno(9)) }
                statData = LinuxGuestFileSystem.standardDescriptorStatData()
            } else {
                let statFlags = arg2 & (0x100 | 0x800 | 0x1000)
                let (result, data) = fileSystem.statAt(
                    directoryDescriptor: arg0, path: path, flags: statFlags
                )
                guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
                statData = data
            }
            guard let output = linuxStatxData(from: statData) else { return .returned(errno(5)) }
            guard memory.canWrite(offset: arg4, length: output.count),
                  memory.write(output, offset: arg4) else { return .returned(errno(14)) }
            return .returned(0)
        case 21:
            guard let path = readCString(at: arg0) else { return .returned(errno(14)) }
            guard arg1 & ~UInt64(0x7) == 0 else { return .returned(errno(22)) }
            let atFDCWD = UInt64(bitPattern: Int64(-100))
            let (result, data) = fileSystem.statAt(directoryDescriptor: atFDCWD, path: path, flags: 0)
            guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
            let mode = linuxStatMode(data)
            if arg1 & 0x1 != 0 && mode & 0o170000 == 0o100000 && mode & 0o111 == 0 {
                return .returned(errno(13))
            }
            return .returned(0)
        case 267:
            guard let path = readCString(at: arg1) else { return .returned(errno(14)) }
            let (result, data) = fileSystem.readLinkAt(directoryDescriptor: arg0, path: path, maxBytes: arg3)
            guard result >= 0, let data else { return .returned(UInt64(bitPattern: result)) }
            guard memory.canWrite(offset: arg2, length: data.count),
                  memory.write(data, offset: arg2) else { return .returned(errno(14)) }
            return .returned(UInt64(result))
        case 269:
            guard let path = readCString(at: arg1) else { return .returned(errno(14)) }
            guard arg2 & ~UInt64(0x7) == 0 else { return .returned(errno(22)) }
            let allowedFlags: UInt64 = 0x100 | 0x200 | 0x800 | 0x1000
            guard arg3 & ~allowedFlags == 0 else { return .returned(errno(22)) }
            let statFlags = arg3 & (0x100 | 0x800 | 0x1000)
            let statData: Data
            if path.isEmpty && arg0 <= 2 && statFlags & 0x1000 != 0 {
                guard !isStandardDescriptorClosed(arg0) else { return .returned(errno(9)) }
                statData = LinuxGuestFileSystem.standardDescriptorStatData()
            } else {
                let (result, data) = fileSystem.statAt(directoryDescriptor: arg0, path: path, flags: statFlags)
                guard result == 0, let data else { return .returned(UInt64(bitPattern: result)) }
                statData = data
            }
            let mode = linuxStatMode(statData)
            if arg2 & 0x1 != 0 && mode & 0o170000 == 0o100000 && mode & 0o111 == 0 {
                return .returned(errno(13))
            }
            return .returned(0)
        case 0:
            if arg0 == 0 {
                guard !isStandardDescriptorClosed(arg0) else { return .returned(errno(9)) }
                return readStandardInput(address: arg1, requested: arg2)
            }
            let result = fileSystem.readIntoGuest(fd: arg0, count: arg2) { bytes in
                self.memory.canWrite(offset: arg1, length: bytes.count)
                    && self.memory.write(bytes, offset: arg1)
            }
            return .returned(UInt64(bitPattern: result))
        case 16:
            return .returned(ioctl(fd: arg0, request: arg1, argument: arg2))
        case 17:
            let result = fileSystem.readAtIntoGuest(fd: arg0, offset: Int64(bitPattern: arg3), count: arg2) { bytes in
                self.memory.canWrite(offset: arg1, length: bytes.count)
                    && self.memory.write(bytes, offset: arg1)
            }
            return .returned(UInt64(bitPattern: result))
        case 18:
            let result = fileSystem.writeAtFromGuest(fd: arg0, offset: Int64(bitPattern: arg3), count: arg2) { count in
                self.memory.read(offset: arg1, length: count)
            }
            return .returned(UInt64(bitPattern: result))
        case 1:
            let descriptor = arg0
            let address = arg1
            let requested = arg2
            if descriptor == 1 || descriptor == 2 {
                guard !isStandardDescriptorClosed(descriptor) else { return .returned(errno(9)) }
                if requested == 0 { return .returned(0) }
                guard requested <= 1_048_576, requested <= UInt64(Int.max),
                      let bytes = memory.read(offset: address, length: Int(requested)) else {
                    return .returned(errno(14))
                }
                logGuestOutput(bytes, descriptor: descriptor)
                return .returned(requested)
            }
            let result = fileSystem.writeFromGuest(fd: descriptor, count: requested) { count in
                self.memory.read(offset: address, length: count)
            }
            return .returned(UInt64(bitPattern: result))
        case 19:
            return readVector(descriptor: arg0, vectors: arg1, count: arg2)
        case 20:
            return .returned(writeVector(descriptor: arg0, vectors: arg1, count: arg2))
        case 3:
            if arg0 > 2 {
                return .returned(UInt64(bitPattern: fileSystem.close(fd: arg0)))
            }
            let bit = UInt8(1) << UInt8(arg0)
            guard closedStandardDescriptorMask & bit == 0 else { return .returned(errno(9)) }
            closedStandardDescriptorMask |= bit
            return .returned(0)
        case 8:
            let result = fileSystem.seek(fd: arg0, offset: Int64(bitPattern: arg1), whence: arg2)
            return .returned(UInt64(bitPattern: result))
        case 9:
            if arg3 & 0x20 != 0 {
                guard arg4 == UInt64.max, arg5 == 0 else { return .returned(errno(22)) }
                return .returned(mapAnonymous(address: arg0, length: arg1, protection: arg2, flags: arg3))
            }
            return .returned(mapFilePrivate(
                address: arg0, length: arg1, protection: arg2, flags: arg3,
                descriptor: arg4, fileOffset: arg5
            ))
        case 10:
            return .returned(protect(address: arg0, length: arg1, protection: arg2))
        case 11:
            return .returned(unmap(address: arg0, length: arg1))
        case 12:
            return .returned(setBreak(arg0))
        case 13:
            return .returned(dispatchRTSigaction(signal: arg0, actionAddress: arg1, oldActionAddress: arg2, signalSetSize: arg3))
        case 14:
            return .returned(dispatchRTSigprocmask(how: arg0, setAddress: arg1, oldSetAddress: arg2, signalSetSize: arg3))
        case 131:
            return .returned(dispatchSigaltstack(stackAddress: arg0, oldStackAddress: arg1))
        case 127:
            return .returned(dispatchRTSigpending(setAddress: arg0, signalSetSize: arg1))
        case 24: // sched_yield: the diagnostic runtime currently schedules one guest thread.
            return .returned(0)
        case 203: // sched_setaffinity: the guest process has one available virtual CPU (CPU 0).
            guard arg0 == 0 || arg0 == 1 else { return .returned(errno(3)) }
            guard arg1 >= 8 else { return .returned(errno(22)) }
            guard let requestedMask = memory.readUInt64(offset: arg2) else {
                return .returned(errno(14))
            }
            // Match Linux cpuset intersection: unknown CPU bits are dropped, but
            // a request with no available CPU is rejected.
            guard requestedMask & 1 != 0 else { return .returned(errno(22)) }
            return .returned(0)
        case 204: // sched_getaffinity: expose the one-vCPU mask in Linux's 8-byte minimum.
            guard arg0 == 0 || arg0 == 1 else { return .returned(errno(3)) }
            // x86-64 Linux requires cpusetsize to be a whole unsigned-long word.
            guard arg1 >= 8, (arg1 & 7) == 0 else { return .returned(errno(22)) }
            guard memory.writeUInt64(1, offset: arg2) else { return .returned(errno(14)) }
            return .returned(8)
        case 28:
            return .returned(validateRange(address: arg0, length: arg1))
        case 39, 186:
            return .returned(1)
        case 63:
            return .returned(writeLinuxUtsName(at: arg0))
        case 72:
            return .returned(UInt64(bitPattern: fcntl(fd: arg0, command: arg1, argument: arg2)))
        case 79:
            guard let path = fileSystem.currentWorkingDirectoryData() else { return .returned(errno(2)) }
            guard arg1 >= UInt64(path.count) else { return .returned(errno(34)) }
            guard memory.write(path, offset: arg0) else { return .returned(errno(14)) }
            return .returned(arg0)
        case 80:
            guard let path = readCString(at: arg0) else { return .returned(errno(14)) }
            return .returned(UInt64(bitPattern: fileSystem.changeDirectory(path)))
        case 96:
            return .returned(writeTimeval(at: arg0, timezone: arg1))
        case 97:
            return .returned(writeResourceLimit(resource: arg0, at: arg1))
        case 102, 104, 107, 108:
            return .returned(0)
        case 110: // getppid: the isolated guest process is the namespace's first process.
            return .returned(0)
        case 111: // getpgrp
            return .returned(1)
        case 115: // getgroups: the diagnostic guest has no supplementary groups.
            guard Int64(bitPattern: arg0) >= 0 else { return .returned(errno(22)) }
            return .returned(0)
        case 118: // getresuid
            let uidAddresses = [arg0, arg1, arg2].filter { $0 != 0 }
            guard uidAddresses.allSatisfy({ memory.canWrite(offset: $0, length: 4) }) else {
                return .returned(errno(14))
            }
            for address in uidAddresses {
                guard memory.writeUInt32(0, offset: address) else { return .returned(errno(14)) }
            }
            return .returned(0)
        case 120: // getresgid
            let gidAddresses = [arg0, arg1, arg2].filter { $0 != 0 }
            guard gidAddresses.allSatisfy({ memory.canWrite(offset: $0, length: 4) }) else {
                return .returned(errno(14))
            }
            for address in gidAddresses {
                guard memory.writeUInt32(0, offset: address) else { return .returned(errno(14)) }
            }
            return .returned(0)
        case 121: // getpgid
            guard arg0 == 0 || arg0 == 1 else { return .returned(errno(3)) }
            return .returned(1)
        case 124: // getsid
            guard arg0 == 0 || arg0 == 1 else { return .returned(errno(3)) }
            return .returned(1)
        case 202:
            return .returned(dispatchFutex(address: arg0, operationAndFlags: arg1,
                                           expectedValue: arg2, bitset: arg5))
        case 217:
            let result = fileSystem.readDirectoryEntriesIntoGuest(fd: arg0, count: arg2) { data in
                self.memory.canWrite(offset: arg1, length: data.count)
                    && self.memory.write(data, offset: arg1)
            }
            return .returned(UInt64(bitPattern: result))
        case 218: // set_tid_address
            return .returned(setClearChildTID(address: arg0))
        case 35: // nanosleep
            return dispatchNanosleep(request: arg0, remaining: arg1)
        case 228:
            return .returned(writeTimespec(clock: arg0, at: arg1))
        case 230: // clock_nanosleep
            return dispatchClockNanosleep(clock: arg0, flags: arg1, request: arg2, remaining: arg3)
        case 231, 60:
            return .exited(terminateGuest(status: Int32(arg0 & 0xFF)))
        case 273: // set_robust_list
            return .returned(setRobustList(head: arg0, length: arg1))
        case 274: // get_robust_list
            return .returned(getRobustList(pid: arg0, headAddress: arg1, lengthAddress: arg2))
        case 302:
            return .returned(dispatchPrlimit64(pid: arg0, resource: arg1, newLimit: arg2, oldLimit: arg3))
        case 309: // getcpu: this isolated runtime exposes one virtual CPU on NUMA node zero.
            guard (arg0 == 0 || memory.canWrite(offset: arg0, length: 4)),
                  (arg1 == 0 || memory.canWrite(offset: arg1, length: 4)) else {
                return .returned(errno(14))
            }
            if arg0 != 0 && !memory.writeUInt32(0, offset: arg0) {
                return .returned(errno(14))
            }
            if arg1 != 0 && !memory.writeUInt32(0, offset: arg1) {
                return .returned(errno(14))
            }
            return .returned(0)
        case 318:
            return .returned(getRandom(at: arg0, length: arg1, flags: arg2))
        case 257:
            guard let path = readCString(at: arg1) else { return .returned(errno(14)) }
            let result = fileSystem.openAt(directoryDescriptor: arg0, path: path, flags: arg2, mode: arg3)
            return .returned(UInt64(bitPattern: result))
        case 334:
            return .returned(errno(38))
        default:
            // Linux syscall numbers unknown to this bounded dispatcher must
            // fail with -ENOSYS so libc can probe optional kernel interfaces.
            return .returned(errno(38))
        }
    }


    private func setClearChildTID(address: UInt64) -> UInt64 {
        if address != 0 && !memory.canWrite(offset: address, length: 4) { return errno(14) }
        clearChildTIDAddress = address
        return 1
    }

    private func setRobustList(head: UInt64, length: UInt64) -> UInt64 {
        guard length == 24 else { return errno(22) }
        guard head != 0, memory.read(offset: head, length: 24) != nil else { return errno(14) }
        robustListHeadAddress = head
        robustListLength = length
        return 0
    }

    private func getRobustList(pid: UInt64, headAddress: UInt64, lengthAddress: UInt64) -> UInt64 {
        guard pid == 0 || pid == 1 else { return errno(3) }
        guard memory.canWrite(offset: headAddress, length: 8),
              memory.canWrite(offset: lengthAddress, length: 8) else { return errno(14) }
        guard memory.writeUInt64(robustListHeadAddress, offset: headAddress),
              memory.writeUInt64(robustListLength, offset: lengthAddress) else { return errno(14) }
        return 0
    }

    private func releaseRobustFutex(at node: UInt64, futexOffset: Int64) {
        let futexAddress: UInt64
        if futexOffset >= 0 {
            let (address, overflow) = node.addingReportingOverflow(UInt64(futexOffset))
            guard !overflow else { return }
            futexAddress = address
        } else {
            let magnitude = UInt64(-(futexOffset + 1)) + 1
            guard node >= magnitude else { return }
            futexAddress = node - magnitude
        }
        guard let value = memory.readUInt32(offset: futexAddress),
              value & 0x3FFF_FFFF == 1 else { return }
        let ownerDied = (value & 0x8000_0000) | 0x4000_0000
        _ = memory.writeUInt32(ownerDied, offset: futexAddress)
    }

    private func cleanupRobustList() {
        guard robustListHeadAddress != 0, robustListLength == 24,
              let firstNode = memory.readUInt64(offset: robustListHeadAddress),
              let offsetBits = memory.readUInt64(offset: robustListHeadAddress + 8),
              let pendingNode = memory.readUInt64(offset: robustListHeadAddress + 16) else { return }
        let listHead = robustListHeadAddress + 8
        let futexOffset = Int64(bitPattern: offsetBits)
        var node = firstNode
        var visited = Set<UInt64>()
        for _ in 0..<2048 {
            if node == 0 || node == listHead || !visited.insert(node).inserted { break }
            releaseRobustFutex(at: node, futexOffset: futexOffset)
            guard let next = memory.readUInt64(offset: node) else { break }
            node = next
        }
        if pendingNode != 0 && !visited.contains(pendingNode) {
            releaseRobustFutex(at: pendingNode, futexOffset: futexOffset)
        }
        robustListHeadAddress = 0
        robustListLength = 0
    }

    private func terminateGuest(status: Int32) -> Int32 {
        cleanupRobustList()
        if clearChildTIDAddress != 0 {
            _ = memory.writeUInt32(0, offset: clearChildTIDAddress)
            clearChildTIDAddress = 0
        }
        return status
    }

    private func dispatchFutex(address: UInt64, operationAndFlags: UInt64,
                               expectedValue: UInt64, bitset: UInt64) -> UInt64 {
        let operation = operationAndFlags & 0x7F
        let flags = operationAndFlags & ~UInt64(0x7F)
        let supportedFlags: UInt64 = 0x80 | 0x100 // PRIVATE and CLOCK_REALTIME
        guard flags & ~supportedFlags == 0 else { return errno(22) }
        guard flags & 0x100 == 0 || operation == 9 else { return errno(22) }
        guard address & 0x3 == 0 else { return errno(22) }
        guard let word = memory.read(offset: address, length: 4) else { return errno(14) }
        let observed = word.enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << ($1.offset * 8))
        }

        switch operation {
        case 1: // FUTEX_WAKE: this single-thread runtime has no queued waiters.
            return 0
        case 10: // FUTEX_WAKE_BITSET
            return bitset == 0 ? errno(22) : 0
        case 0, 9: // FUTEX_WAIT / FUTEX_WAIT_BITSET
            if operation == 9 && bitset == 0 { return errno(22) }
            if observed != UInt32(truncatingIfNeeded: expectedValue) { return errno(11) }
            // There is no guest thread scheduler to block and later wake this
            // caller. Report the unsupported blocking operation explicitly.
            return errno(38)
        default:
            return errno(38)
        }
    }

    private func resourceLimit(resource: UInt64) -> (soft: UInt64, hard: UInt64)? {
        let unlimited = UInt64.max
        let addressSpace = memory.size
        let stackSize = memory.size >= stackBase ? memory.size - stackBase : 0
        switch resource {
        case 0, 1, 15: return (unlimited, unlimited) // CPU, file size and realtime runtime
        case 2, 5, 9: return (addressSpace, addressSpace) // data, resident set and address space
        case 3: return (stackSize, stackSize)
        case 4: return (0, 0) // core dumps are not implemented
        case 6, 11: return (1, 1) // single process and single pending signal
        case 7: return (1024, 1024) // bounded guest descriptor table
        case 8, 10, 12, 13, 14: return (0, 0) // unsupported locking, queues and realtime priority
        default: return nil
        }
    }

    private func writeResourceLimit(resource: UInt64, at address: UInt64) -> UInt64 {
        guard let limit = resourceLimit(resource: resource) else { return errno(22) }
        guard memory.writeUInt64Pair(limit.soft, limit.hard, offset: address) else { return errno(14) }
        return 0
    }

    private func dispatchPrlimit64(pid: UInt64, resource: UInt64,
                                   newLimit: UInt64, oldLimit: UInt64) -> UInt64 {
        guard pid == 0 || pid == 1 else { return errno(3) }
        guard let current = resourceLimit(resource: resource) else { return errno(22) }

        var requested: (soft: UInt64, hard: UInt64)?
        if newLimit != 0 {
            let (hardAddress, overflow) = newLimit.addingReportingOverflow(8)
            guard !overflow,
                  let soft = memory.readUInt64(offset: newLimit),
                  let hard = memory.readUInt64(offset: hardAddress) else { return errno(14) }
            guard soft <= hard else { return errno(22) }
            requested = (soft, hard)
        }

        if oldLimit != 0 {
            guard memory.canWrite(offset: oldLimit, length: 16),
                  memory.writeUInt64Pair(current.soft, current.hard, offset: oldLimit) else {
                return errno(14)
            }
        }

        // This runtime exposes read-only resource limits until it can enforce
        // every mutable limit in the guest allocator, stack and descriptor table.
        if let requested, requested.soft != current.soft || requested.hard != current.hard {
            return errno(1)
        }
        return 0
    }

    private func linuxStatxData(from stat: Data) -> Data? {
        guard stat.count >= 144 else { return nil }
        func loadUInt32(_ offset: Int) -> UInt32 {
            (0..<4).reduce(UInt32(0)) {
                $0 | (UInt32(stat[offset + $1]) << ($1 * 8))
            }
        }
        func loadUInt64(_ offset: Int) -> UInt64 {
            (0..<8).reduce(UInt64(0)) {
                $0 | (UInt64(stat[offset + $1]) << ($1 * 8))
            }
        }

        var output = Data(repeating: 0, count: 256)
        func storeUInt16(_ value: UInt16, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                output.replaceSubrange(offset..<(offset + 2), with: $0)
            }
        }
        func storeUInt32(_ value: UInt32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                output.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        func storeUInt64(_ value: UInt64, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                output.replaceSubrange(offset..<(offset + 8), with: $0)
            }
        }

        // STATX_BASIC_STATS is complete; birth time and mount/device extensions
        // remain unset because the guest filesystem does not expose them.
        storeUInt32(0x7FF, at: 0)
        storeUInt32(UInt32(clamping: loadUInt64(56)), at: 4)
        storeUInt32(UInt32(clamping: loadUInt64(16)), at: 16)
        storeUInt32(loadUInt32(28), at: 20)
        storeUInt32(loadUInt32(32), at: 24)
        storeUInt16(UInt16(truncatingIfNeeded: loadUInt32(24)), at: 28)
        storeUInt64(loadUInt64(8), at: 32)
        storeUInt64(loadUInt64(48), at: 40)
        storeUInt64(loadUInt64(64), at: 48)
        storeUInt64(loadUInt64(72), at: 64)
        storeUInt32(UInt32(truncatingIfNeeded: loadUInt64(80)), at: 72)
        storeUInt64(loadUInt64(104), at: 96)
        storeUInt32(UInt32(truncatingIfNeeded: loadUInt64(112)), at: 104)
        storeUInt64(loadUInt64(88), at: 112)
        storeUInt32(UInt32(truncatingIfNeeded: loadUInt64(96)), at: 120)
        return output
    }

    private func linuxStatMode(_ data: Data) -> UInt32 {
        guard data.count >= 28 else { return 0 }
        return UInt32(data[24])
            | (UInt32(data[25]) << 8)
            | (UInt32(data[26]) << 16)
            | (UInt32(data[27]) << 24)
    }

    private func readCString(at address: UInt64, maximumLength: Int = 4096) -> String? {
        guard address < memory.size else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for index in 0..<maximumLength {
            let (cursor, overflow) = address.addingReportingOverflow(UInt64(index))
            guard !overflow, let byte = memory.readByte(offset: cursor) else { return nil }
            if byte == 0 { return String(bytes: bytes, encoding: .utf8) }
            bytes.append(byte)
        }
        return nil
    }

    private func fcntl(fd: UInt64, command: UInt64, argument: UInt64) -> Int64 {
        if fd <= 2 {
            guard !isStandardDescriptorClosed(fd) else { return -9 }
            let bit = UInt8(1) << UInt8(fd)
            switch command {
            case 1:
                return standardDescriptorCloseOnExecMask & bit == 0 ? 0 : 1
            case 2:
                if argument & 0x1 != 0 {
                    standardDescriptorCloseOnExecMask |= bit
                } else {
                    standardDescriptorCloseOnExecMask &= ~bit
                }
                return 0
            case 3:
                let accessMode: Int64 = fd == 0 ? 0 : 1
                let nonBlocking: Int64 = standardDescriptorNonBlockingMask & bit == 0 ? 0 : 0x800
                return accessMode | nonBlocking
            case 4:
                if argument & 0x800 != 0 {
                    standardDescriptorNonBlockingMask |= bit
                } else {
                    standardDescriptorNonBlockingMask &= ~bit
                }
                return 0
            default:
                return -22
            }
        }
        return fileSystem.fcntl(fd: fd, command: command, argument: argument)
    }

    private func isStandardDescriptorClosed(_ descriptor: UInt64) -> Bool {
        guard descriptor <= 2 else { return false }
        let bit = UInt8(1) << UInt8(descriptor)
        return closedStandardDescriptorMask & bit != 0
    }

    private static let maximumVectorCount: UInt64 = 1024
    private static let maximumVectorBytes: UInt64 = 1_048_576

    /// Parses the bounded guest iovec array shared by Linux readv and writev.
    private func parseVectorSegments(vectors: UInt64, count: UInt64)
        -> (error: UInt64?, segments: [(base: UInt64, length: Int)], total: UInt64) {
        guard count <= Self.maximumVectorCount else { return (errno(22), [], 0) }
        guard count > 0 else { return (nil, [], 0) }
        let (tableByteCount, overflow) = count.multipliedReportingOverflow(by: 16)
        guard !overflow, tableByteCount <= UInt64(Int.max) else { return (errno(22), [], 0) }
        guard let table = memory.read(offset: vectors, length: Int(tableByteCount)) else {
            return (errno(14), [], 0)
        }
        var segments: [(base: UInt64, length: Int)] = []
        segments.reserveCapacity(Int(count))
        var total: UInt64 = 0
        let error = table.withUnsafeBytes { raw -> UInt64? in
            guard raw.count == Int(tableByteCount) else { return errno(14) }
            for index in 0..<count {
                let offset = Int(index) * 16
                let base = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let length = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                let (nextTotal, sumOverflow) = total.addingReportingOverflow(length)
                guard !sumOverflow, nextTotal <= Self.maximumVectorBytes,
                      length <= UInt64(Int.max) else { return errno(22) }
                if length > 0 {
                    guard base <= memory.size, length <= memory.size - base else { return errno(14) }
                    segments.append((base, Int(length)))
                }
                total = nextTotal
            }
            return nil
        }
        return (error, segments, total)
    }

    /// Implements bounded Linux readv for regular guest files and diagnostic stdin.
    /// Each file read is transactional with respect to its guest destination.
    private func readVector(descriptor: UInt64, vectors: UInt64, count: UInt64) -> Outcome {
        if descriptor == 0 {
            guard !isStandardDescriptorClosed(descriptor) else { return .returned(errno(9)) }
        } else if descriptor <= 2 {
            return .returned(errno(9))
        } else {
            let validation = fileSystem.readIntoGuest(fd: descriptor, count: 0) { _ in true }
            guard validation == 0 else { return .returned(UInt64(bitPattern: validation)) }
        }

        let parsed = parseVectorSegments(vectors: vectors, count: count)
        if let error = parsed.error { return .returned(error) }
        if parsed.total == 0 { return .returned(0) }

        var totalRead: UInt64 = 0
        for segment in parsed.segments {
            let result: Int64
            if descriptor == 0 {
                switch readStandardInput(address: segment.base, requested: UInt64(segment.length)) {
                case .returned(let value):
                    result = Int64(bitPattern: value)
                case .paused:
                    return totalRead == 0 ? .paused : .returned(totalRead)
                case .exited(let status):
                    return totalRead == 0 ? .exited(status) : .returned(totalRead)
                }
            } else {
                result = fileSystem.readIntoGuest(fd: descriptor, count: UInt64(segment.length)) { bytes in
                    self.memory.canWrite(offset: segment.base, length: bytes.count)
                        && self.memory.write(bytes, offset: segment.base)
                }
            }
            if result < 0 {
                return .returned(totalRead == 0 ? UInt64(bitPattern: result) : totalRead)
            }
            if result == 0 { break }
            totalRead += UInt64(result)
            if result < Int64(segment.length) { break }
        }
        return .returned(totalRead)
    }

    /// Linux writev supports stdout/stderr and sandboxed guest regular files.
    /// Validate the descriptor before inspecting the guest iovec table.
    private func writeVector(descriptor: UInt64, vectors: UInt64, count: UInt64) -> UInt64 {
        let standardOutput: Bool
        if descriptor <= 2 {
            guard descriptor == 1 || descriptor == 2,
                  !isStandardDescriptorClosed(descriptor) else { return errno(9) }
            standardOutput = true
        } else {
            let validation = fileSystem.writeFromGuest(fd: descriptor, count: 0) { _ in Data() }
            guard validation == 0 else { return UInt64(bitPattern: validation) }
            standardOutput = false
        }

        let parsed = parseVectorSegments(vectors: vectors, count: count)
        if let error = parsed.error { return error }
        if parsed.total == 0 { return 0 }

        var output = Data(count: Int(parsed.total))
        var destinationOffset = 0
        for segment in parsed.segments {
            guard memory.read(offset: segment.base, length: segment.length,
                              into: &output, destinationOffset: destinationOffset) else {
                return errno(14)
            }
            destinationOffset += segment.length
        }
        guard destinationOffset == output.count else { return errno(14) }
        if standardOutput {
            logGuestOutput(output, descriptor: descriptor)
            return parsed.total
        }
        return UInt64(bitPattern: fileSystem.write(fd: descriptor, data: output))
    }

    private func logGuestOutput(_ bytes: Data, descriptor: UInt64) {
        let stream = descriptor == 2 ? "stderr" : "stdout"
        if let text = String(data: bytes, encoding: .utf8), !text.isEmpty {
            var chunk = ""
            var chunkBytes = 0
            for scalar in text.unicodeScalars {
                let scalarByteCount = scalar.utf8.count
                if chunkBytes + scalarByteCount > 4096 {
                    log.write("[guest \(stream)] " + chunk)
                    chunk.removeAll(keepingCapacity: true)
                    chunkBytes = 0
                }
                chunk.unicodeScalars.append(scalar)
                chunkBytes += scalarByteCount
            }
            if !chunk.isEmpty { log.write("[guest \(stream)] " + chunk) }
        } else if !bytes.isEmpty {
            log.write("[guest \(stream)] <\(bytes.count) non-UTF8 bytes>")
        }
    }

    private func setBreak(_ requested: UInt64) -> UInt64 {
        if requested == 0 { return programBreak }
        let stackGuard = stackBase >= 4096 ? stackBase - 4096 : 0
        // mmapCursor is only a placement hint; the stack guard is the heap ceiling.
        let firstMappingIndex = firstMappedRangeEnding(after: initialProgramBreak)
        let firstMapping = firstMappingIndex < mappedRanges.count ? mappedRanges[firstMappingIndex] : nil
        let upperLimit: UInt64
        if let firstMapping {
            upperLimit = firstMapping.lowerBound < initialProgramBreak ? initialProgramBreak : min(firstMapping.lowerBound, stackGuard)
        } else { upperLimit = stackGuard }
        guard requested >= initialProgramBreak, requested <= upperLimit,
              requested <= memory.size else { return programBreak }

        let previousBreak = programBreak
        if requested < previousBreak {
            let shrinkStart = Self.alignUp(requested)
            let shrinkEnd = Self.alignUp(previousBreak)
            if shrinkStart < shrinkEnd && mappedRanges.contains(where: {
                $0.lowerBound < shrinkEnd && $0.upperBound > shrinkStart
            }) {
                return previousBreak
            }
        }

        guard memory.resizeBreak(from: previousBreak, to: requested) == .success else {
            return previousBreak
        }
        programBreak = requested
        if requested > previousBreak {
            mmapCursor = max(mmapCursor, Self.alignUp(requested))
        } else if requested < previousBreak {
            mmapCursor = max(minimumMmapCursor, Self.alignUp(requested))
        }
        return programBreak
    }

    private func mapAnonymous(address requested: UInt64, length: UInt64,
                              protection: UInt64, flags: UInt64) -> UInt64 {
        let mapType = flags & 0x03
        let supportedFlags: UInt64 = 0x03 | 0x10 | 0x20 | 0x100000
        guard length > 0, length <= memory.size, flags & 0x20 != 0,
              flags & ~supportedFlags == 0, protection & ~UInt64(0x7) == 0,
              mapType == 1 || mapType == 2,
              !(flags & 0x10 != 0 && flags & 0x100000 != 0) else { return errno(22) }
        let (rounded, overflow) = length.addingReportingOverflow(4095)
        guard !overflow else { return errno(12) }
        let size = rounded & ~UInt64(4095)
        let limit = stackBase >= 4096 ? stackBase - 4096 : 0
        let fixed = flags & 0x10 != 0
        let noReplace = flags & 0x100000 != 0
        let fixedAddress = fixed || noReplace
        var address: UInt64
        if fixedAddress {
            guard requested & 0xFFF == 0 else { return errno(22) }
            address = requested
        } else {
            let hint = requested == 0 ? mmapCursor : requested & ~UInt64(0xFFF)
            if let hintedAddress = findFreeAddress(startingAt: hint, size: size, limit: limit) {
                address = hintedAddress
            } else if let cursorAddress = findFreeAddress(startingAt: mmapCursor, size: size, limit: limit) {
                address = cursorAddress
            } else {
                return errno(12)
            }
        }
        let (end, endOverflow) = address.addingReportingOverflow(size)
        guard !endOverflow, end <= memory.size else { return errno(12) }
        if !fixedAddress && (address < programBreak || end > limit) { return errno(12) }

        // Allocate the Swift range-index update before the native transaction.
        // Once native pages change, assigning this prepared array is non-allocating.
        let nextMappedRanges = mappedRangesAfterMapping(
            address..<end, replacing: fixed
        )
        let result = memory.mapTransaction(
            offset: address, length: size,
            permissions: guestPermissions(protection),
            replaceExisting: fixed
        )
        switch result {
        case .success:
            break
        case .alreadyMapped:
            return noReplace ? errno(17) : errno(12)
        case .allocationFailed:
            return errno(12)
        case .invalid:
            return errno(22)
        }
        mappedRanges = nextMappedRanges
        if !fixedAddress { mmapCursor = max(mmapCursor, end) }
        return address
    }

    /// Maps a readable guest file as a private, zero-filled Linux mapping.
    /// MAP_DENYWRITE and MAP_EXECUTABLE are legacy hints; shared/file-writeback
    /// mappings remain unsupported. MAP_FIXED replacement is supported.
    private func mapFilePrivate(address requested: UInt64, length: UInt64,
                                protection: UInt64, flags: UInt64,
                                descriptor: UInt64, fileOffset: UInt64) -> UInt64 {
        let supportedFlags: UInt64 = 0x03 | 0x10 | 0x800 | 0x1000 | 0x100000
        let fixed = flags & 0x10 != 0
        let fixedNoReplace = flags & 0x100000 != 0
        guard length > 0, length <= memory.size,
              flags & ~supportedFlags == 0, flags & 0x03 == 0x02,
              !(fixed && fixedNoReplace),
              protection & ~UInt64(0x7) == 0,
              fileOffset & 0xFFF == 0, fileOffset <= UInt64(Int64.max) else {
            return errno(22)
        }
        let (rounded, roundOverflow) = length.addingReportingOverflow(4095)
        guard !roundOverflow else { return errno(12) }
        let size = rounded & ~UInt64(4095)
        let limit = stackBase >= 4096 ? stackBase - 4096 : 0
        let fixedAddress = fixed || fixedNoReplace
        let address: UInt64
        if fixedAddress {
            guard requested & 0xFFF == 0 else { return errno(22) }
            address = requested
        } else {
            let hint = requested == 0 ? mmapCursor : requested & ~UInt64(0xFFF)
            guard let candidate = findFreeAddress(startingAt: hint, size: size, limit: limit)
                    ?? findFreeAddress(startingAt: mmapCursor, size: size, limit: limit) else {
                return errno(12)
            }
            address = candidate
        }
        let (end, endOverflow) = address.addingReportingOverflow(size)
        guard !endOverflow, address >= programBreak, end <= limit, end <= memory.size else {
            return errno(12)
        }

        // Validate the descriptor and file type before MAP_FIXED can discard
        // an existing guest mapping. A zero-length positional read checks the
        // descriptor without moving its shared offset or touching guest memory.
        let descriptorPreflight = fileSystem.readAtIntoGuest(
            fd: descriptor, offset: Int64(fileOffset), count: 0
        ) { _ in false }
        guard descriptorPreflight >= 0 else {
            return UInt64(bitPattern: descriptorPreflight)
        }

        // Allocate the range-index update before changing native mappings.
        let nextMappedRanges = mappedRangesAfterMapping(address..<end, replacing: fixed)
        let mapping = memory.mapTransaction(
            offset: address, length: size, permissions: 0x3, replaceExisting: fixed
        )
        switch mapping {
        case .success:
            break
        case .alreadyMapped:
            return fixedNoReplace ? errno(17) : errno(12)
        case .allocationFailed:
            return errno(12)
        case .invalid:
            return errno(22)
        }
        mappedRanges = nextMappedRanges

        func rollback(_ error: UInt64) -> UInt64 {
            _ = memory.unmap(offset: address, length: size)
            mappedRanges = mappedRangesAfterRemoving(address..<end)
            return error
        }
        guard memory.zero(offset: address, length: size) else {
            return rollback(errno(12))
        }

        var copied: UInt64 = 0
        while copied < size {
            let chunk = min(UInt64(1_048_576), size - copied)
            let (sourceOffset, sourceOverflow) = fileOffset.addingReportingOverflow(copied)
            let (destination, destinationOverflow) = address.addingReportingOverflow(copied)
            guard !sourceOverflow, sourceOffset <= UInt64(Int64.max), !destinationOverflow else {
                return rollback(errno(75))
            }
            let result = fileSystem.readAtIntoGuest(
                fd: descriptor, offset: Int64(sourceOffset), count: chunk
            ) { bytes in
                self.memory.canWrite(offset: destination, length: bytes.count)
                    && self.memory.write(bytes, offset: destination)
            }
            guard result >= 0, UInt64(result) <= chunk else {
                return rollback(result < 0 ? UInt64(bitPattern: result) : errno(5))
            }
            if result == 0 { break }
            copied += UInt64(result)
        }

        guard memory.protect(offset: address, length: size,
                             permissions: guestPermissions(protection)) else {
            return rollback(errno(12))
        }
        if !fixedAddress { mmapCursor = max(mmapCursor, end) }
        return address
    }

    private func mappedRangesAfterMapping(
        _ newRange: Range<UInt64>, replacing: Bool
    ) -> [Range<UInt64>] {
        var result: [Range<UInt64>] = []
        result.reserveCapacity(mappedRanges.count + 1)
        for range in mappedRanges {
            if replacing && range.lowerBound < newRange.upperBound
                && range.upperBound > newRange.lowerBound {
                if range.lowerBound < newRange.lowerBound {
                    result.append(range.lowerBound..<newRange.lowerBound)
                }
                if range.upperBound > newRange.upperBound {
                    result.append(newRange.upperBound..<range.upperBound)
                }
            } else {
                result.append(range)
            }
        }
        var lower = 0
        var upper = result.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if result[middle].lowerBound <= newRange.lowerBound { lower = middle + 1 }
            else { upper = middle }
        }
        result.insert(newRange, at: lower)
        return result
    }

    private func mappedRangesAfterRemoving(_ removed: Range<UInt64>) -> [Range<UInt64>] {
        var result: [Range<UInt64>] = []
        result.reserveCapacity(mappedRanges.count + 1)
        for range in mappedRanges {
            if range.upperBound <= removed.lowerBound || range.lowerBound >= removed.upperBound {
                result.append(range)
                continue
            }
            if range.lowerBound < removed.lowerBound {
                result.append(range.lowerBound..<removed.lowerBound)
            }
            if range.upperBound > removed.upperBound {
                result.append(removed.upperBound..<range.upperBound)
            }
        }
        return result
    }

    private func firstMappedRangeEnding(after address: UInt64) -> Int {
        var lower = 0
        var upper = mappedRanges.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if mappedRanges[middle].upperBound <= address { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    private func findFreeAddress(startingAt start: UInt64, size: UInt64, limit: UInt64) -> UInt64? {
        var candidate = Self.alignUp(max(start, programBreak))
        for index in firstMappedRangeEnding(after: candidate)..<mappedRanges.count {
            let range = mappedRanges[index]
            let (candidateEnd, overflow) = candidate.addingReportingOverflow(size)
            if overflow { return nil }
            if range.lowerBound >= candidateEnd { break }
            if candidate < range.upperBound { candidate = Self.alignUp(range.upperBound) }
        }
        while memory.hasMappedPages(offset: candidate, length: size) {
            let (next, nextOverflow) = candidate.addingReportingOverflow(4096)
            guard !nextOverflow else { return nil }
            candidate = Self.alignUp(next)
        }
        let (end, overflow) = candidate.addingReportingOverflow(size)
        guard !overflow, end <= limit, end <= memory.size else { return nil }
        return candidate
    }

    private func unmap(address: UInt64, length: UInt64) -> UInt64 {
        guard address & 0xFFF == 0, length > 0 else { return errno(22) }
        let (rounded, overflow) = length.addingReportingOverflow(4095)
        guard !overflow else { return errno(22) }
        let size = rounded & ~UInt64(4095)
        let (end, endOverflow) = address.addingReportingOverflow(size)
        guard !endOverflow, end <= memory.size else { return errno(22) }

        // Prepare the Swift-side range update before the native unmap commits.
        let nextMappedRanges = mappedRangesAfterRemoving(address..<end)
        guard memory.unmap(offset: address, length: size) else { return errno(22) }
        mappedRanges = nextMappedRanges
        mmapCursor = min(mmapCursor, address)
        return 0
    }

    private func protect(address: UInt64, length: UInt64, protection: UInt64) -> UInt64 {
        guard protection & ~UInt64(0x7) == 0,
              address & 0xFFF == 0, length > 0 else { return errno(22) }
        let (rounded, overflow) = length.addingReportingOverflow(4095)
        guard !overflow else { return errno(22) }
        let size = rounded & ~UInt64(4095)
        guard address <= memory.size, size <= memory.size - address else { return errno(22) }
        // GuestMemory is the authority for mapped pages, including PT_LOAD and stack pages.
        guard memory.protect(offset: address, length: size,
                             permissions: guestPermissions(protection)) else {
            return errno(12)
        }
        return 0
    }

    // Preserve Linux PROT_* bits exactly. Instruction fetch uses the separate
    // execute-access API; data reads must still require PROT_READ.
    private func guestPermissions(_ protection: UInt64) -> UInt8 {
        return UInt8(protection & 0x7)
    }

    private func validateRange(address: UInt64, length: UInt64) -> UInt64 {
        guard address & 0xFFF == 0, length > 0 else { return errno(22) }
        let (roundedLength, roundOverflow) = length.addingReportingOverflow(4095)
        guard !roundOverflow else { return errno(22) }
        let size = roundedLength & ~UInt64(4095)
        let (end, overflow) = address.addingReportingOverflow(size)
        guard !overflow, address <= memory.size, end <= memory.size else { return errno(22) }

        // madvise operates on any mapped guest region, not just the anonymous
        // mmap arena. Check every page so a partially unmapped range returns ENOMEM.
        var cursor = address
        while cursor < end {
            guard memory.hasMappedPages(offset: cursor, length: 4096) else { return errno(12) }
            let (next, nextOverflow) = cursor.addingReportingOverflow(4096)
            guard !nextOverflow else { return errno(22) }
            cursor = next
        }
        return 0
    }

    /// Populate the Linux x86-64 utsname record without leaking host identity.
    /// Each ABI member occupies 65 bytes and must contain a terminating NUL.
    private func writeLinuxUtsName(at address: UInt64) -> UInt64 {
        let values = ["Linux", "akatsubaki", "6.0.0-akatsubaki",
                      "Kenran Buto", "x86_64", "localdomain"]
        var record = Data()
        record.reserveCapacity(values.count * 65)

        for value in values {
            let encoded = Array(value.utf8.prefix(64))
            record.append(contentsOf: encoded)
            record.append(contentsOf: repeatElement(UInt8(0), count: 65 - encoded.count))
        }

        guard memory.write(record, offset: address) else { return errno(14) }
        return 0
    }

    private func getRandom(at address: UInt64, length: UInt64, flags: UInt64) -> UInt64 {
        guard flags & ~UInt64(0x7) == 0 else { return errno(22) }
        guard length <= 256 * 1024, length <= UInt64(Int.max) else { return errno(22) }
        if length == 0 { return 0 }
        var generator = SystemRandomNumberGenerator()
        let count = Int(length)
        var data = Data(count: count)
        let generated = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            var offset = 0
            while count - offset >= MemoryLayout<UInt64>.size {
                var word = generator.next().littleEndian
                let copied = withUnsafeBytes(of: &word) { source -> Bool in
                    guard let sourceBase = source.baseAddress else { return false }
                    base.advanced(by: offset).update(from: sourceBase.assumingMemoryBound(to: UInt8.self), count: MemoryLayout<UInt64>.size)
                    return true
                }
                guard copied else { return false }
                offset += MemoryLayout<UInt64>.size
            }
            if offset < count {
                var word = generator.next().littleEndian
                let copied = withUnsafeBytes(of: &word) { source -> Bool in
                    guard let sourceBase = source.baseAddress else { return false }
                    base.advanced(by: offset).update(from: sourceBase.assumingMemoryBound(to: UInt8.self), count: count - offset)
                    return true
                }
                guard copied else { return false }
            }
            return true
        }
        guard generated else { return errno(12) }
        return memory.write(data, offset: address) ? length : errno(14)
    }


    private func dispatchNanosleep(request: UInt64, remaining: UInt64) -> Outcome {
        dispatchSleep(syscallNumber: 35, clock: 1, flags: 0,
                      requestAddress: request, remainingAddress: remaining)
    }

    private func dispatchClockNanosleep(
        clock: UInt64, flags: UInt64, request: UInt64, remaining: UInt64
    ) -> Outcome {
        guard (clock == 0 || clock == 1), flags & ~UInt64(1) == 0 else {
            return .returned(errno(22))
        }
        return dispatchSleep(syscallNumber: 230, clock: clock, flags: flags,
                             requestAddress: request, remainingAddress: remaining)
    }

    /// Retains a sleep deadline across host pause/resume because the interpreter
    /// re-executes the syscall instruction after an Outcome.paused side exit.
    private func dispatchSleep(
        syscallNumber: UInt64, clock: UInt64, flags: UInt64,
        requestAddress: UInt64, remainingAddress: UInt64
    ) -> Outcome {
        guard let initialClock = clockNow(clock) else { return .returned(errno(22)) }
        standardInputCondition.lock()
        defer { standardInputCondition.unlock() }

        if sleepStopPending || sleepInterrupted {
            let interruptedSleep = pendingSleep
            let remainingTime = interruptedSleep.map {
                max(0, $0.deadline - (clockNow($0.clock) ?? initialClock))
            } ?? 0
            let shouldWriteRemaining = interruptedSleep.map {
                $0.remainingAddress != 0 && $0.flags & 1 == 0
            } ?? false
            let remainingPointer = interruptedSleep?.remainingAddress ?? remainingAddress
            pendingSleep = nil
            sleepStopPending = false
            sleepInterrupted = false
            sleepPauseStartedAt = nil
            if shouldWriteRemaining && !writeRemainingTimespec(remainingTime, at: remainingPointer) {
                return .returned(errno(14))
            }
            return .returned(errno(4))
        }

        let matchesPending = pendingSleep.map {
            $0.syscallNumber == syscallNumber
                && $0.clock == clock
                && $0.flags == flags
                && $0.requestAddress == requestAddress
                && $0.remainingAddress == remainingAddress
        } ?? false

        let deadline: TimeInterval
        if matchesPending, let pending = pendingSleep {
            deadline = pending.deadline
        } else {
            pendingSleep = nil
            if sleepPauseRequested {
                // Pause intervals always use the host monotonic clock, regardless
                // of whether the guest sleep deadline uses CLOCK_REALTIME or monotonic time.
                sleepPauseStartedAt = sleepPauseStartedAt ?? ProcessInfo.processInfo.systemUptime
            } else {
                sleepPauseStartedAt = nil
            }
            guard let request = readTimespec(at: requestAddress) else {
                return .returned(errno(14))
            }
            guard request.seconds >= 0, request.nanoseconds >= 0,
                  request.nanoseconds < 1_000_000_000 else {
                return .returned(errno(22))
            }
            let requestedInterval = TimeInterval(request.seconds)
                + TimeInterval(request.nanoseconds) / 1_000_000_000
            deadline = flags & 1 != 0 ? requestedInterval : initialClock + requestedInterval
            pendingSleep = PendingSleep(
                syscallNumber: syscallNumber,
                clock: clock,
                flags: flags,
                requestAddress: requestAddress,
                remainingAddress: remainingAddress,
                deadline: deadline
            )
        }

        if sleepPauseRequested && sleepPauseStartedAt == nil {
            sleepPauseStartedAt = ProcessInfo.processInfo.systemUptime
        }

        while true {
            if sleepStopPending || sleepInterrupted {
                let remainingTime = max(0, deadline - (clockNow(clock) ?? initialClock))
                let shouldWriteRemaining = remainingAddress != 0 && flags & 1 == 0
                pendingSleep = nil
                sleepStopPending = false
                sleepInterrupted = false
                sleepPauseStartedAt = nil
                if shouldWriteRemaining && !writeRemainingTimespec(remainingTime, at: remainingAddress) {
                    return .returned(errno(14))
                }
                return .returned(errno(4))
            }

            guard let currentClock = clockNow(clock) else {
                pendingSleep = nil
                sleepPauseStartedAt = nil
                return .returned(errno(22))
            }
            let remainingTime = deadline - currentClock
            if remainingTime <= 0 {
                pendingSleep = nil
                sleepPauseStartedAt = nil
                return .returned(0)
            }
            if sleepPauseRequested {
                if sleepPauseStartedAt == nil {
                    sleepPauseStartedAt = ProcessInfo.processInfo.systemUptime
                }
                return .paused
            }
            _ = standardInputCondition.wait(
                until: Date(timeIntervalSinceNow: min(remainingTime, 1.0))
            )
        }
    }

    private func readTimespec(at address: UInt64) -> (seconds: Int64, nanoseconds: Int64)? {
        guard let data = memory.read(offset: address, length: 16) else { return nil }
        return (
            Int64(bitPattern: readLittleEndianUInt64(data, at: 0)),
            Int64(bitPattern: readLittleEndianUInt64(data, at: 8))
        )
    }

    private func writeRemainingTimespec(_ remaining: TimeInterval, at address: UInt64) -> Bool {
        let normalized = max(0, remaining)
        let wholeSeconds = floor(normalized)
        let seconds = UInt64(wholeSeconds)
        let nanoseconds = UInt64(max(
            0, min(999_999_999, (normalized - wholeSeconds) * 1_000_000_000)
        ))
        return memory.writeUInt64Pair(seconds, nanoseconds, offset: address)
    }

    private func clockNow(_ clock: UInt64) -> TimeInterval? {
        switch clock {
        case 0, 5: return Date().timeIntervalSince1970
        case 1, 6: return ProcessInfo.processInfo.systemUptime
        default: return nil
        }
    }

    private func writeTimespec(clock: UInt64, at address: UInt64) -> UInt64 {
        guard let interval = clockNow(clock) else { return errno(22) }
        let seconds = UInt64(max(0, interval))
        let rawNanoseconds = min(UInt64(999_999_999), UInt64(max(0, (interval - floor(interval)) * 1_000_000_000)))
        let nanoseconds = (clock == 5 || clock == 6)
            ? (rawNanoseconds / 1_000_000) * 1_000_000
            : rawNanoseconds
        return memory.writeUInt64Pair(seconds, nanoseconds, offset: address) ? 0 : errno(14)
    }

    private func writeTimeval(at address: UInt64, timezone: UInt64) -> UInt64 {
        let interval = Date().timeIntervalSince1970
        let seconds = UInt64(max(0, interval))
        let microseconds = min(UInt64(999_999), UInt64(max(0, (interval - floor(interval)) * 1_000_000)))
        guard memory.writeUInt64Pair(seconds, microseconds, offset: address) else { return errno(14) }
        if timezone != 0 && !memory.writeUInt64(0, offset: timezone) { return errno(14) }
        return 0
    }


    // Linux x86-64 signal actions/masks are shared with the interpreter's synchronous signal-frame path.
    private func dispatchRTSigaction(
        signal: UInt64, actionAddress: UInt64, oldActionAddress: UInt64, signalSetSize: UInt64
    ) -> UInt64 {
        guard signal > 0, signal <= 64, signal != 9, signal != 19,
              signalSetSize == Self.kernelSignalSetSize else { return errno(22) }

        var newAction: Data?
        if actionAddress != 0 {
            guard var action = memory.read(offset: actionAddress, length: Self.kernelSignalActionSize) else {
                return errno(14)
            }
            let mask = readLittleEndianUInt64(action, at: 24) & ~Self.unmaskableSignalMask
            writeLittleEndianUInt64(mask, into: &action, at: 24)
            newAction = action
        }

        let previousAction = signalActions[signal]
            ?? Data(repeating: 0, count: Self.kernelSignalActionSize)
        if oldActionAddress != 0 {
            guard memory.canWrite(offset: oldActionAddress, length: Self.kernelSignalActionSize),
                  memory.write(previousAction, offset: oldActionAddress) else { return errno(14) }
        }
        if let newAction {
            signalActions[signal] = newAction
        }
        return 0
    }

    private func dispatchRTSigprocmask(
        how: UInt64, setAddress: UInt64, oldSetAddress: UInt64, signalSetSize: UInt64
    ) -> UInt64 {
        guard signalSetSize == Self.kernelSignalSetSize else { return errno(22) }

        let requestedMask: UInt64?
        if setAddress == 0 {
            requestedMask = nil
        } else {
            guard how <= 2 else { return errno(22) }
            guard let mask = memory.readUInt64(offset: setAddress) else { return errno(14) }
            requestedMask = mask & ~Self.unmaskableSignalMask
        }

        let previousMask = blockedSignalMask
        if oldSetAddress != 0, !memory.writeUInt64(previousMask, offset: oldSetAddress) {
            return errno(14)
        }

        if let requestedMask {
            switch how {
            case 0: blockedSignalMask |= requestedMask
            case 1: blockedSignalMask &= ~requestedMask
            case 2: blockedSignalMask = requestedMask
            default: return errno(22)
            }
            blockedSignalMask &= ~Self.unmaskableSignalMask
        }
        return 0
    }

    private func dispatchSigaltstack(stackAddress: UInt64, oldStackAddress: UInt64) -> UInt64 {
        let newStack: (base: UInt64, size: UInt64, flags: UInt32)?
        if stackAddress == 0 {
            newStack = nil
        } else {
            guard let data = memory.read(offset: stackAddress, length: 24) else {
                return errno(14)
            }
            let requestedFlags = readLittleEndianUInt32(data, at: 8)
            if requestedFlags & 2 != 0 {
                newStack = (0, 0, 2)
            } else {
                let normalizedFlags = requestedFlags & ~UInt32(1) // Linux accepts SS_ONSTACK as a no-op on input.
                guard normalizedFlags & ~UInt32(0x8000_0000) == 0 else {
                    return errno(22)
                }
                let size = readLittleEndianUInt64(data, at: 16)
                guard size >= 2048 else { return errno(12) } // MINSIGSTKSZ
                newStack = (readLittleEndianUInt64(data, at: 0), size, normalizedFlags)
            }
        }

        if newStack != nil && alternateSignalStack.activeDepth > 0 &&
            alternateSignalStack.autodisarmedPrevious == nil {
            return errno(1)
        }

        if oldStackAddress != 0 {
            let old = alternateSignalStack.reported
            var data = Data(repeating: 0, count: 24)
            writeLittleEndianUInt64(old.base, into: &data, at: 0)
            writeLittleEndianUInt32(old.flags, into: &data, at: 8)
            writeLittleEndianUInt64(old.size, into: &data, at: 16)
            let dataLength = data.endIndex - data.startIndex
            guard memory.canWrite(offset: oldStackAddress, length: dataLength),
                  memory.write(data, offset: oldStackAddress) else {
                return errno(14)
            }
        }

        if let newStack {
            alternateSignalStack.replace(base: newStack.base, size: newStack.size, flags: newStack.flags)
        }
        return 0
    }

    private func dispatchRTSigpending(setAddress: UInt64, signalSetSize: UInt64) -> UInt64 {
        guard signalSetSize == Self.kernelSignalSetSize else { return errno(22) }
        guard setAddress != 0, memory.writeUInt64(0, offset: setAddress) else { return errno(14) }
        return 0
    }

    private func readLittleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(data[offset + index]) << (index * 8)
        }
        return value
    }

    private func writeLittleEndianUInt32(_ value: UInt32, into data: inout Data, at offset: Int) {
        for index in 0..<4 { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    func alternateSignalStackSnapshot() -> LinuxAlternateSignalStackSnapshot {
        LinuxAlternateSignalStackSnapshot(
            base: alternateSignalStack.base,
            size: alternateSignalStack.size,
            flags: alternateSignalStack.reported.flags,
            activeDepth: alternateSignalStack.activeDepth
        )
    }

    func beginAlternateSignalStackDelivery() {
        alternateSignalStack.beginDelivery()
    }

    func endAlternateSignalStackDelivery() {
        alternateSignalStack.endDelivery()
    }

    func signalActionSnapshot(for signal: UInt64) -> LinuxSignalActionSnapshot {
        let action = signalActions[signal]
            ?? Data(repeating: 0, count: Self.kernelSignalActionSize)
        return LinuxSignalActionSnapshot(
            handler: readLittleEndianUInt64(action, at: 0),
            flags: readLittleEndianUInt64(action, at: 8),
            restorer: readLittleEndianUInt64(action, at: 16),
            mask: readLittleEndianUInt64(action, at: 24)
        )
    }

    func signalMaskSnapshot() -> UInt64 {
        blockedSignalMask
    }

    func setSignalMask(_ mask: UInt64) {
        blockedSignalMask = mask & ~Self.unmaskableSignalMask
    }

    func resetSignalAction(_ signal: UInt64) {
        signalActions.removeValue(forKey: signal)
    }

    private func readLittleEndianUInt64(_ data: Data, at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<8 {
            value |= UInt64(data[offset + index]) << (index * 8)
        }
        return value
    }

    private func writeLittleEndianUInt64(_ value: UInt64, into data: inout Data, at offset: Int) {
        for index in 0..<8 {
            data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    private func errno(_ value: Int64) -> UInt64 {
        UInt64(bitPattern: -value)
    }

    private static func alignUp(_ value: UInt64) -> UInt64 {
        let (sum, overflow) = value.addingReportingOverflow(4095)
        return overflow ? UInt64.max & ~UInt64(4095) : sum & ~UInt64(4095)
    }
}
