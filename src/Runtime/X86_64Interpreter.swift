import Foundation

enum KenranButoAOTExitReason: UInt32 { case none=0, unsupportedInstruction=1, truncatedInstruction=2, inputLimit=3, instructionLimit=4, outputLimit=5, endOfInput=6, memoryReadFault=7, memoryWriteFault=8, invalidState=9 }
struct KenranButoAOTExecutionResult { let guestBytesConsumed:Int; let instructionCount:Int; let exitReason:KenranButoAOTExitReason; let exitRip:UInt64; let exitAddress:UInt64 }
protocol KenranButoAOTExecuting: AnyObject {
    var isAvailable: Bool { get }
    func refreshAvailability() -> Bool
    func execute(guestCode:Data,registers:inout [UInt64],rip:UInt64,rflags:UInt64,fsBase:UInt64,gsBase:UInt64,memory:GuestMemory,maximumInstructions:Int)->KenranButoAOTExecutionResult?
    func invalidateAll()
}

/// Partial x86-64 Linux user-mode interpreter used by Kenran Butō.
/// Static ELF execution and a growing scalar/SSE2 subset are implemented. Synchronous
/// SIGFPE/SIGSEGV frames, alternate signal stacks and rt_sigreturn are supported; async signals, full SIMD,
/// dynamic linking and multithreading remain incomplete.
struct X86_64SIMD128: Equatable {
    let low: UInt64
    let high: UInt64

    static let zero = X86_64SIMD128(low: 0, high: 0)

    init(low: UInt64, high: UInt64) {
        self.low = low
        self.high = high
    }

    init(data: Data) {
        guard data.count >= 16 else {
            self = .zero
            return
        }
        var low: UInt64 = 0
        var high: UInt64 = 0
        for index in 0..<8 {
            low |= UInt64(data[index]) << (index * 8)
            high |= UInt64(data[index + 8]) << (index * 8)
        }
        self.low = low
        self.high = high
    }

    func xor(_ other: X86_64SIMD128) -> X86_64SIMD128 {
        X86_64SIMD128(low: low ^ other.low, high: high ^ other.high)
    }

    func and(_ other: X86_64SIMD128) -> X86_64SIMD128 {
        X86_64SIMD128(low: low & other.low, high: high & other.high)
    }

    func andNot(_ other: X86_64SIMD128) -> X86_64SIMD128 {
        X86_64SIMD128(low: ~low & other.low, high: ~high & other.high)
    }

    func or(_ other: X86_64SIMD128) -> X86_64SIMD128 {
        X86_64SIMD128(low: low | other.low, high: high | other.high)
    }

    private func packedArithmetic(_ other: X86_64SIMD128, elementWidth: Int, subtract: Bool) -> X86_64SIMD128 {
        let laneCount = 128 / elementWidth
        let mask = elementWidth == 64 ? UInt64.max : (UInt64(1) << elementWidth) - 1
        var resultLow: UInt64 = 0
        var resultHigh: UInt64 = 0
        for lane in 0..<laneCount {
            let bitOffset = lane * elementWidth
            let wordIndex = bitOffset / 64
            let shift = bitOffset % 64
            let lhsWord = wordIndex == 0 ? low : high
            let rhsWord = wordIndex == 0 ? other.low : other.high
            let lhs = (lhsWord >> shift) & mask
            let rhs = (rhsWord >> shift) & mask
            let value = (subtract ? lhs &- rhs : lhs &+ rhs) & mask
            if wordIndex == 0 {
                resultLow |= value << shift
            } else {
                resultHigh |= value << shift
            }
        }
        return X86_64SIMD128(low: resultLow, high: resultHigh)
    }

    func addPacked(_ other: X86_64SIMD128, elementWidth: Int) -> X86_64SIMD128 {
        packedArithmetic(other, elementWidth: elementWidth, subtract: false)
    }

    func subtractPacked(_ other: X86_64SIMD128, elementWidth: Int) -> X86_64SIMD128 {
        packedArithmetic(other, elementWidth: elementWidth, subtract: true)
    }

    func shuffleDwords(_ control: UInt8) -> X86_64SIMD128 {
        func lane(_ index: Int) -> UInt32 {
            switch index {
            case 0: return UInt32(truncatingIfNeeded: low)
            case 1: return UInt32(truncatingIfNeeded: low >> 32)
            case 2: return UInt32(truncatingIfNeeded: high)
            default: return UInt32(truncatingIfNeeded: high >> 32)
            }
        }

        let first = lane(Int(control & 0x03))
        let second = lane(Int((control >> 2) & 0x03))
        let third = lane(Int((control >> 4) & 0x03))
        let fourth = lane(Int((control >> 6) & 0x03))
        return X86_64SIMD128(
            low: UInt64(first) | (UInt64(second) << 32),
            high: UInt64(third) | (UInt64(fourth) << 32)
        )
    }

    func shuffleWords(
        _ source: X86_64SIMD128,
        control: UInt8,
        highHalf: Bool
    ) -> X86_64SIMD128 {
        let sourceHalf = highHalf ? source.high : source.low
        func lane(_ index: Int) -> UInt16 {
            UInt16(truncatingIfNeeded: sourceHalf >> (index * 16))
        }

        let first = lane(Int(control & 0x03))
        let second = lane(Int((control >> 2) & 0x03))
        let third = lane(Int((control >> 4) & 0x03))
        let fourth = lane(Int((control >> 6) & 0x03))
        let shuffled = UInt64(first) |
            (UInt64(second) << 16) |
            (UInt64(third) << 32) |
            (UInt64(fourth) << 48)
        return highHalf
            ? X86_64SIMD128(low: low, high: shuffled)
            : X86_64SIMD128(low: shuffled, high: high)
    }

    private func packedLane(_ index: Int, elementWidth: Int) -> UInt64 {
        let bitOffset = index * elementWidth
        let word = bitOffset < 64 ? low : high
        let shift = bitOffset % 64
        let mask = elementWidth == 64 ? UInt64.max : (UInt64(1) << elementWidth) - 1
        return (word >> shift) & mask
    }

    private static func setPackedLane(
        _ value: UInt64,
        index: Int,
        elementWidth: Int,
        low: inout UInt64,
        high: inout UInt64
    ) {
        let bitOffset = index * elementWidth
        let shift = bitOffset % 64
        let mask = elementWidth == 64 ? UInt64.max : (UInt64(1) << elementWidth) - 1
        if bitOffset < 64 {
            low |= (value & mask) << shift
        } else {
            high |= (value & mask) << shift
        }
    }

    func unpack(_ other: X86_64SIMD128, elementWidth: Int, high: Bool) -> X86_64SIMD128 {
        let laneCount = 128 / elementWidth
        let halfLaneCount = laneCount / 2
        var resultLow: UInt64 = 0
        var resultHigh: UInt64 = 0

        for lane in 0..<halfLaneCount {
            let sourceLane = (high ? halfLaneCount : 0) + lane
            Self.setPackedLane(
                packedLane(sourceLane, elementWidth: elementWidth),
                index: lane * 2,
                elementWidth: elementWidth,
                low: &resultLow,
                high: &resultHigh
            )
            Self.setPackedLane(
                other.packedLane(sourceLane, elementWidth: elementWidth),
                index: lane * 2 + 1,
                elementWidth: elementWidth,
                low: &resultLow,
                high: &resultHigh
            )
        }
        return X86_64SIMD128(low: resultLow, high: resultHigh)
    }

    func comparePacked(
        _ other: X86_64SIMD128,
        elementWidth: Int,
        greaterThan: Bool
    ) -> X86_64SIMD128 {
        let laneCount = 128 / elementWidth
        let laneMask = (UInt64(1) << elementWidth) - 1
        var resultLow: UInt64 = 0
        var resultHigh: UInt64 = 0

        for lane in 0..<laneCount {
            let left = packedLane(lane, elementWidth: elementWidth)
            let right = other.packedLane(lane, elementWidth: elementWidth)
            let matches: Bool
            if greaterThan {
                switch elementWidth {
                case 8:
                    matches = Int8(bitPattern: UInt8(truncatingIfNeeded: left)) >
                        Int8(bitPattern: UInt8(truncatingIfNeeded: right))
                case 16:
                    matches = Int16(bitPattern: UInt16(truncatingIfNeeded: left)) >
                        Int16(bitPattern: UInt16(truncatingIfNeeded: right))
                default:
                    matches = Int32(bitPattern: UInt32(truncatingIfNeeded: left)) >
                        Int32(bitPattern: UInt32(truncatingIfNeeded: right))
                }
            } else {
                matches = left == right
            }
            Self.setPackedLane(
                matches ? laneMask : 0,
                index: lane,
                elementWidth: elementWidth,
                low: &resultLow,
                high: &resultHigh
            )
        }
        return X86_64SIMD128(low: resultLow, high: resultHigh)
    }

    func shiftBytesLeft(_ count: UInt8) -> X86_64SIMD128 {
        guard count < 16 else { return X86_64SIMD128(low: 0, high: 0) }
        let shift = Int(count) * 8
        guard shift > 0 else { return self }
        if shift < 64 {
            return X86_64SIMD128(
                low: low << shift,
                high: (high << shift) | (low >> (64 - shift))
            )
        }
        if shift == 64 {
            return X86_64SIMD128(low: 0, high: low)
        }
        return X86_64SIMD128(low: 0, high: low << (shift - 64))
    }

    func shiftBytesRight(_ count: UInt8) -> X86_64SIMD128 {
        guard count < 16 else { return X86_64SIMD128(low: 0, high: 0) }
        let shift = Int(count) * 8
        guard shift > 0 else { return self }
        if shift < 64 {
            return X86_64SIMD128(
                low: (low >> shift) | (high << (64 - shift)),
                high: high >> shift
            )
        }
        if shift == 64 {
            return X86_64SIMD128(low: high, high: 0)
        }
        return X86_64SIMD128(low: high >> (shift - 64), high: 0)
    }
}

final class X86_64Interpreter: GuestCPUBackend {
    let architecture: VMConfiguration.Architecture = .x86_64
    private(set) var instructionCount: UInt64 = 0
    private let memory: GuestMemory
    private let aotExecutor: KenranButoAOTExecuting?
    private let syscallDispatcher: LinuxSyscallDispatcher
    private var registers = [UInt64](repeating: 0, count: 16)
    private var xmmRegisters = [X86_64SIMD128](repeating: .zero, count: 16)
    private var rip: UInt64 = 0
    // The 15-byte decode slice is refilled from a reusable 64-byte executable fetch window.
    private var instructionWindow = [UInt8](repeating: 0, count: 15)
    private var instructionFetchWindow = [UInt8](repeating: 0, count: 240)
    private var instructionFetchWindowAddress: UInt64 = 0
    private var instructionFetchWindowLength = 0
    private var instructionFetchWindowGeneration: UInt64 = .max
    private var instructionFetchWindowWasFull = false
    // 16 x86 instructions × the architectural 15-byte instruction limit.
    private static let maximumAOTInstructionBatch = 16
    private static let maximumX86InstructionLength = 15
    private static let maximumInterpreterFetchWindowLength = 64
    private static let rflagsFixedBit: UInt64 = 1 << 1
    private static let rflagsCarryMask: UInt64 = 1 << 0
    private static let rflagsDirectionMask: UInt64 = 1 << 10
    private static let rflagsResumeFlag: UInt64 = 1 << 16
    private static let rflagsVirtual8086Mask: UInt64 = 1 << 17
    private static let rflagsStatusMask: UInt64 = 0xD5
    private static let rflagsUserMutableMask: UInt64 = 0x0000_0000_0024_0DD5
    private var instructionWindowLength = 0
    private var instructionWindowCursor = 0
    private var instructionLengthExceeded = false
    private var flags: UInt64 = 0x2
    private var fsBase: UInt64 = 0
    private var gsBase: UInt64 = 0
    private var activeSegmentBase: UInt64 = 0
    private var halted = false
    private let stopLock = NSLock()
    private var stopRequested = false
    private var pauseRequested = false

    init(memory: GuestMemory, aotExecutor: KenranButoAOTExecuting? = nil) {
        self.memory = memory
        self.aotExecutor = aotExecutor
        syscallDispatcher = LinuxSyscallDispatcher(memory: memory)
    }

    func reset(entryPoint: UInt64) throws {
        aotExecutor?.invalidateAll()
        guard entryPoint < memory.size else {
            throw GuestEngineError.backendNotInstalled(.x86_64)
        }
        registers = [UInt64](repeating: 0, count: 16)
        xmmRegisters = [X86_64SIMD128](repeating: .zero, count: 16)
        flags = 0x2
        fsBase = 0
        gsBase = 0
        activeSegmentBase = 0
        syscallDispatcher.reset()
        registers[4] = memory.size >= 8 ? memory.size - 8 : 0 // RSP
        rip = entryPoint
        instructionCount = 0
        instructionFetchWindowLength = 0
        instructionFetchWindowGeneration = .max
        instructionFetchWindowWasFull = false
        halted = false
        stopLock.lock()
        stopRequested = false
        pauseRequested = false
        stopLock.unlock()
    }

    var instructionPointer: UInt64 { rip }
    var conditionFlags: UInt64 { flags }

    func configureLinuxProcess(programBreak: UInt64, stackBase: UInt64) throws {
        try syscallDispatcher.configure(programBreak: programBreak, stackBase: stackBase)
    }

    /// Installs the kernel-provided initial FS base for a single-thread static ELF.
    func setInitialFSBase(_ base: UInt64) throws {
        guard base < memory.size else {
            throw GuestEngineError.invalidState("The initial Linux TLS thread pointer is outside guest memory.")
        }
        fsBase = base
    }

    func configureLinuxFileSystem(rootDirectory: URL, workingDirectory: URL) throws {
        try syscallDispatcher.configureFileSystem(rootDirectory: rootDirectory, workingDirectory: workingDirectory)
    }

    func resetLinuxFileSystem() {
        syscallDispatcher.resetFileSystem()
    }

    func setInitialStackPointer(_ pointer: UInt64) throws {
        guard pointer & 0xF == 0, memory.size >= 8, pointer <= memory.size - 8 else {
            throw GuestEngineError.invalidState("The Linux initial stack pointer is outside guest memory or is not 16-byte aligned.")
        }
        registers[4] = pointer
        registers[5] = 0
    }

    func registerValue(_ index: Int) -> UInt64? {
        registers.indices.contains(index) ? registers[index] : nil
    }

    func xmmRegisterValue(_ index: Int) -> X86_64SIMD128? {
        xmmRegisters.indices.contains(index) ? xmmRegisters[index] : nil
    }

    func requestStop() {
        stopLock.lock()
        stopRequested = true
        pauseRequested = false
        stopLock.unlock()
        syscallDispatcher.interruptStandardInputRead()
    }

    func requestPause() {
        stopLock.lock()
        let canPause = !stopRequested
        if canPause { pauseRequested = true }
        stopLock.unlock()
        if canPause { syscallDispatcher.pauseStandardInputRead() }
    }

    func resume() {
        stopLock.lock()
        stopRequested = false
        pauseRequested = false
        stopLock.unlock()
        syscallDispatcher.clearStandardInputInterrupt()
        syscallDispatcher.clearStandardInputPause()
    }

    @discardableResult
    func enqueueStandardInput(_ data: Data) -> Int {
        syscallDispatcher.enqueueStandardInput(data)
    }

    func closeStandardInput() {
        syscallDispatcher.closeStandardInput()
    }

    /// Reads the stop flag under the same lock used by requestStop(), resume(), and reset().
    private func shouldStopExecution() -> Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return stopRequested
    }

    private func shouldPauseExecution() -> Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return pauseRequested
    }

    func run(maxInstructions: UInt64) throws -> GuestCPUExit {
        let exit = try runInterpreterLoop(maxInstructions: maxInstructions)
        switch exit {
        case .memoryFault(let address):
            if deliverSynchronousSignal(number: 11, code: 1, faultAddress: address) {
                return .instructionLimit
            }
        case .divideError(let address):
            rip = address
            if deliverSynchronousSignal(number: 8, code: 1, faultAddress: address) {
                return .instructionLimit
            }
        default:
            break
        }
        return exit
    }

    private func runInterpreterLoop(maxInstructions: UInt64) throws -> GuestCPUExit {
        guard maxInstructions > 0 else { throw GuestEngineError.invalidInstructionBudget }
        if halted { return .halted }
        var executed: UInt64 = 0
        // Refresh Swift-side readiness and evict cached executable blocks when JIT is unavailable.
        // The native C invoke boundary independently rechecks readiness for every block.
        let aotIsAvailable = aotExecutor?.refreshAvailability() == true
        var aotDeclined = false
        let stopCheckMask: UInt64 = aotIsAvailable ? 0x0f : 0xff
        while executed < maxInstructions {
            if executed & stopCheckMask == 0 && (shouldStopExecution() || shouldPauseExecution()) {
                return .interrupted
            }

            let instructionAddress = rip
            instructionLengthExceeded = false
            // Bound both work and input: 16 x86 instructions consume at most
            // 16 × 15 bytes. Never cross the current guest page.
            let remaining = maxInstructions - executed
            let budget = Int(min(remaining, UInt64(Self.maximumAOTInstructionBatch)))
            let aotPageRemaining = 4096 - Int(instructionAddress & 0xFFF)
            let maximumAOTBytes = min(
                aotPageRemaining,
                budget * Self.maximumX86InstructionLength
            )
            let fetchWindowLimit = aotIsAvailable && !aotDeclined
                ? maximumAOTBytes
                : Self.maximumInterpreterFetchWindowLength
            prepareInstructionWindow(at: instructionAddress, maximumLength: fetchWindowLimit)
            if let aotExecutor, aotIsAvailable, !aotDeclined, canStartAOTBlock() {
                let aotWindowOffset = Int(instructionAddress - instructionFetchWindowAddress)
                let availableAOTBytes = max(0, instructionFetchWindowLength - aotWindowOffset)
                let aotWindowLength = min(maximumAOTBytes, availableAOTBytes)
                if aotWindowLength > 0 {
                    let aotWindowEnd = aotWindowOffset + aotWindowLength
                    if let result = aotExecutor.execute(
                        guestCode: Data(instructionFetchWindow[aotWindowOffset..<aotWindowEnd]),
                        registers: &registers, rip: instructionAddress, rflags: flags,
                        fsBase: fsBase, gsBase: gsBase, memory: memory,
                        maximumInstructions: budget
                    ) {
                        guard result.instructionCount >= 0 && result.instructionCount <= budget &&
                              result.guestBytesConsumed >= 0 &&
                              result.guestBytesConsumed <= aotWindowLength else {
                            return .backendUnavailable("Kenran Butō AOT returned an invalid block result.")
                        }
                        if result.instructionCount > 0 {
                            let count = UInt64(result.instructionCount)
                            executed += count
                            instructionCount &+= count
                        }
                        rip = result.exitRip
                        switch result.exitReason {
                        case .memoryReadFault, .memoryWriteFault:
                            let (expectedFaultRIP, overflow) = instructionAddress.addingReportingOverflow(
                                UInt64(result.guestBytesConsumed)
                            )
                            guard !overflow && result.exitRip == expectedFaultRIP else {
                                rip = instructionAddress
                                return .backendUnavailable(
                                    "Kenran Butō AOT memory fault did not preserve exact guest RIP."
                                )
                            }
                            return memoryFaultExit(
                                address: result.exitAddress,
                                instructionRIP: result.exitRip
                            )
                        case .invalidState:
                            return .backendUnavailable("Kenran Butō AOT guest-state ABI validation failed.")
                        default: break
                        }
                        let (expectedRip, overflow) = instructionAddress.addingReportingOverflow(UInt64(result.guestBytesConsumed))
                        guard !overflow && result.exitRip == expectedRip &&
                              result.guestBytesConsumed > 0 && result.instructionCount > 0 else {
                            return .backendUnavailable("Kenran Butō AOT side exit did not preserve exact guest RIP.")
                        }
                        if shouldStopExecution() { return .interrupted }
                        if shouldPauseExecution() { return .interrupted }
                        continue
                    } else {
                        // A declined native block disables AOT for the rest of this run.
                        aotDeclined = true
                    }
                }
            }
            guard var opcode = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
            var rex: UInt8 = 0
            var lockPrefix = false
            var operandSizeOverride = false
            activeSegmentBase = 0
            var endbrPrefix = false
            var repeatPrefix = false
            var repeatWhileEqual = false
            var prefixCount = 0
            while true {
                if opcode == 0xF0 {
                    lockPrefix = true
                    rex = 0
                } else if opcode == 0x64 {
                    activeSegmentBase = fsBase
                    rex = 0
                } else if opcode == 0x65 {
                    activeSegmentBase = gsBase
                    rex = 0
                } else if opcode == 0xF2 {
                    repeatPrefix = true
                    repeatWhileEqual = false
                    endbrPrefix = false
                    rex = 0
                } else if opcode == 0xF3 {
                    repeatPrefix = true
                    repeatWhileEqual = true
                    endbrPrefix = true
                    rex = 0
                } else if opcode == 0x66 {
                    operandSizeOverride = true
                    rex = 0
                } else if opcode >= 0x40 && opcode <= 0x4F {
                    rex = opcode
                } else {
                    break
                }
                prefixCount += 1
                if prefixCount > 14 {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let next = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                opcode = next
            }

            let repnePrefix = repeatPrefix && !repeatWhileEqual
            let stringOperation = (0xA4...0xA7).contains(opcode) || (0xAA...0xAF).contains(opcode)
            if repeatPrefix && !stringOperation && !((endbrPrefix || repnePrefix) && opcode == 0x0F) && !(endbrPrefix && opcode == 0x90) {
                rip = instructionAddress
                return .unsupportedInstruction(address: instructionAddress)
            }

            // REX.W overrides 0x66.
            // 0x66 is ignored by byte operations. Admit supported byte forms and
            // explicitly implemented 16-bit forms; unknown word-size forms stay fail-closed.
            if operandSizeOverride && (rex & 0x08) == 0 {
                let byteOperation = (0xB0...0xB7).contains(opcode)
                    || [0x00, 0x02, 0x04, 0x08, 0x0A, 0x0C, 0x10, 0x12, 0x14, 0x18, 0x1A, 0x1C,
                        0x20, 0x22, 0x24, 0x28, 0x2A, 0x2C, 0x30, 0x32, 0x34, 0x38, 0x3A, 0x3C,
                        0x80, 0x84, 0x86, 0x88, 0x8A, 0xA8,
                        0xC0, 0xC6, 0xD0, 0xD2, 0xF6, 0xFE].contains(opcode)
                let wordOperation = (0x90...0x97).contains(opcode)
                    || opcode == 0x63 || opcode == 0x69 || opcode == 0x6B || opcode == 0x87 || opcode == 0x89 || opcode == 0x8B
                    || (0xB8...0xBF).contains(opcode) || opcode == 0xC7
                    || opcode == 0xF7
                let wordALUOperation = [0x01, 0x03, 0x05, 0x09, 0x0B, 0x0D, 0x11, 0x13, 0x15, 0x19, 0x1B, 0x1D,
                    0x21, 0x23, 0x25, 0x29, 0x2B, 0x2D, 0x31, 0x33, 0x35, 0x39, 0x3B, 0x3D,
                    0x81, 0x83, 0x85].contains(opcode)
                let wordUnaryOperation = [0xC1, 0xD1, 0xD3, 0xFF].contains(opcode)
                let accumulatorMoffs = (0xA0...0xA3).contains(opcode)
                guard opcode == 0x98 || opcode == 0x99 || opcode == 0x0F
                        || byteOperation || wordOperation || wordALUOperation || wordUnaryOperation || accumulatorMoffs || stringOperation else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
            }

            // F3 90 is PAUSE; F3 string instructions use REP/REPE semantics.
            if endbrPrefix && opcode == 0x90 {
                endbrPrefix = false
                repeatPrefix = false
                repeatWhileEqual = false
            }
            if endbrPrefix && stringOperation { endbrPrefix = false }
            if endbrPrefix && opcode != 0x0F {
                rip = instructionAddress
                return .unsupportedInstruction(address: instructionAddress)
            }

            if lockPrefix && opcode != 0x86 && opcode != 0x87 && opcode != 0x0F {
                rip = instructionAddress
                return .unsupportedInstruction(address: instructionAddress)
            }

            var instructionCost: UInt64 = 1
            var instructionCompleted = true
            switch opcode {
            case 0x50...0x57: // PUSH r64
                let index = Int(opcode - 0x50) | (rex & 0x01 != 0 ? 8 : 0)
                guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                let nextStackPointer = registers[4] - 8
                guard memory.writeUInt64(registers[index], offset: nextStackPointer) else {
                    return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                }
                registers[4] = nextStackPointer
            case 0x58...0x5F: // POP r64
                let index = Int(opcode - 0x58) | (rex & 0x01 != 0 ? 8 : 0)
                guard let value = readUInt64(at: registers[4]) else {
                    return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress)
                }
                let (nextStackPointer, overflow) = registers[4].addingReportingOverflow(8)
                guard !overflow else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                if index == 4 {
                    registers[4] = value
                } else {
                    registers[4] = nextStackPointer
                    registers[index] = value
                }
            case 0x68: // PUSH sign-extended imm32
                guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                let value = UInt64(bitPattern: Int64(Int32(bitPattern: raw)))
                guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                let nextStackPointer = registers[4] - 8
                guard memory.writeUInt64(value, offset: nextStackPointer) else {
                    return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                }
                registers[4] = nextStackPointer
            case 0x6A: // PUSH sign-extended imm8
                guard let raw = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let value = UInt64(bitPattern: Int64(Int8(bitPattern: raw)))
                guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                let nextStackPointer = registers[4] - 8
                guard memory.writeUInt64(value, offset: nextStackPointer) else {
                    return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                }
                registers[4] = nextStackPointer
            case 0x90...0x97: // XCHG AX/EAX/RAX, r16/r32/r64
                let index = Int(opcode - 0x90) | (rex & 0x01 != 0 ? 8 : 0)
                if index != 0 {
                    if rex & 0x08 != 0 {
                        registers.swapAt(0, index)
                    } else if operandSizeOverride {
                        let accumulator = UInt16(truncatingIfNeeded: registers[0])
                        let value = UInt16(truncatingIfNeeded: registers[index])
                        registers[0] = (registers[0] & ~UInt64(0xFFFF)) | UInt64(value)
                        registers[index] = (registers[index] & ~UInt64(0xFFFF)) | UInt64(accumulator)
                    } else {
                        let accumulator = UInt32(truncatingIfNeeded: registers[0])
                        let value = UInt32(truncatingIfNeeded: registers[index])
                        registers[0] = UInt64(value)
                        registers[index] = UInt64(accumulator)
                    }
                }
            case 0x9C: // PUSHFQ
                guard !operandSizeOverride else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                let nextStackPointer = registers[4] - 8
                let pushedFlags = (flags | Self.rflagsFixedBit)
                    & ~(Self.rflagsResumeFlag | Self.rflagsVirtual8086Mask)
                guard memory.writeUInt64(pushedFlags, offset: nextStackPointer) else {
                    return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                }
                registers[4] = nextStackPointer
            case 0x9D: // POPFQ; CPL3 cannot change IF, IOPL, or reserved bits.
                guard !operandSizeOverride else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let poppedFlags = readUInt64(at: registers[4]) else {
                    return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress)
                }
                let (nextStackPointer, overflow) = registers[4].addingReportingOverflow(8)
                guard !overflow else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                registers[4] = nextStackPointer
                flags = (flags & ~Self.rflagsUserMutableMask)
                    | (poppedFlags & Self.rflagsUserMutableMask)
                    | Self.rflagsFixedBit
            case 0x9E: // SAHF
                let status = (registers[0] >> 8) & Self.rflagsStatusMask
                flags = (flags & ~Self.rflagsStatusMask) | status | Self.rflagsFixedBit
            case 0x9F: // LAHF
                let status = (flags & Self.rflagsStatusMask) | Self.rflagsFixedBit
                registers[0] = (registers[0] & ~UInt64(0xFF00)) | (status << 8)
            case 0x86: // XCHG r/m8,r8; memory form is implicitly atomic.
                guard let modRM = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                guard let decoded = decodeRM(modRM, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                if lockPrefix, case .register = decoded.operand {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let source = readByteRegister(decoded.reg, rex: rex)
                switch decoded.operand {
                case .register(let index):
                    let previous = readByteRegister(index, rex: rex)
                    writeByteRegister(source, encodedIndex: index, rex: rex)
                    writeByteRegister(previous, encodedIndex: decoded.reg, rex: rex)
                case .memory(let address):
                    guard let previous = memory.exchangeByte(source, offset: address) else {
                        return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                    }
                    writeByteRegister(previous, encodedIndex: decoded.reg, rex: rex)
                }
            case 0x87: // XCHG r/m16,r/m32,r/m64; memory form is implicitly atomic.
                guard let modRM = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                guard let decoded = decodeRM(modRM, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                if lockPrefix, case .register = decoded.operand {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let source: UInt64 = width64 ? registers[decoded.reg]
                    : (width16
                        ? UInt64(UInt16(truncatingIfNeeded: registers[decoded.reg]))
                        : UInt64(UInt32(truncatingIfNeeded: registers[decoded.reg])))
                switch decoded.operand {
                case .register(let index):
                    if width64 {
                        registers.swapAt(index, decoded.reg)
                    } else if width16 {
                        let previous = UInt16(truncatingIfNeeded: registers[index])
                        registers[index] = (registers[index] & ~UInt64(0xFFFF)) | source
                        registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | UInt64(previous)
                    } else {
                        let previous = UInt32(truncatingIfNeeded: registers[index])
                        registers[index] = source
                        registers[decoded.reg] = UInt64(previous)
                    }
                case .memory(let address):
                    if width64 {
                        guard let previous = memory.exchangeUInt64(source, offset: address) else {
                            return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                        }
                        registers[decoded.reg] = previous
                    } else if width16 {
                        guard let previous = memory.exchangeUInt16(UInt16(truncatingIfNeeded: source), offset: address) else {
                            return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                        }
                        registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | UInt64(previous)
                    } else {
                        guard let previous = memory.exchangeUInt32(UInt32(truncatingIfNeeded: source), offset: address) else {
                            return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                        }
                        registers[decoded.reg] = UInt64(previous)
                    }
                }
            case 0xF4: // HLT
                halted = true
                instructionCount &+= 1
                return .halted
            case 0xF5: // CMC
                flags ^= Self.rflagsCarryMask
            case 0xF8: // CLC
                flags &= ~Self.rflagsCarryMask
            case 0xF9: // STC
                flags |= Self.rflagsCarryMask
            case 0xFC: // CLD
                flags &= ~Self.rflagsDirectionMask
            case 0xFD: // STD
                flags |= Self.rflagsDirectionMask
            case 0xCC: // INT3
                rip = instructionAddress
                return .unsupportedInstruction(address: instructionAddress)
            case 0xB0...0xB7: // MOV r8, imm8
                guard let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let index = Int(opcode - 0xB0) | (rex & 0x01 != 0 ? 8 : 0)
                writeByteRegister(immediate, encodedIndex: index, rex: rex)
            case 0xB8...0xBF: // MOV r16/r32/r64, immediate
                let index = Int(opcode - 0xB8) | (rex & 0x01 != 0 ? 8 : 0)
                if rex & 0x08 != 0 {
                    guard let immediate = fetchUInt64() else { return instructionFetchFailure(at: instructionAddress) }
                    registers[index] = immediate
                } else if operandSizeOverride {
                    guard let immediate = fetchUInt16() else { return instructionFetchFailure(at: instructionAddress) }
                    registers[index] = (registers[index] & ~UInt64(0xFFFF)) | UInt64(immediate)
                } else {
                    guard let immediate = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                    registers[index] = UInt64(immediate)
                }
            case 0x98: // CBW, CWDE or CDQE
                if rex & 0x08 != 0 {
                    let eax = UInt32(truncatingIfNeeded: registers[0])
                    registers[0] = UInt64(bitPattern: Int64(Int32(bitPattern: eax)))
                } else if operandSizeOverride {
                    let al = UInt8(truncatingIfNeeded: registers[0])
                    let ax = UInt16(truncatingIfNeeded: Int16(Int8(bitPattern: al)))
                    registers[0] = (registers[0] & ~UInt64(0xFFFF)) | UInt64(ax)
                } else {
                    let ax = UInt16(truncatingIfNeeded: registers[0])
                    let signExtended = Int32(Int16(bitPattern: ax))
                    registers[0] = UInt64(UInt32(bitPattern: signExtended))
                }
            case 0x99: // CWD, CDQ or CQO
                if rex & 0x08 != 0 {
                    registers[2] = (registers[0] & (UInt64(1) << 63)) == 0 ? 0 : UInt64.max
                } else if operandSizeOverride {
                    let ax = UInt16(truncatingIfNeeded: registers[0])
                    let dx: UInt16 = ax & 0x8000 == 0 ? 0 : UInt16.max
                    registers[2] = (registers[2] & ~UInt64(0xFFFF)) | UInt64(dx)
                } else {
                    registers[2] = (registers[0] & (UInt64(1) << 31)) == 0 ? 0 : UInt64(UInt32.max)
                }
            case 0xEB: // JMP rel8
                guard let raw = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                rip = addSigned(Int8(bitPattern: raw), to: rip)
            case 0xE9: // JMP rel32
                guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                rip = addSigned(Int32(bitPattern: raw), to: rip)
            case 0xE8: // CALL rel32
                guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                let target = addSigned(Int32(bitPattern: raw), to: rip)
                guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                let nextStackPointer = registers[4] - 8
                guard memory.writeUInt64(rip, offset: nextStackPointer) else {
                    return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                }
                registers[4] = nextStackPointer
                rip = target
            case 0xC2: // RET imm16
                guard let adjustment = fetchUInt16() else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard let target = readUInt64(at: registers[4]) else {
                    return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress)
                }
                let (nextStackPointer, overflow) = registers[4].addingReportingOverflow(8 + UInt64(adjustment))
                guard !overflow else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                registers[4] = nextStackPointer
                rip = target
            case 0xC9: // LEAVE
                let framePointer = registers[5]
                guard let value = readUInt64(at: framePointer) else {
                    return memoryFaultExit(address: framePointer, instructionRIP: instructionAddress)
                }
                let (nextStackPointer, overflow) = framePointer.addingReportingOverflow(8)
                guard !overflow else { return memoryFaultExit(address: framePointer, instructionRIP: instructionAddress) }
                registers[4] = nextStackPointer
                registers[5] = value
            case 0xF6: // TEST, NOT and NEG r/m8
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let group = (modrm >> 3) & 7
                guard group == 0 || group == 2 || group == 3 || group == 4 || group == 5 || group == 6 || group == 7 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: group == 0 ? 1 : 0) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard let source = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                switch group {
                case 0:
                    guard let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                    flags = X86_64ALU.and8(source, immediate, flags: flags).flags
                case 2:
                    guard writeByteOperand(~source, to: decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                case 3:
                    let result = X86_64ALU.subtract8(0, source, flags: flags)
                    guard writeByteOperand(UInt8(truncatingIfNeeded: result.value), to: decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    flags = result.flags
                case 4, 5:
                    executeOneOperandMultiply(UInt64(source), width: 8, signed: group == 5)
                case 6, 7:
                    guard executeOneOperandDivision(UInt64(source), width: 8, signed: group == 7) else {
                        rip = instructionAddress
                        return .divideError(address: instructionAddress)
                    }
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
            case 0xFE: // INC and DEC r/m8
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let group = (modrm >> 3) & 7
                guard group == 0 || group == 1 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard let source = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                let previousCarry = flags & X86_64ALU.carry
                let result = group == 0
                    ? X86_64ALU.add8(source, 1, flags: flags)
                    : X86_64ALU.subtract8(source, 1, flags: flags)
                let nextFlags = (result.flags & ~X86_64ALU.carry) | previousCarry
                guard writeByteOperand(UInt8(truncatingIfNeeded: result.value), to: decoded.operand, modrm: modrm, rex: rex) else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                flags = nextFlags
            case 0xF7: // TEST, NOT and NEG r/m16/r/m32/r/m64
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let group = (modrm >> 3) & 7
                guard group == 0 || group == 2 || group == 3 || group == 4 || group == 5 || group == 6 || group == 7 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let immediateBytes: UInt8 = group == 0 ? (width16 ? 2 : 4) : 0
                guard let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: immediateBytes) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                switch group {
                case 0:
                    if width16 {
                        guard let immediate = fetchUInt16() else {
                            return instructionFetchFailure(at: instructionAddress)
                        }
                        guard let source = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = X86_64ALU.and16(source, immediate, flags: flags).flags
                    } else {
                        guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                        let immediate = width64
                            ? UInt64(bitPattern: Int64(Int32(bitPattern: raw)))
                            : UInt64(raw)
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = X86_64ALU.and(source, immediate, width64: width64, flags: flags).flags
                    }
                case 2:
                    if width16 {
                        guard let source = readWordOperand(decoded.operand),
                              writeWordOperand(~source, to: decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    } else {
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
                        guard writeOperand((~source) & mask, to: decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    }
                case 3:
                    if width16 {
                        guard let source = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        let result = X86_64ALU.subtract16(0, source, flags: flags)
                        guard writeWordOperand(UInt16(truncatingIfNeeded: result.value), to: decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = result.flags
                    } else {
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        let result = X86_64ALU.subtract(0, source, width64: width64, flags: flags)
                        guard writeOperand(result.value, to: decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = result.flags
                    }
                case 4, 5:
                    if width16 {
                        guard let source = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        executeOneOperandMultiply(UInt64(source), width: 16, signed: group == 5)
                    } else {
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        executeOneOperandMultiply(source, width: width64 ? 64 : 32, signed: group == 5)
                    }
                case 6, 7:
                    if width16 {
                        guard let source = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        guard executeOneOperandDivision(UInt64(source), width: 16, signed: group == 7) else {
                            rip = instructionAddress
                            return .divideError(address: instructionAddress)
                        }
                    } else {
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        guard executeOneOperandDivision(source, width: width64 ? 64 : 32, signed: group == 7) else {
                            rip = instructionAddress
                            return .divideError(address: instructionAddress)
                        }
                    }
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
            case 0xFF: // INC, DEC, indirect CALL, JMP and PUSH
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let group = (modrm >> 3) & 7
                if group == 0 || group == 1 {
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let previousCarry = flags & X86_64ALU.carry
                    if width16 {
                        guard let source = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        let result = group == 0
                            ? X86_64ALU.add16(source, 1, flags: flags)
                            : X86_64ALU.subtract16(source, 1, flags: flags)
                        let nextFlags = (result.flags & ~X86_64ALU.carry) | previousCarry
                        guard writeWordOperand(UInt16(truncatingIfNeeded: result.value), to: decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = nextFlags
                    } else {
                        guard let source = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        let result = group == 0
                            ? X86_64ALU.add(source, 1, width64: width64, flags: flags)
                            : X86_64ALU.subtract(source, 1, width64: width64, flags: flags)
                        let nextFlags = (result.flags & ~X86_64ALU.carry) | previousCarry
                        guard writeOperand(result.value, to: decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        flags = nextFlags
                    }
                } else {
                    guard group == 2 || group == 4 || group == 6 else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    if operandSizeOverride && (rex & 0x08) == 0 {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let target = readOperand(decoded.operand, width64: true) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    if group == 2 || group == 6 {
                        guard registers[4] >= 8 else { return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress) }
                        let nextStackPointer = registers[4] - 8
                        let value = group == 2 ? rip : target
                        guard memory.writeUInt64(value, offset: nextStackPointer) else {
                            return memoryFaultExit(address: nextStackPointer, instructionRIP: instructionAddress)
                        }
                        registers[4] = nextStackPointer
                    }
                    if group != 6 { rip = target }
                }
            case 0xC3: // RET
                guard let target = readUInt64(at: registers[4]) else {
                    return memoryFaultExit(address: registers[4], instructionRIP: instructionAddress)
                }
                registers[4] &+= 8
                rip = target
            case 0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3: // ROL/ROR/RCL/RCR/SHL/SHR/SAR
                let byteWidth = opcode == 0xC0 || opcode == 0xD0 || opcode == 0xD2
                let hasImmediate = opcode == 0xC0 || opcode == 0xC1
                guard let modrm = fetchByte(),
                      let decoded = decodeRM(modrm, rex: rex,
                                             trailingImmediateBytes: hasImmediate ? 1 : 0) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let group = (modrm >> 3) & 7
                var rotateKind: X86_64ALU.RotateKind?
                var carryRotateKind: X86_64ALU.CarryRotateKind?
                var shiftKind: X86_64ALU.ShiftKind?
                switch group {
                case 0: rotateKind = .left
                case 1: rotateKind = .right
                case 2: carryRotateKind = .left
                case 3: carryRotateKind = .right
                case 4, 6: shiftKind = .left // SAL is an alias for SHL.
                case 5: shiftKind = .logicalRight
                case 7: shiftKind = .arithmeticRight
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let count: UInt8
                if hasImmediate {
                    guard let immediate = fetchByte() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    count = immediate
                } else if opcode == 0xD0 || opcode == 0xD1 {
                    count = 1
                } else {
                    count = UInt8(truncatingIfNeeded: registers[1])
                }
                let width64 = !byteWidth && rex & 0x08 != 0
                let width16 = !byteWidth && operandSizeOverride && !width64
                // Zero-effective counts preserve ALU value/flags, but memory
                // operands still require the architectural read-modify-write access.
                let result: X86_64ALU.Result
                if byteWidth {
                    guard let source = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    if let rotateKind {
                        result = X86_64ALU.rotate8(source, count: count, kind: rotateKind, flags: flags)
                    } else if let carryRotateKind {
                        result = X86_64ALU.rotateThroughCarry8(source, count: count,
                                                               kind: carryRotateKind, flags: flags)
                    } else if let shiftKind {
                        result = X86_64ALU.shift8(source, count: count, kind: shiftKind, flags: flags)
                    } else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                } else if width16 {
                    guard let source = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    if let rotateKind {
                        result = X86_64ALU.rotate16(source, count: count, kind: rotateKind, flags: flags)
                    } else if let carryRotateKind {
                        result = X86_64ALU.rotateThroughCarry16(source, count: count,
                                                                kind: carryRotateKind, flags: flags)
                    } else if let shiftKind {
                        result = X86_64ALU.shift16(source, count: count, kind: shiftKind, flags: flags)
                    } else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                } else {
                    guard let source = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    if let rotateKind {
                        result = X86_64ALU.rotate(source, count: count, kind: rotateKind,
                                                  width64: width64, flags: flags)
                    } else if let carryRotateKind {
                        result = X86_64ALU.rotateThroughCarry(source, count: count,
                                                              kind: carryRotateKind,
                                                              width64: width64, flags: flags)
                    } else if let shiftKind {
                        result = X86_64ALU.shift(source, count: count, kind: shiftKind,
                                                 width64: width64, flags: flags)
                    } else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                }
                let writeSucceeded: Bool
                if byteWidth {
                    writeSucceeded = writeByteOperand(UInt8(truncatingIfNeeded: result.value),
                                                       to: decoded.operand, modrm: modrm, rex: rex)
                } else if width16 {
                    writeSucceeded = writeWordOperand(UInt16(truncatingIfNeeded: result.value),
                                                       to: decoded.operand)
                } else {
                    writeSucceeded = writeOperand(result.value, to: decoded.operand, width64: width64)
                }
                guard writeSucceeded else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                flags = result.flags
            case 0xC6: // MOV r/m8, imm8
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                guard ((modrm >> 3) & 7) == 0 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: 1),
                      let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                guard writeByteOperand(immediate, to: decoded.operand, modrm: modrm, rex: rex) else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
            case 0xC7:
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let immediateBytes: UInt8 = width16 ? 2 : 4
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: immediateBytes) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard (modrm >> 3) & 7 == 0 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let value: UInt64
                if width64 {
                    guard let immediate = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                    value = UInt64(bitPattern: Int64(Int32(bitPattern: immediate)))
                } else if width16 {
                    guard let immediate = fetchUInt16() else { return instructionFetchFailure(at: instructionAddress) }
                    value = UInt64(immediate)
                } else {
                    guard let immediate = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                    value = UInt64(immediate)
                }
                let writeSucceeded = width16
                    ? writeWordOperand(UInt16(truncatingIfNeeded: value), to: decoded.operand)
                    : writeOperand(value, to: decoded.operand, width64: width64)
                guard writeSucceeded else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
            case 0x63: // MOVSXD r16/r32/r64, r/m16/r/m32
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                if width16 {
                    guard let raw = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    // A 16-bit MOVSXD sign-extends to 16 bits (a bitwise copy)
                    // and preserves the destination's upper 48 bits.
                    registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | UInt64(raw)
                } else {
                    guard let raw = readOperand(decoded.operand, width64: false) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let signed = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: raw)))
                    let value = width64
                        ? UInt64(bitPattern: signed)
                        : UInt64(UInt32(truncatingIfNeeded: signed))
                    registers[decoded.reg] = value
                }
            case 0x69, 0x6B: // IMUL r16/r32/r64, r/m16/r/m32/r/m64, immediate
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let immediateBytes: UInt8 = opcode == 0x69 ? (width16 ? 2 : 4) : 1
                guard let modrm = fetchByte(),
                      let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: immediateBytes) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let immediate: UInt64
                if opcode == 0x69 {
                    if width16 {
                        guard let raw = fetchUInt16() else { return instructionFetchFailure(at: instructionAddress) }
                        immediate = UInt64(raw)
                    } else {
                        guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                        immediate = width64
                            ? UInt64(bitPattern: Int64(Int32(bitPattern: raw)))
                            : UInt64(UInt32(bitPattern: Int32(bitPattern: raw)))
                    }
                } else {
                    guard let raw = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                    if width64 {
                        immediate = UInt64(bitPattern: Int64(Int8(bitPattern: raw)))
                    } else if width16 {
                        immediate = UInt64(UInt16(bitPattern: Int16(Int8(bitPattern: raw))))
                    } else {
                        immediate = UInt64(UInt32(bitPattern: Int32(Int8(bitPattern: raw))))
                    }
                }
                let source: UInt64
                if width16 {
                    guard let word = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    source = UInt64(word)
                } else {
                    guard let value = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    source = value
                }
                let result = width16
                    ? X86_64ALU.multiply16(source, immediate, flags: flags)
                    : X86_64ALU.multiply(source, immediate, width64: width64, flags: flags)
                flags = result.flags
                if width64 {
                    registers[decoded.reg] = result.value
                } else if width16 {
                    registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | (result.value & 0xFFFF)
                } else {
                    registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: result.value))
                }
            case 0x80: // ADD/OR/AND/SUB/XOR/CMP r/m8, imm8
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let group = (modrm >> 3) & 7
                guard group == 0 || group == 1 || group == 2 || group == 3 || group == 4 || group == 5 || group == 6 || group == 7 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                guard let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: 1),
                      let immediate = fetchByte(),
                      let lhs = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let result: X86_64ALU.Result
                switch group {
                case 0: result = X86_64ALU.add8(lhs, immediate, flags: flags)
                case 1: result = X86_64ALU.or8(lhs, immediate, flags: flags)
                case 4: result = X86_64ALU.and8(lhs, immediate, flags: flags)
                case 5, 7: result = X86_64ALU.subtract8(lhs, immediate, flags: flags)
                case 6: result = X86_64ALU.xor8(lhs, immediate, flags: flags)
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                if group != 7 && !writeByteOperand(UInt8(truncatingIfNeeded: result.value),
                    to: decoded.operand, modrm: modrm, rex: rex) {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                flags = result.flags
            case 0xA0...0xA3: // MOV accumulator <-> absolute moffs address
                guard let offset = fetchUInt64() else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let (address, addressOverflow) = activeSegmentBase.addingReportingOverflow(offset)
                guard !addressOverflow else { return memoryFaultExit(address: offset, instructionRIP: instructionAddress) }
                let width: Int = (opcode == 0xA0 || opcode == 0xA2)
                    ? 8 : ((rex & 0x08) != 0 ? 64 : (operandSizeOverride ? 16 : 32))
                if opcode == 0xA0 || opcode == 0xA1 {
                    let value: UInt64?
                    switch width {
                    case 8:
                        value = memory.readByte(offset: address).map(UInt64.init)
                    case 16:
                        value = memory.readUInt16(offset: address).map(UInt64.init)
                    case 32:
                        value = memory.readUInt32(offset: address).map(UInt64.init)
                    default:
                        value = memory.readUInt64(offset: address)
                    }
                    guard let value else { return memoryFaultExit(address: address, instructionRIP: instructionAddress) }
                    switch width {
                    case 8:
                        registers[0] = (registers[0] & ~UInt64(0xFF)) | value
                    case 16:
                        registers[0] = (registers[0] & ~UInt64(0xFFFF)) | value
                    case 32:
                        registers[0] = UInt64(UInt32(truncatingIfNeeded: value))
                    default:
                        registers[0] = value
                    }
                } else {
                    let value = registers[0]
                    let didWrite: Bool
                    switch width {
                    case 8:
                        didWrite = memory.writeByte(UInt8(truncatingIfNeeded: value), offset: address)
                    case 16:
                        didWrite = memory.write(Data([
                            UInt8(truncatingIfNeeded: value),
                            UInt8(truncatingIfNeeded: value >> 8)
                        ]), offset: address)
                    case 32:
                        didWrite = memory.writeUInt32(UInt32(truncatingIfNeeded: value), offset: address)
                    default:
                        didWrite = memory.writeUInt64(value, offset: address)
                    }
                    guard didWrite else { return memoryFaultExit(address: address, instructionRIP: instructionAddress) }
                }
            case 0xA4...0xA7, 0xAA...0xAF: // MOVS/CMPS/STOS/LODS/SCAS
                let outcome = executeStringInstruction(
                    opcode: opcode,
                    repeatPrefix: repeatPrefix,
                    repeatWhileEqual: repeatWhileEqual,
                    operandSizeOverride: operandSizeOverride,
                    rex: rex,
                    instructionAddress: instructionAddress,
                    maximumIterations: min(maxInstructions - executed, 65_536)
                )
                instructionCost = max(1, outcome.iterationsExecuted)
                instructionCompleted = outcome.completed
                if let exit = outcome.exit { return exit }
            case 0x04, 0x0C, 0x14, 0x1C, 0x24, 0x2C, 0x34, 0x3C: // AL, imm8
                guard let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let accumulator = readByteRegister(0, rex: rex)
                let carryIn = flags & X86_64ALU.carry != 0
                let operation = opcode & 0xF8
                let result: X86_64ALU.Result
                switch operation {
                case 0x00: result = X86_64ALU.add8(accumulator, immediate, flags: flags)
                case 0x08: result = X86_64ALU.or8(accumulator, immediate, flags: flags)
                case 0x10: result = X86_64ALU.addWithCarry8(accumulator, immediate, carryIn: carryIn, flags: flags)
                case 0x18: result = X86_64ALU.subtractWithBorrow8(accumulator, immediate, borrowIn: carryIn, flags: flags)
                case 0x20: result = X86_64ALU.and8(accumulator, immediate, flags: flags)
                case 0x28, 0x38: result = X86_64ALU.subtract8(accumulator, immediate, flags: flags)
                case 0x30: result = X86_64ALU.xor8(accumulator, immediate, flags: flags)
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                if operation != 0x38 {
                    writeByteRegister(UInt8(truncatingIfNeeded: result.value), encodedIndex: 0, rex: rex)
                }
                flags = result.flags
            case 0x05, 0x0D, 0x15, 0x1D, 0x25, 0x2D, 0x35, 0x3D: // AX/EAX/RAX, imm16/32
                let width64 = (rex & 0x08) != 0
                let width16 = operandSizeOverride && !width64
                let rawImmediate: UInt64
                if width16 {
                    guard let immediate = fetchUInt16() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    rawImmediate = UInt64(immediate)
                } else {
                    guard let immediate = fetchUInt32() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    rawImmediate = width64
                        ? UInt64(bitPattern: Int64(Int32(bitPattern: immediate)))
                        : UInt64(immediate)
                }

                let lhs = width16
                    ? UInt64(UInt16(truncatingIfNeeded: registers[0]))
                    : (width64 ? registers[0] : UInt64(UInt32(truncatingIfNeeded: registers[0])))
                let carryIn = flags & X86_64ALU.carry != 0
                let operation = opcode & 0xF8
                let result: X86_64ALU.Result
                switch operation {
                case 0x00:
                    result = width16
                        ? X86_64ALU.add16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.add(lhs, rawImmediate, width64: width64, flags: flags)
                case 0x08:
                    result = width16
                        ? X86_64ALU.or16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.or(lhs, rawImmediate, width64: width64, flags: flags)
                case 0x10:
                    result = width16
                        ? X86_64ALU.addWithCarry16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), carryIn: carryIn, flags: flags)
                        : X86_64ALU.addWithCarry(lhs, rawImmediate, width64: width64, carryIn: carryIn, flags: flags)
                case 0x18:
                    result = width16
                        ? X86_64ALU.subtractWithBorrow16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), borrowIn: carryIn, flags: flags)
                        : X86_64ALU.subtractWithBorrow(lhs, rawImmediate, width64: width64, borrowIn: carryIn, flags: flags)
                case 0x20:
                    result = width16
                        ? X86_64ALU.and16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.and(lhs, rawImmediate, width64: width64, flags: flags)
                case 0x28, 0x38:
                    result = width16
                        ? X86_64ALU.subtract16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.subtract(lhs, rawImmediate, width64: width64, flags: flags)
                case 0x30:
                    result = width16
                        ? X86_64ALU.xor16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.xor(lhs, rawImmediate, width64: width64, flags: flags)
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }

                if operation != 0x38 {
                    if width16 {
                        registers[0] = (registers[0] & ~UInt64(0xFFFF))
                            | UInt64(UInt16(truncatingIfNeeded: result.value))
                    } else {
                        registers[0] = width64
                            ? result.value
                            : UInt64(UInt32(truncatingIfNeeded: result.value))
                    }
                }
                flags = result.flags
            case 0xA8: // TEST AL, imm8
                guard let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                flags = X86_64ALU.and8(readByteRegister(0, rex: rex), immediate, flags: flags).flags
            case 0x88, 0x8A: // MOV r/m8, r8 and MOV r8, r/m8
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                if opcode == 0x88 {
                    let value = readByteRegister(decoded.reg, rex: rex)
                    guard writeByteOperand(value, to: decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                } else {
                    guard let value = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    writeByteRegister(value, encodedIndex: decoded.reg, rex: rex)
                }
            case 0x00, 0x02, 0x08, 0x0A, 0x10, 0x12, 0x18, 0x1A, 0x20, 0x22, 0x28, 0x2A, 0x30, 0x32, 0x38, 0x3A, 0x84:
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard let rmValue = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                }
                let regValue = readByteRegister(decoded.reg, rex: rex)
                if opcode == 0x84 {
                    flags = X86_64ALU.and8(rmValue, regValue, flags: flags).flags
                } else {
                    let reverseDirection = opcode & 0x02 != 0
                    let lhs = reverseDirection ? regValue : rmValue
                    let rhs = reverseDirection ? rmValue : regValue
                    let operation = opcode & 0xF8
                    let result: X86_64ALU.Result
                    let carryIn = flags & X86_64ALU.carry != 0
                    switch operation {
                    case 0x00: result = X86_64ALU.add8(lhs, rhs, flags: flags)
                    case 0x10: result = X86_64ALU.addWithCarry8(lhs, rhs, carryIn: carryIn, flags: flags)
                    case 0x08: result = X86_64ALU.or8(lhs, rhs, flags: flags)
                    case 0x20: result = X86_64ALU.and8(lhs, rhs, flags: flags)
                    case 0x18: result = X86_64ALU.subtractWithBorrow8(lhs, rhs, borrowIn: carryIn, flags: flags)
                    case 0x28, 0x38: result = X86_64ALU.subtract8(lhs, rhs, flags: flags)
                    case 0x30: result = X86_64ALU.xor8(lhs, rhs, flags: flags)
                    default:
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    if operation != 0x38 {
                        let value = UInt8(truncatingIfNeeded: result.value)
                        if reverseDirection {
                            writeByteRegister(value, encodedIndex: decoded.reg, rex: rex)
                        } else if !writeByteOperand(value, to: decoded.operand, modrm: modrm, rex: rex) {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    }
                    flags = result.flags
                }
            case 0x89, 0x8B:
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let sourceRegister = decoded.reg
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                if opcode == 0x89 {
                    let succeeded = width16
                        ? writeWordOperand(UInt16(truncatingIfNeeded: registers[sourceRegister]), to: decoded.operand)
                        : writeOperand(registers[sourceRegister], to: decoded.operand, width64: width64)
                    guard succeeded else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                } else if width16 {
                    guard let value = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    registers[sourceRegister] = (registers[sourceRegister] & ~UInt64(0xFFFF)) | UInt64(value)
                } else {
                    guard let value = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    registers[sourceRegister] = width64 ? value : UInt64(UInt32(truncatingIfNeeded: value))
                }
            case 0x8D:
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex, includeSegmentBase: false) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                guard case .memory(let address) = decoded.operand else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                registers[decoded.reg] = rex & 0x08 != 0
                    ? address
                    : UInt64(UInt32(truncatingIfNeeded: address))
            case 0x01, 0x03, 0x09, 0x0B, 0x11, 0x13, 0x19, 0x1B, 0x21, 0x23, 0x29, 0x2B, 0x31, 0x33, 0x39, 0x3B, 0x85:
                guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let reg = decoded.reg
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let registerIsDestination = opcode == 0x03 || opcode == 0x0B || opcode == 0x13 || opcode == 0x1B || opcode == 0x23 || opcode == 0x2B || opcode == 0x33 || opcode == 0x3B
                let lhs: UInt64
                let rhs: UInt64
                if width16 {
                    if registerIsDestination {
                        lhs = UInt64(UInt16(truncatingIfNeeded: registers[reg]))
                        guard let value = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        rhs = UInt64(value)
                    } else {
                        guard let value = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        lhs = UInt64(value)
                        rhs = UInt64(UInt16(truncatingIfNeeded: registers[reg]))
                    }
                } else if registerIsDestination {
                    lhs = registers[reg]
                    guard let value = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    rhs = value
                } else {
                    guard let value = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    lhs = value
                    rhs = registers[reg]
                }
                let result: X86_64ALU.Result
                let carryIn = flags & X86_64ALU.carry != 0
                switch opcode {
                case 0x01, 0x03:
                    result = width16
                        ? X86_64ALU.add16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), flags: flags)
                        : X86_64ALU.add(lhs, rhs, width64: width64, flags: flags)
                case 0x11, 0x13:
                    result = width16
                        ? X86_64ALU.addWithCarry16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), carryIn: carryIn, flags: flags)
                        : X86_64ALU.addWithCarry(lhs, rhs, width64: width64, carryIn: carryIn, flags: flags)
                case 0x19, 0x1B:
                    result = width16
                        ? X86_64ALU.subtractWithBorrow16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), borrowIn: carryIn, flags: flags)
                        : X86_64ALU.subtractWithBorrow(lhs, rhs, width64: width64, borrowIn: carryIn, flags: flags)
                case 0x29, 0x2B, 0x39, 0x3B:
                    result = width16
                        ? X86_64ALU.subtract16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), flags: flags)
                        : X86_64ALU.subtract(lhs, rhs, width64: width64, flags: flags)
                case 0x31, 0x33:
                    result = width16
                        ? X86_64ALU.xor16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), flags: flags)
                        : X86_64ALU.xor(lhs, rhs, width64: width64, flags: flags)
                case 0x09, 0x0B:
                    result = width16
                        ? X86_64ALU.or16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), flags: flags)
                        : X86_64ALU.or(lhs, rhs, width64: width64, flags: flags)
                default:
                    result = width16
                        ? X86_64ALU.and16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rhs), flags: flags)
                        : X86_64ALU.and(lhs, rhs, width64: width64, flags: flags)
                }
                if opcode != 0x39 && opcode != 0x3B && opcode != 0x85 {
                    if width16 {
                        if registerIsDestination {
                            registers[reg] = (registers[reg] & ~UInt64(0xFFFF))
                                | UInt64(UInt16(truncatingIfNeeded: result.value))
                        } else if !writeWordOperand(UInt16(truncatingIfNeeded: result.value), to: decoded.operand) {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    } else if registerIsDestination {
                        registers[reg] = result.value
                    } else if !writeOperand(result.value, to: decoded.operand, width64: width64) {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                }
                flags = result.flags
            case 0x81, 0x83:
                guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let group = (modrm >> 3) & 7
                guard group == 0 || group == 1 || group == 2 || group == 3 || group == 4 || group == 5 || group == 6 || group == 7 else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                let width64 = rex & 0x08 != 0
                let width16 = operandSizeOverride && !width64
                let immediateBytes: UInt8 = opcode == 0x81 ? (width16 ? 2 : 4) : 1
                guard let decoded = decodeRM(modrm, rex: rex, trailingImmediateBytes: immediateBytes) else {
                    return instructionFetchFailure(at: instructionAddress)
                }
                let rawImmediate: UInt64
                if opcode == 0x83 {
                    guard let immediate = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                    if width16 {
                        rawImmediate = UInt64(UInt16(bitPattern: Int16(Int8(bitPattern: immediate))))
                    } else {
                        rawImmediate = width64
                            ? UInt64(bitPattern: Int64(Int8(bitPattern: immediate)))
                            : UInt64(UInt32(bitPattern: Int32(Int8(bitPattern: immediate))))
                    }
                } else if width16 {
                    guard let immediate = fetchUInt16() else { return instructionFetchFailure(at: instructionAddress) }
                    rawImmediate = UInt64(immediate)
                } else {
                    guard let immediate = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                    rawImmediate = width64
                        ? UInt64(bitPattern: Int64(Int32(bitPattern: immediate)))
                        : UInt64(immediate)
                }
                let lhs: UInt64
                if width16 {
                    guard let value = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    lhs = UInt64(value)
                } else {
                    guard let value = readOperand(decoded.operand, width64: width64) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    lhs = value
                }
                let result: X86_64ALU.Result
                let carryIn = flags & X86_64ALU.carry != 0
                switch group {
                case 0:
                    result = width16
                        ? X86_64ALU.add16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.add(lhs, rawImmediate, width64: width64, flags: flags)
                case 2:
                    result = width16
                        ? X86_64ALU.addWithCarry16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), carryIn: carryIn, flags: flags)
                        : X86_64ALU.addWithCarry(lhs, rawImmediate, width64: width64, carryIn: carryIn, flags: flags)
                case 3:
                    result = width16
                        ? X86_64ALU.subtractWithBorrow16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), borrowIn: carryIn, flags: flags)
                        : X86_64ALU.subtractWithBorrow(lhs, rawImmediate, width64: width64, borrowIn: carryIn, flags: flags)
                case 1:
                    result = width16
                        ? X86_64ALU.or16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.or(lhs, rawImmediate, width64: width64, flags: flags)
                case 4:
                    result = width16
                        ? X86_64ALU.and16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.and(lhs, rawImmediate, width64: width64, flags: flags)
                case 5, 7:
                    result = width16
                        ? X86_64ALU.subtract16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.subtract(lhs, rawImmediate, width64: width64, flags: flags)
                case 6:
                    result = width16
                        ? X86_64ALU.xor16(UInt16(truncatingIfNeeded: lhs), UInt16(truncatingIfNeeded: rawImmediate), flags: flags)
                        : X86_64ALU.xor(lhs, rawImmediate, width64: width64, flags: flags)
                default:
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                if group != 7 {
                    if width16 {
                        if !writeWordOperand(UInt16(truncatingIfNeeded: result.value), to: decoded.operand) {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    } else if !writeOperand(result.value, to: decoded.operand, width64: width64) {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                }
                flags = result.flags
            case 0x70...0x7F:
                guard let raw = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                let takeBranch = X86_64ALU.condition(opcode & 0x0F, flags: flags)
                if takeBranch { rip = addSigned(Int8(bitPattern: raw), to: rip) }
            case 0x0F: // Two-byte opcode map
                guard let second = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                if lockPrefix && (repeatPrefix || repnePrefix || endbrPrefix ||
                    (second != 0xB0 && second != 0xB1 && second != 0xC0 && second != 0xC1)) {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                // F2/F3 are accepted for scalar MOV, PSHUFLW/PSHUFHW, and SYSCALL compatibility forms.
                // F3 0F 6F/7F are the explicitly supported MOVDQU load/store forms;
                // F3 0F 1E is reserved for the exact ENDBR64 landing pad.
                // Keep other prefixed two-byte opcodes outside this allowlist.
                if (endbrPrefix && second != 0x05 && second != 0x10 && second != 0x11 && second != 0x1E && second != 0x6F && second != 0x70 && second != 0x7F)
                    || (repnePrefix && second != 0x05 && second != 0x10 && second != 0x11 && second != 0x70) {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
                if operandSizeOverride && (rex & 0x08) == 0 {
                    let supports16BitPrefix =
                        (second >= 0x40 && second <= 0x4F) ||
                        (second >= 0x90 && second <= 0x9F) ||
                        second == 0x10 || second == 0x11 ||
                        (second >= 0x60 && second <= 0x62) ||
                        (second >= 0x64 && second <= 0x66) ||
                        (second >= 0x68 && second <= 0x6A) ||
                        (second >= 0x6C && second <= 0x6D) ||
                        (second >= 0x74 && second <= 0x76) ||
                        second == 0x1F || second == 0x28 || second == 0x29 ||
                        second == 0x50 || second == 0x57 || second == 0x6E || second == 0x6F ||
                        second == 0x70 || second == 0x73 || second == 0x7E || second == 0x7F || second == 0xD7 ||
                        second == 0xA2 ||
                        second == 0xA3 || second == 0xA4 || second == 0xA5 || second == 0xAB || second == 0xAF ||
                        second == 0xAC || second == 0xAD ||
                        second == 0xB0 || second == 0xB1 ||
                        second == 0xB3 || second == 0xB6 || second == 0xBA || second == 0xBB || second == 0xBE ||
                        second == 0xBC || second == 0xBD ||
                         second == 0xC0 || second == 0xC1 ||
                        second == 0xD4 || second == 0xDB || second == 0xDF || second == 0xEB ||
                        second == 0xEF || second == 0xF8 || second == 0xF9 || second == 0xFA || second == 0xFB ||
                        second == 0xFC || second == 0xFD || second == 0xFE ||
                        (second >= 0x80 && second <= 0x8F) ||
                        (second >= 0xC8 && second <= 0xCF)
                    guard supports16BitPrefix else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                }
                if endbrPrefix && (second == 0x6F || second == 0x7F) {
                    guard !operandSizeOverride,
                          let modrm = fetchByte(),
                          let decoded = decodeRM(modrm, rex: rex) else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    if second == 0x6F {
                        guard let value = readSIMDOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        xmmRegisters[decoded.reg] = value
                    } else {
                        guard writeSIMDOperand(xmmRegisters[decoded.reg], to: decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    }

                } else if endbrPrefix && (second == 0x10 || second == 0x11) {
                    guard !operandSizeOverride else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard moveScalarSIMD(decoded.operand, register: decoded.reg,
                                         width64: false, loadToRegister: second == 0x10) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                } else if endbrPrefix && second == 0x1E {
                    guard rex == 0, activeSegmentBase == 0 else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                    guard modrm == 0xFA else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                } else if repnePrefix && (second == 0x10 || second == 0x11) {
                    guard !operandSizeOverride else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard moveScalarSIMD(decoded.operand, register: decoded.reg,
                                         width64: true, loadToRegister: second == 0x10) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                } else if !repeatPrefix &&
                    (second == 0x10 || second == 0x11 || second == 0x28 ||
                     second == 0x29 || second == 0x6F || second == 0x7F) {
                    let isDQA = operandSizeOverride && (second == 0x6F || second == 0x7F)
                    let isVectorMove = second == 0x10 || second == 0x11 ||
                        second == 0x28 || second == 0x29
                    guard isDQA || isVectorMove else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let aligned = isDQA || second == 0x28 || second == 0x29
                    if simdAlignmentFault(decoded.operand, required: aligned) {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    let loadsRegister = second == 0x10 || second == 0x28 || second == 0x6F
                    if loadsRegister {
                        guard let value = readSIMDOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        xmmRegisters[decoded.reg] = value
                    } else {
                        guard writeSIMDOperand(xmmRegisters[decoded.reg], to: decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    }
                } else if second == 0x50 && !repeatPrefix && !repnePrefix && !endbrPrefix {
                    // MOVMSKPS/MOVMSKPD require a register XMM source and zero-extend the sign mask.
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard case let .register(sourceIndex) = decoded.operand else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    let source = xmmRegisters[sourceIndex]
                    let mask: UInt64
                    if operandSizeOverride {
                        mask = ((source.low >> 63) & 1) | (((source.high >> 63) & 1) << 1)
                    } else {
                        mask = ((source.low >> 31) & 1) |
                            (((source.low >> 63) & 1) << 1) |
                            (((source.high >> 31) & 1) << 2) |
                            (((source.high >> 63) & 1) << 3)
                    }
                    registers[decoded.reg] = mask
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix &&
                    (second == 0xD4 || second == 0xF8 || second == 0xF9 || second == 0xFA ||
                     second == 0xFB || second == 0xFC || second == 0xFD || second == 0xFE) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let elementWidth: Int
                    let isAddition: Bool
                    switch second {
                    case 0xFC: elementWidth = 8; isAddition = true
                    case 0xFD: elementWidth = 16; isAddition = true
                    case 0xFE: elementWidth = 32; isAddition = true
                    case 0xD4: elementWidth = 64; isAddition = true
                    case 0xF8: elementWidth = 8; isAddition = false
                    case 0xF9: elementWidth = 16; isAddition = false
                    case 0xFA: elementWidth = 32; isAddition = false
                    default: elementWidth = 64; isAddition = false
                    }
                    let destination = xmmRegisters[decoded.reg]
                    xmmRegisters[decoded.reg] = isAddition
                        ? destination.addPacked(source, elementWidth: elementWidth)
                        : destination.subtractPacked(source, elementWidth: elementWidth)
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix && second == 0x73 {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex),
                          let amount = fetchByte() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let opcodeExtension = (modrm >> 3) & 0x07
                    guard opcodeExtension == 3 || opcodeExtension == 7,
                          case let .register(destinationIndex) = decoded.operand else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    let destination = xmmRegisters[destinationIndex]
                    xmmRegisters[destinationIndex] = opcodeExtension == 7
                        ? destination.shiftBytesLeft(amount)
                        : destination.shiftBytesRight(amount)
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix && second == 0xD7 {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard case let .register(sourceIndex) = decoded.operand else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    let source = xmmRegisters[sourceIndex]
                    var mask: UInt32 = 0
                    for byte in 0..<16 {
                        let word = byte < 8 ? source.low : source.high
                        let value = UInt8(truncatingIfNeeded: word >> ((byte % 8) * 8))
                        if (value & 0x80) != 0 {
                            mask |= UInt32(1) << byte
                        }
                    }
                    registers[decoded.reg] = UInt64(mask)
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix &&
                    ((second >= 0x64 && second <= 0x66) || (second >= 0x74 && second <= 0x76)) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let elementWidth = (second == 0x64 || second == 0x74) ? 8 :
                        ((second == 0x65 || second == 0x75) ? 16 : 32)
                    let destination = xmmRegisters[decoded.reg]
                    xmmRegisters[decoded.reg] = destination.comparePacked(
                        source,
                        elementWidth: elementWidth,
                        greaterThan: second >= 0x64 && second <= 0x66
                    )
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix &&
                    ((second >= 0x60 && second <= 0x62) || (second >= 0x68 && second <= 0x6A) || second == 0x6C || second == 0x6D) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let elementWidth: Int
                    switch second {
                    case 0x60, 0x68: elementWidth = 8
                    case 0x61, 0x69: elementWidth = 16
                    case 0x62, 0x6A: elementWidth = 32
                    default: elementWidth = 64
                    }
                    let usesHighHalf = (second >= 0x68 && second <= 0x6A) || second == 0x6D
                    xmmRegisters[decoded.reg] = xmmRegisters[decoded.reg].unpack(
                        source,
                        elementWidth: elementWidth,
                        high: usesHighHalf
                    )
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix &&
                    (second == 0xDB || second == 0xDF || second == 0xEB) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let destination = xmmRegisters[decoded.reg]
                    switch second {
                    case 0xDB: xmmRegisters[decoded.reg] = destination.and(source) // PAND
                    case 0xDF: xmmRegisters[decoded.reg] = destination.andNot(source) // PANDN
                    default: xmmRegisters[decoded.reg] = destination.or(source) // POR
                    }
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix && second == 0x70 {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex),
                          let control = fetchByte() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    xmmRegisters[decoded.reg] = source.shuffleDwords(control)
                } else if second == 0x70 && repeatPrefix && !operandSizeOverride &&
                    (repnePrefix || endbrPrefix) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex),
                          let control = fetchByte() else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    xmmRegisters[decoded.reg] = xmmRegisters[decoded.reg].shuffleWords(
                        source,
                        control: control,
                        highHalf: endbrPrefix
                    )
                } else if !repeatPrefix && (second == 0x57 || second == 0xEF) {
                    guard second == 0x57 || operandSizeOverride else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let source = readSIMDOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    xmmRegisters[decoded.reg] = xmmRegisters[decoded.reg].xor(source)
                } else if operandSizeOverride && !repeatPrefix && !repnePrefix &&
                    (second == 0x6E || second == 0x7E) {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    if second == 0x6E {
                        guard let value = readOperand(decoded.operand, width64: width64) else {
                            rip = instructionAddress
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        xmmRegisters[decoded.reg] = X86_64SIMD128(low: value, high: 0)
                    } else {
                        guard writeOperand(xmmRegisters[decoded.reg].low, to: decoded.operand, width64: width64) else {
                            rip = instructionAddress
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                    }
                } else if second == 0xB0 || second == 0xB1 || second == 0xC0 || second == 0xC1 {
                    let isByteOperation = second == 0xB0 || second == 0xC0
                    let width = isByteOperation ? 1 : (rex & 0x08 != 0 ? 8 : (operandSizeOverride ? 2 : 4))
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    if lockPrefix, case .register = decoded.operand {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let destination = readSizedOperand(decoded.operand, width: width, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let source = readSizedRegister(decoded.reg, width: width, rex: rex)
                    if second == 0xB0 || second == 0xB1 {
                        let accumulator = readSizedRegister(0, width: width, rex: rex)
                        var comparisonFlags = flags
                        switch width {
                        case 1:
                            comparisonFlags = X86_64ALU.subtract8(UInt8(accumulator), UInt8(destination), flags: flags).flags
                        case 2:
                            comparisonFlags = X86_64ALU.subtract16(UInt16(accumulator), UInt16(destination), flags: flags).flags
                        case 4:
                            comparisonFlags = X86_64ALU.subtract(accumulator, destination, width64: false, flags: flags).flags
                        default:
                            comparisonFlags = X86_64ALU.subtract(accumulator, destination, width64: true, flags: flags).flags
                        }
                        if case .memory(let address) = decoded.operand,
                           !memory.canWrite(offset: address, length: width) {
                            // CMPXCHG performs a destination write cycle regardless of
                            // equality; a failed comparison writes the old value back.
                            return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                        }
                        if accumulator == destination {
                            guard writeSizedOperand(source, to: decoded.operand, width: width, modrm: modrm, rex: rex) else {
                                return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                            }
                        } else {
                            if case .memory = decoded.operand {
                                guard writeSizedOperand(destination, to: decoded.operand, width: width, modrm: modrm, rex: rex) else {
                                    return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                                }
                            }
                            writeSizedRegister(destination, index: 0, width: width, rex: rex)
                        }
                        flags = comparisonFlags
                    } else {
                        // XADD always writes its destination, so reject read-only memory
                        // before committing either the source register or arithmetic flags.
                        if case .memory(let address) = decoded.operand,
                           !memory.canWrite(offset: address, length: width) {
                            return memoryFaultExit(address: address, instructionRIP: instructionAddress)
                        }
                        var resultValue: UInt64 = 0
                        var resultFlags = flags
                        switch width {
                        case 1:
                            let result = X86_64ALU.add8(UInt8(destination), UInt8(source), flags: flags)
                            resultValue = UInt64(result.value)
                            resultFlags = result.flags
                        case 2:
                            let result = X86_64ALU.add16(UInt16(destination), UInt16(source), flags: flags)
                            resultValue = UInt64(result.value)
                            resultFlags = result.flags
                        case 4:
                            let result = X86_64ALU.add(destination, source, width64: false, flags: flags)
                            resultValue = result.value
                            resultFlags = result.flags
                        default:
                            let result = X86_64ALU.add(destination, source, width64: true, flags: flags)
                            resultValue = result.value
                            resultFlags = result.flags
                        }
                        // The current guest runtime has one scheduled guest thread.
                        // Commit the memory destination before changing source registers.
                        if case .memory = decoded.operand {
                            guard writeSizedOperand(resultValue, to: decoded.operand, width: width, modrm: modrm, rex: rex) else {
                                return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                            }
                            writeSizedRegister(destination, index: decoded.reg, width: width, rex: rex)
                        } else {
                            // Preserve XADD's aliasing behavior when source and destination are the same register.
                            writeSizedRegister(destination, index: decoded.reg, width: width, rex: rex)
                            guard writeSizedOperand(resultValue, to: decoded.operand, width: width, modrm: modrm, rex: rex) else {
                                return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                            }
                        }
                        flags = resultFlags
                    }
                } else if second == 0x05 {
                    // SYSCALL saves the post-instruction RIP and guest flags in RCX/R11.
                    registers[1] = rip
                    registers[11] = flags
                    let number = registers[0]
                    if number == 15 {
                        guard restoreSignalFrame() else {
                            halted = true
                            instructionCount &+= 1
                            return .exited(139)
                        }
                        instructionCount &+= 1
                        continue
                    } else if number == 158 {
                        registers[0] = dispatchArchPrctl(operation: registers[7], argument: registers[6])
                    } else {
                        guard let outcome = syscallDispatcher.dispatch(
                            number: number,
                            arg0: registers[7], arg1: registers[6], arg2: registers[2],
                            arg3: registers[10], arg4: registers[8], arg5: registers[9]
                        ) else {
                            rip = instructionAddress
                            return .backendUnavailable("Unsupported Linux x86-64 syscall \(number)")
                        }
                        switch outcome {
                        case .returned(let value):
                            registers[0] = value
                        case .exited(let status):
                            halted = true
                            instructionCount &+= 1
                            return .exited(status)
                        case .paused:
                            rip = instructionAddress
                            return .interrupted
                        }
                    }
                    // A host stop may interrupt a blocking syscall such as read(0, ...).
                    // Side-exit before the guest executes another instruction after that interrupt.
                    if shouldStopExecution() { return .interrupted }
                    if shouldPauseExecution() { return .interrupted }
                } else if second == 0x31 { // RDTSC: expose a monotonic 1 GHz virtual counter.
                    let ticks = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
                    registers[0] = UInt64(UInt32(truncatingIfNeeded: ticks))
                    registers[2] = UInt64(UInt32(truncatingIfNeeded: ticks >> 32))
                } else if second == 0xA2 { // CPUID: expose only features implemented by this interpreter.
                    let leaf = UInt32(truncatingIfNeeded: registers[0])
                    var eax: UInt32 = 0
                    var ebx: UInt32 = 0
                    var ecx: UInt32 = 0
                    var edx: UInt32 = 0
                    switch leaf {
                    case 0:
                        eax = 0x16
                        ebx = 0x756E6547 // "Genu"
                        edx = 0x49656E69 // "ineI"
                        ecx = 0x6C65746E // "ntel"
                    case 1:
                        eax = 0x00000663
                        ebx = 1 << 16 // One addressable logical processor; APIC ID is zero.
                        edx = (1 << 4) | (1 << 15) // TSC and CMOV; no SIMD is advertised.
                    case 0x15:
                        eax = 1
                        ebx = 1
                        ecx = 1_000_000_000 // 1 GHz virtual TSC frequency.
                    case 0x16:
                        eax = 1_000
                        ebx = 1_000
                        ecx = 1_000
                    case 0x80000000:
                        eax = 0x80000001
                    case 0x80000001:
                        edx = (1 << 11) | (1 << 20) | (1 << 29) // SYSCALL, NX and long mode.
                    default:
                        break
                    }
                    registers[0] = UInt64(eax)
                    registers[3] = UInt64(ebx)
                    registers[1] = UInt64(ecx)
                    registers[2] = UInt64(edx)
                } else if second == 0xA3 || second == 0xAB ||
                          second == 0xB3 || second == 0xBB || second == 0xBA {
                    // BT/BTS/BTR/BTC. LOCK-prefixed 0F operations remain rejected by the prefix guard.
                    let immediateForm = second == 0xBA
                    guard let modrm = fetchByte(),
                          let decoded = decodeRM(
                            modrm, rex: rex,
                            trailingImmediateBytes: immediateForm ? 1 : 0
                          ) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let group = (modrm >> 3) & 7
                    let operation: UInt8
                    if immediateForm {
                        guard group >= 4 && group <= 7 else {
                            rip = instructionAddress
                            return .unsupportedInstruction(address: instructionAddress)
                        }
                        operation = group
                    } else {
                        switch second {
                        case 0xA3: operation = 4 // BT
                        case 0xAB: operation = 5 // BTS
                        case 0xB3: operation = 6 // BTR
                        default: operation = 7 // BTC
                        }
                    }

                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let width = width64 ? 64 : (width16 ? 16 : 32)
                    let bitOffset: Int64
                    if immediateForm {
                        guard let immediate = fetchByte() else {
                            return instructionFetchFailure(at: instructionAddress)
                        }
                        bitOffset = Int64(immediate)
                    } else {
                        let rawOffset = registers[decoded.reg]
                        if width64 {
                            bitOffset = Int64(bitPattern: rawOffset)
                        } else if width16 {
                            bitOffset = Int64(Int16(bitPattern: UInt16(truncatingIfNeeded: rawOffset)))
                        } else {
                            bitOffset = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: rawOffset)))
                        }
                    }

                    let target: Operand
                    let bitIndex: Int
                    switch decoded.operand {
                    case .register(_):
                        target = decoded.operand
                        bitIndex = Int(bitOffset & Int64(width - 1))
                    case .memory(let address):
                        let divisor = Int64(width)
                        let quotient = bitOffset / divisor
                        let remainder = bitOffset % divisor
                        let wordIndex = remainder < 0 ? quotient - 1 : quotient
                        let normalizedBit = remainder < 0 ? remainder + divisor : remainder
                        let byteOffset = wordIndex * Int64(width / 8)
                        target = .memory(address &+ UInt64(bitPattern: byteOffset))
                        bitIndex = Int(normalizedBit)
                    }

                    let currentValue: UInt64
                    if width16 {
                        guard let value = readWordOperand(target) else {
                            return memoryFaultExit(address: operandAddress(target), instructionRIP: instructionAddress)
                        }
                        currentValue = UInt64(value)
                    } else {
                        guard let value = readOperand(target, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(target), instructionRIP: instructionAddress)
                        }
                        currentValue = value
                    }

                    let bitMask = UInt64(1) << bitIndex
                    let bitWasSet = currentValue & bitMask != 0
                    let nextFlags = (flags & ~X86_64ALU.carry)
                        | (bitWasSet ? X86_64ALU.carry : 0)

                    if operation != 4 {
                        let updatedValue: UInt64
                        switch operation {
                        case 5: updatedValue = currentValue | bitMask
                        case 6: updatedValue = currentValue & ~bitMask
                        default: updatedValue = currentValue ^ bitMask
                        }
                        let writeSucceeded = width16
                            ? writeWordOperand(UInt16(truncatingIfNeeded: updatedValue), to: target)
                            : writeOperand(updatedValue, to: target, width64: width64)
                        guard writeSucceeded else {
                            return memoryFaultExit(address: operandAddress(target), instructionRIP: instructionAddress)
                        }
                    }
                    flags = nextFlags
                } else if second == 0xBC || second == 0xBD {
                    // BSF/BSR update only ZF; a zero source leaves the destination unchanged.
                    guard let modrm = fetchByte(),
                          let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let source: UInt64
                    if width16 {
                        guard let value = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        source = UInt64(value)
                    } else {
                        guard let value = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        source = value
                    }

                    if source == 0 {
                        flags |= X86_64ALU.zero
                    } else {
                        flags &= ~X86_64ALU.zero
                        let bitIndex = second == 0xBC
                            ? source.trailingZeroBitCount
                            : 63 - source.leadingZeroBitCount
                        if width16 {
                            registers[decoded.reg] =
                                (registers[decoded.reg] & ~0xFFFF) | UInt64(bitIndex)
                        } else if width64 {
                            registers[decoded.reg] = UInt64(bitIndex)
                        } else {
                            registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: bitIndex))
                        }
                    }
                } else if second == 0xA4 || second == 0xA5 ||
                          second == 0xAC || second == 0xAD {
                    let immediateCount = second == 0xA4 || second == 0xAC
                    guard let modrm = fetchByte(),
                          let decoded = decodeRM(
                            modrm, rex: rex,
                            trailingImmediateBytes: immediateCount ? 1 : 0
                          ) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let width = width64 ? 64 : (width16 ? 16 : 32)
                    let count: UInt8
                    if immediateCount {
                        guard let immediate = fetchByte() else {
                            return instructionFetchFailure(at: instructionAddress)
                        }
                        count = immediate
                    } else {
                        count = UInt8(truncatingIfNeeded: registers[1])
                    }

                    let effectiveCount = count & (width64 ? 0x3F : 0x1F)
                    if effectiveCount == 0 { break }

                    let rawSource = registers[decoded.reg]
                    let source: UInt64
                    if width64 {
                        source = rawSource
                    } else if width16 {
                        source = rawSource & 0xFFFF
                    } else {
                        source = UInt64(UInt32(truncatingIfNeeded: rawSource))
                    }

                    let destination: UInt64?
                    if width64 {
                        destination = readOperand(decoded.operand, width64: true)
                    } else if width16 {
                        destination = readWordOperand(decoded.operand).map { UInt64($0) }
                    } else {
                        destination = readOperand(decoded.operand, width64: false)
                    }
                    guard let destination else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }

                    let kind: X86_64ALU.DoubleShiftKind =
                        (second == 0xA4 || second == 0xA5) ? .left : .right
                    let result = X86_64ALU.doubleShift(
                        destination, source: source, count: count,
                        width: width, kind: kind, flags: flags
                    )
                    let writeSucceeded: Bool
                    if width64 {
                        writeSucceeded = writeOperand(result.value, to: decoded.operand, width64: true)
                    } else if width16 {
                        writeSucceeded = writeWordOperand(
                            UInt16(truncatingIfNeeded: result.value), to: decoded.operand
                        )
                    } else {
                        writeSucceeded = writeOperand(result.value, to: decoded.operand, width64: false)
                    }
                    guard writeSucceeded else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    flags = result.flags
                } else if second >= 0x40 && second <= 0x4F {
                    // CMOVcc reads its source even when the condition is false; a
                    // memory source may still fault. Honour 16/32/64-bit operand sizes.
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let source: UInt64?
                    if width64 {
                        source = readOperand(decoded.operand, width64: true)
                    } else if width16 {
                        source = readWordOperand(decoded.operand).map { UInt64($0) }
                    } else {
                        source = readOperand(decoded.operand, width64: false)
                    }
                    guard let source else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    if X86_64ALU.condition(second & 0x0F, flags: flags) {
                        if width64 {
                            registers[decoded.reg] = source
                        } else if width16 {
                            registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | (source & 0xFFFF)
                        } else {
                            registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: source))
                        }
                    } else if !width64 && !width16 {
                        // A 32-bit CMOV in 64-bit mode zero-extends the destination
                        // even when its condition is false.
                        registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: registers[decoded.reg]))
                    }
                } else if second >= 0x90 && second <= 0x9F {
                    // SETcc writes one byte and preserves legacy AH/BH/CH/DH selection.
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let value: UInt8 = X86_64ALU.condition(second & 0x0F, flags: flags) ? 1 : 0
                    if !writeByteOperand(value, to: decoded.operand, modrm: modrm, rex: rex) {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                } else if second >= 0xC8 && second <= 0xCF {
                    // BSWAP is flag-neutral; REX.B selects r8-r15 and REX.W selects 64-bit width.
                    let register = Int(second - 0xC8) | ((rex & 0x01) != 0 ? 8 : 0)
                    if rex & 0x08 != 0 {
                        registers[register] = registers[register].byteSwapped
                    } else {
                        let value = UInt32(truncatingIfNeeded: registers[register]).byteSwapped
                        registers[register] = UInt64(value)
                    }
                } else if second == 0xB6 || second == 0xBE {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let byte = readByteOperand(decoded.operand, modrm: modrm, rex: rex) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let extended = second == 0xB6
                        ? UInt64(byte)
                        : UInt64(bitPattern: Int64(Int8(bitPattern: byte)))
                    if width64 {
                        registers[decoded.reg] = extended
                    } else if width16 {
                        registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF))
                            | (extended & 0xFFFF)
                    } else {
                        registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: extended))
                    }
                } else if second == 0xB7 || second == 0xBF {
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    guard let word = readWordOperand(decoded.operand) else {
                        return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let extended = second == 0xB7
                        ? UInt64(word)
                        : UInt64(bitPattern: Int64(Int16(bitPattern: word)))
                    registers[decoded.reg] = width64
                        ? extended
                        : UInt64(UInt32(truncatingIfNeeded: extended))
                } else if second == 0xAF { // IMUL r16/r32/r64, r/m16/r/m32/r/m64
                    guard let modrm = fetchByte(), let decoded = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                    let width64 = rex & 0x08 != 0
                    let width16 = operandSizeOverride && !width64
                    let source: UInt64
                    if width16 {
                        guard let word = readWordOperand(decoded.operand) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        source = UInt64(word)
                    } else {
                        guard let value = readOperand(decoded.operand, width64: width64) else {
                            return memoryFaultExit(address: operandAddress(decoded.operand), instructionRIP: instructionAddress)
                        }
                        source = value
                    }
                    let result = width16
                        ? X86_64ALU.multiply16(registers[decoded.reg], source, flags: flags)
                        : X86_64ALU.multiply(registers[decoded.reg], source,
                                             width64: width64, flags: flags)
                    flags = result.flags
                    if width64 {
                        registers[decoded.reg] = result.value
                    } else if width16 {
                        registers[decoded.reg] = (registers[decoded.reg] & ~UInt64(0xFFFF)) | (result.value & 0xFFFF)
                    } else {
                        registers[decoded.reg] = UInt64(UInt32(truncatingIfNeeded: result.value))
                    }
                } else if second == 0x1F {
                    guard let modrm = fetchByte() else { return instructionFetchFailure(at: instructionAddress) }
                    guard ((modrm >> 3) & 7) == 0 else {
                        rip = instructionAddress
                        return .unsupportedInstruction(address: instructionAddress)
                    }
                    guard let _ = decodeRM(modrm, rex: rex) else {
                        return instructionFetchFailure(at: instructionAddress)
                    }
                } else if second >= 0x80 && second <= 0x8F {
                    guard let raw = fetchUInt32() else { return instructionFetchFailure(at: instructionAddress) }
                    let takeBranch = X86_64ALU.condition(second & 0x0F, flags: flags)
                    if takeBranch { rip = addSigned(Int32(bitPattern: raw), to: rip) }
                } else {
                    rip = instructionAddress
                    return .unsupportedInstruction(address: instructionAddress)
                }
            default:
                rip = instructionAddress
                return .unsupportedInstruction(address: instructionAddress)
            }

            executed &+= instructionCost
            if instructionCompleted {
                instructionCount &+= 1
            } else {
                return .instructionLimit
            }
        }
        return .instructionLimit
    }



    private static func storeSignalFrameUInt16(_ value: UInt16, into data: inout Data, at offset: Int) {
        for index in 0..<2 {
            data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    private static func storeSignalFrameUInt32(_ value: UInt32, into data: inout Data, at offset: Int) {
        for index in 0..<4 {
            data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    private static func storeSignalFrameUInt64(_ value: UInt64, into data: inout Data, at offset: Int) {
        for index in 0..<8 {
            data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    private func deliverSynchronousSignal(number: UInt64, code: Int32, faultAddress: UInt64) -> Bool {
        let action = syscallDispatcher.signalActionSnapshot(for: number)
        let saOnStack: UInt64 = 0x0800_0000
        let saNodefer: UInt64 = 0x4000_0000
        let saResetHand: UInt64 = 0x8000_0000
        let saRestorer: UInt64 = 0x0400_0000

        // Linux x86-64 requires a userspace restorer trampoline for rt signal frames.
        guard action.handler > 1,
              action.flags & saRestorer != 0,
              action.restorer != 0,
              memory.readExecuteByte(offset: action.handler) != nil,
              memory.readExecuteByte(offset: action.restorer) != nil else {
            return false
        }

        let alternateStack = syscallDispatcher.alternateSignalStackSnapshot()
        let alternateEnd = alternateStack.base.addingReportingOverflow(alternateStack.size)
        let currentStackPointer = registers[4]
        let interruptedOnAlternateStack = alternateStack.activeDepth > 0 ||
            (alternateStack.flags & 2 == 0 &&
             !alternateEnd.overflow &&
             currentStackPointer >= alternateStack.base &&
             currentStackPointer < alternateEnd.partialValue)
        let savedStackFlags: UInt32 = interruptedOnAlternateStack ? 1 : alternateStack.flags
        let useAlternateStack = action.flags & saOnStack != 0 &&
            !interruptedOnAlternateStack &&
            alternateStack.flags & 2 == 0 &&
            alternateStack.size >= 2048 &&
            !alternateEnd.overflow

        let stackTop: UInt64
        if useAlternateStack {
            stackTop = alternateEnd.partialValue
        } else {
            let redZone = currentStackPointer.subtractingReportingOverflow(128)
            guard !redZone.overflow else { return false }
            stackTop = redZone.partialValue
        }

        let fpStateCandidate = stackTop.subtractingReportingOverflow(512)
        guard !fpStateCandidate.overflow else { return false }
        let fpStateAddress = fpStateCandidate.partialValue & ~UInt64(63)
        let frameCandidate = fpStateAddress.subtractingReportingOverflow(440)
        guard !frameCandidate.overflow, frameCandidate.partialValue >= 8 else { return false }
        // The x86-64 kernel aligns the signal frame so handler-entry RSP is 8 mod 16.
        let frameAddress = (frameCandidate.partialValue & ~UInt64(15)) - 8
        let frameEnd = frameAddress.addingReportingOverflow(440)
        let fpStateEnd = fpStateAddress.addingReportingOverflow(512)
        guard !frameEnd.overflow, !fpStateEnd.overflow,
              frameEnd.partialValue <= fpStateAddress,
              fpStateEnd.partialValue <= stackTop,
              memory.canWrite(offset: frameAddress, length: 440),
              memory.canWrite(offset: fpStateAddress, length: 512) else {
            return false
        }

        let previousMask = syscallDispatcher.signalMaskSnapshot()
        let ucontextAddress = frameAddress + 8
        let sigcontextOffset = 48
        let siginfoAddress = frameAddress + 312
        var frame = Data(repeating: 0, count: 440)
        Self.storeSignalFrameUInt64(action.restorer, into: &frame, at: 0)
        // UC_SIGCONTEXT_SS | UC_STRICT_RESTORE_SS; this interpreter exposes FXSAVE, not XSAVE.
        Self.storeSignalFrameUInt64(0x6, into: &frame, at: 8)
        Self.storeSignalFrameUInt64(0, into: &frame, at: 16)
        Self.storeSignalFrameUInt64(alternateStack.base, into: &frame, at: 24)
        Self.storeSignalFrameUInt32(savedStackFlags, into: &frame, at: 32)
        Self.storeSignalFrameUInt64(alternateStack.size, into: &frame, at: 40)

        let context = sigcontextOffset
        let generalRegisterOffsets: [(Int, Int)] = [
            (8, 0), (9, 8), (10, 16), (11, 24),
            (12, 32), (13, 40), (14, 48), (15, 56),
            (7, 64), (6, 72), (5, 80), (3, 88),
            (2, 96), (0, 104), (1, 112), (4, 120)
        ]
        for (registerIndex, offset) in generalRegisterOffsets {
            Self.storeSignalFrameUInt64(registers[registerIndex], into: &frame, at: context + offset)
        }
        Self.storeSignalFrameUInt64(rip, into: &frame, at: context + 128)
        Self.storeSignalFrameUInt64(flags, into: &frame, at: context + 136)
        Self.storeSignalFrameUInt16(0x33, into: &frame, at: context + 144)
        Self.storeSignalFrameUInt16(0, into: &frame, at: context + 146)
        Self.storeSignalFrameUInt16(0, into: &frame, at: context + 148)
        Self.storeSignalFrameUInt16(0x2B, into: &frame, at: context + 150)
        Self.storeSignalFrameUInt64(0, into: &frame, at: context + 152)
        Self.storeSignalFrameUInt64(number == 11 ? 14 : 0, into: &frame, at: context + 160)
        Self.storeSignalFrameUInt64(previousMask, into: &frame, at: context + 168)
        Self.storeSignalFrameUInt64(number == 11 ? faultAddress : 0, into: &frame, at: context + 176)
        Self.storeSignalFrameUInt64(fpStateAddress, into: &frame, at: context + 184)
        Self.storeSignalFrameUInt64(previousMask, into: &frame, at: 304)

        Self.storeSignalFrameUInt32(UInt32(number), into: &frame, at: 312)
        Self.storeSignalFrameUInt32(0, into: &frame, at: 316)
        Self.storeSignalFrameUInt32(UInt32(bitPattern: code), into: &frame, at: 320)
        Self.storeSignalFrameUInt64(faultAddress, into: &frame, at: 328)

        var fpState = Data(repeating: 0, count: 512)
        Self.storeSignalFrameUInt32(0x1F80, into: &fpState, at: 24)
        Self.storeSignalFrameUInt32(0x0000_FFBF, into: &fpState, at: 28)
        for index in 0..<16 {
            Self.storeSignalFrameUInt64(xmmRegisters[index].low, into: &fpState, at: 160 + index * 16)
            Self.storeSignalFrameUInt64(xmmRegisters[index].high, into: &fpState, at: 168 + index * 16)
        }

        guard memory.write(fpState, offset: fpStateAddress),
              memory.write(frame, offset: frameAddress) else {
            return false
        }

        var deliveredMask = previousMask | action.mask
        if action.flags & saNodefer == 0 {
            deliveredMask |= UInt64(1) << (number - 1)
        }
        syscallDispatcher.setSignalMask(deliveredMask)
        if interruptedOnAlternateStack || useAlternateStack {
            syscallDispatcher.beginAlternateSignalStackDelivery()
        }
        if action.flags & saResetHand != 0 {
            syscallDispatcher.resetSignalAction(number)
        }

        registers[4] = frameAddress
        registers[7] = number
        registers[6] = siginfoAddress
        registers[2] = ucontextAddress
        registers[0] = 0
        flags = (flags & ~((UInt64(1) << 8) | Self.rflagsDirectionMask | Self.rflagsResumeFlag)) |
            Self.rflagsFixedBit
        rip = action.handler
        instructionWindowLength = 0
        instructionWindowCursor = 0
        instructionFetchWindowLength = 0
        instructionFetchWindowGeneration = .max
        instructionFetchWindowWasFull = false
        instructionLengthExceeded = false
        return true
    }

    private func restoreSignalFrame() -> Bool {
        guard registers[4] >= 8 else { return false }
        let frameAddress = registers[4] - 8
        let ucontextAddress = frameAddress + 8
        let contextAddress = ucontextAddress + 40

        let registerOffsets = [104, 112, 96, 88, 120, 80, 72, 64, 0, 8, 16, 24, 32, 40, 48, 56]
        var restoredRegisters = [UInt64](repeating: 0, count: 16)
        for index in 0..<16 {
            guard let value = memory.readUInt64(offset: contextAddress + UInt64(registerOffsets[index])) else {
                return false
            }
            restoredRegisters[index] = value
        }
        guard let restoredRIP = memory.readUInt64(offset: contextAddress + 128),
              let restoredFlags = memory.readUInt64(offset: contextAddress + 136),
              let restoredMask = memory.readUInt64(offset: ucontextAddress + 296),
              let fpStateAddress = memory.readUInt64(offset: contextAddress + 184) else {
            return false
        }

        var restoredXMM = xmmRegisters
        if fpStateAddress != 0 {
            guard fpStateAddress & 63 == 0 else { return false }
            for index in 0..<16 {
                let laneAddress = fpStateAddress + UInt64(160 + index * 16)
                guard let low = memory.readUInt64(offset: laneAddress),
                      let high = memory.readUInt64(offset: laneAddress + 8) else {
                    return false
                }
                restoredXMM[index] = X86_64SIMD128(low: low, high: high)
            }
        }

        registers = restoredRegisters
        xmmRegisters = restoredXMM
        rip = restoredRIP
        flags = (restoredFlags & Self.rflagsUserMutableMask) | Self.rflagsFixedBit
        syscallDispatcher.setSignalMask(restoredMask)
        syscallDispatcher.endAlternateSignalStackDelivery()
        instructionWindowLength = 0
        instructionWindowCursor = 0
        instructionFetchWindowLength = 0
        instructionFetchWindowGeneration = .max
        instructionFetchWindowWasFull = false
        instructionLengthExceeded = false
        return true
    }

    private func dispatchArchPrctl(operation: UInt64, argument: UInt64) -> UInt64 {
        let maximumUserAddress: UInt64 = 0x0000_7FFF_FFFF_FFFF
        switch operation {
        case 0x1001: // ARCH_SET_GS
            guard argument <= maximumUserAddress else { return UInt64(bitPattern: Int64(-22)) }
            gsBase = argument
            return 0
        case 0x1002: // ARCH_SET_FS
            guard argument <= maximumUserAddress else { return UInt64(bitPattern: Int64(-22)) }
            fsBase = argument
            return 0
        case 0x1003: // ARCH_GET_FS
            return memory.writeUInt64(fsBase, offset: argument) ? 0 : UInt64(bitPattern: Int64(-14))
        case 0x1004: // ARCH_GET_GS
            return memory.writeUInt64(gsBase, offset: argument) ? 0 : UInt64(bitPattern: Int64(-14))
        default:
            return UInt64(bitPattern: Int64(-22))
        }
    }

    private enum Operand {
        case register(Int)
        case memory(UInt64)
    }

    private func decodeRM(_ modrm: UInt8, rex: UInt8, trailingImmediateBytes: UInt8 = 0, includeSegmentBase: Bool = true) -> (reg: Int, operand: Operand)? {
        let mode = modrm >> 6
        let reg = Int((modrm >> 3) & 7) | (rex & 0x04 != 0 ? 8 : 0)
        let rmField = modrm & 7
        if mode == 3 {
            return (reg, .register(Int(rmField) | (rex & 0x01 != 0 ? 8 : 0)))
        }

        var base: UInt64 = 0
        var index: UInt64 = 0
        var usesRIPRelative = false
        var displacementRequired = mode == 1 || mode == 2
        if rmField == 4 {
            guard let sib = fetchByte() else { return nil }
            let scale = UInt64(1) << ((sib >> 6) & 3)
            let indexField = (sib >> 3) & 7
            let baseField = sib & 7
            if indexField != 4 || rex & 0x02 != 0 {
                let indexRegister = Int(indexField) | (rex & 0x02 != 0 ? 8 : 0)
                index = registers[indexRegister] &* scale
            }
            if mode == 0 && baseField == 5 {
                displacementRequired = true
            } else {
                let baseRegister = Int(baseField) | (rex & 0x01 != 0 ? 8 : 0)
                base = registers[baseRegister]
            }
        } else if mode == 0 && rmField == 5 {
            usesRIPRelative = true
            displacementRequired = true
        } else {
            let baseRegister = Int(rmField) | (rex & 0x01 != 0 ? 8 : 0)
            base = registers[baseRegister]
        }

        var displacement: Int64 = 0
        if displacementRequired {
            if mode == 1 {
                guard let raw = fetchByte() else { return nil }
                displacement = Int64(Int8(bitPattern: raw))
            } else {
                guard let raw = fetchUInt32() else { return nil }
                displacement = Int64(Int32(bitPattern: raw))
            }
        }
        let addressBase = usesRIPRelative ? rip &+ UInt64(trailingImmediateBytes) : base
        let address = addressBase &+ index &+ UInt64(bitPattern: displacement)
        let segmentedAddress = address &+ (includeSegmentBase ? activeSegmentBase : 0)
        return (reg, .memory(segmentedAddress))
    }

    private func readOperand(_ operand: Operand, width64: Bool) -> UInt64? {
        switch operand {
        case .register(let index):
            return width64 ? registers[index] : UInt64(UInt32(truncatingIfNeeded: registers[index]))
        case .memory(let address):
            if width64 { return memory.readUInt64(offset: address) }
            return memory.readUInt32(offset: address).map { UInt64($0) }
        }
    }

    private func readByteRegister(_ encodedIndex: Int, rex: UInt8) -> UInt8 {
        if rex == 0 && (4...7).contains(encodedIndex) {
            return UInt8(truncatingIfNeeded: registers[encodedIndex - 4] >> 8)
        }
        return UInt8(truncatingIfNeeded: registers[encodedIndex])
    }

    private func writeByteRegister(_ value: UInt8, encodedIndex: Int, rex: UInt8) {
        if rex == 0 && (4...7).contains(encodedIndex) {
            let index = encodedIndex - 4
            registers[index] = (registers[index] & ~UInt64(0xFF00)) | (UInt64(value) << 8)
        } else {
            registers[encodedIndex] = (registers[encodedIndex] & ~UInt64(0xFF)) | UInt64(value)
        }
    }

    private func writeByteOperand(_ value: UInt8, to operand: Operand, modrm: UInt8, rex: UInt8) -> Bool {
        switch operand {
        case .memory(let address):
            return memory.writeByte(value, offset: address)
        case .register:
            let encoded = Int(modrm & 7) | (rex & 0x01 != 0 ? 8 : 0)
            writeByteRegister(value, encodedIndex: encoded, rex: rex)
            return true
        }
    }

    private func readByteOperand(_ operand: Operand, modrm: UInt8, rex: UInt8) -> UInt8? {
        switch operand {
        case .memory(let address):
            return memory.readByte(offset: address)
        case .register:
            let encoded = Int(modrm & 7) | (rex & 0x01 != 0 ? 8 : 0)
            return readByteRegister(encoded, rex: rex)
        }
    }

    private func readWordOperand(_ operand: Operand) -> UInt16? {
        switch operand {
        case .register(let index):
            return UInt16(truncatingIfNeeded: registers[index])
        case .memory(let address):
            return memory.readUInt16(offset: address)
        }
    }

    private func writeWordOperand(_ value: UInt16, to operand: Operand) -> Bool {
        switch operand {
        case .register(let index):
            registers[index] = (registers[index] & ~UInt64(0xFFFF)) | UInt64(value)
            return true
        case .memory(let address):
            let bytes = Data([
                UInt8(truncatingIfNeeded: value),
                UInt8(truncatingIfNeeded: value >> 8)
            ])
            return memory.write(bytes, offset: address)
        }
    }

    private func writeOperand(_ value: UInt64, to operand: Operand, width64: Bool) -> Bool {
        switch operand {
        case .register(let index):
            registers[index] = width64 ? value : UInt64(UInt32(truncatingIfNeeded: value))
            return true
        case .memory(let address):
            if width64 { return memory.writeUInt64(value, offset: address) }
            let word = UInt32(truncatingIfNeeded: value)
            return memory.writeUInt32(word, offset: address)
        }
    }

    private func readSizedOperand(_ operand: Operand, width: Int, rex: UInt8) -> UInt64? {
        switch width {
        case 1:
            switch operand {
            case .register(let index): return UInt64(readByteRegister(index, rex: rex))
            case .memory(let address): return memory.readByte(offset: address).map(UInt64.init)
            }
        case 2:
            return readWordOperand(operand).map(UInt64.init)
        case 4:
            return readOperand(operand, width64: false)
        default:
            return readOperand(operand, width64: true)
        }
    }

    private func writeSizedOperand(_ value: UInt64, to operand: Operand, width: Int,
                                   modrm: UInt8, rex: UInt8) -> Bool {
        switch width {
        case 1:
            return writeByteOperand(UInt8(truncatingIfNeeded: value), to: operand, modrm: modrm, rex: rex)
        case 2:
            return writeWordOperand(UInt16(truncatingIfNeeded: value), to: operand)
        case 4:
            return writeOperand(value, to: operand, width64: false)
        default:
            return writeOperand(value, to: operand, width64: true)
        }
    }

    private func readSizedRegister(_ index: Int, width: Int, rex: UInt8) -> UInt64 {
        switch width {
        case 1: return UInt64(readByteRegister(index, rex: rex))
        case 2: return UInt64(UInt16(truncatingIfNeeded: registers[index]))
        case 4: return UInt64(UInt32(truncatingIfNeeded: registers[index]))
        default: return registers[index]
        }
    }

    private func writeSizedRegister(_ value: UInt64, index: Int, width: Int, rex: UInt8) {
        switch width {
        case 1:
            writeByteRegister(UInt8(truncatingIfNeeded: value), encodedIndex: index, rex: rex)
        case 2:
            registers[index] = (registers[index] & ~UInt64(0xFFFF)) | UInt64(UInt16(truncatingIfNeeded: value))
        case 4:
            registers[index] = UInt64(UInt32(truncatingIfNeeded: value))
        default:
            registers[index] = value
        }
    }

    private func simdAlignmentFault(_ operand: Operand, required: Bool) -> Bool {
        guard required, case .memory(let address) = operand else { return false }
        return address & 0xF != 0
    }

    private func readSIMDOperand(_ operand: Operand) -> X86_64SIMD128? {
        switch operand {
        case .register(let index):
            guard xmmRegisters.indices.contains(index) else { return nil }
            return xmmRegisters[index]
        case .memory(let address):
            guard let data = memory.read(offset: address, length: 16), data.count == 16 else {
                return nil
            }
            return X86_64SIMD128(data: data)
        }
    }

    private func writeSIMDOperand(_ value: X86_64SIMD128, to operand: Operand) -> Bool {
        switch operand {
        case .register(let index):
            guard xmmRegisters.indices.contains(index) else { return false }
            xmmRegisters[index] = value
            return true
        case .memory(let address):
            return memory.writeUInt64Pair(value.low, value.high, offset: address)
        }
    }

    private func moveScalarSIMD(_ operand: Operand, register: Int,
                                 width64: Bool, loadToRegister: Bool) -> Bool {
        guard xmmRegisters.indices.contains(register) else { return false }
        let mask = width64 ? UInt64.max : UInt64(UInt32.max)
        if loadToRegister {
            switch operand {
            case .register(let sourceIndex):
                guard xmmRegisters.indices.contains(sourceIndex) else { return false }
                let destination = xmmRegisters[register]
                let source = xmmRegisters[sourceIndex]
                xmmRegisters[register] = X86_64SIMD128(
                    low: (destination.low & ~mask) | (source.low & mask),
                    high: destination.high
                )
                return true
            case .memory(let address):
                let value: UInt64?
                if width64 {
                    value = memory.readUInt64(offset: address)
                } else {
                    value = memory.readUInt32(offset: address).map(UInt64.init)
                }
                guard let value else { return false }
                xmmRegisters[register] = X86_64SIMD128(low: value, high: 0)
                return true
            }
        }
        let source = xmmRegisters[register]
        switch operand {
        case .register(let destinationIndex):
            guard xmmRegisters.indices.contains(destinationIndex) else { return false }
            let destination = xmmRegisters[destinationIndex]
            xmmRegisters[destinationIndex] = X86_64SIMD128(
                low: (destination.low & ~mask) | (source.low & mask),
                high: destination.high
            )
            return true
        case .memory(let address):
            if width64 { return memory.writeUInt64(source.low, offset: address) }
            return memory.writeUInt32(UInt32(truncatingIfNeeded: source.low), offset: address)
        }
    }

    private func operandAddress(_ operand: Operand) -> UInt64 {
        if case .memory(let address) = operand { return address }
        return rip
    }

    /// Probe the architectural instruction window before reading a full AOT block.
    /// Only flag-neutral instructions implemented by the current translator are eligible.
    private func canStartAOTBlock() -> Bool {
        // The interpreter may fetch across executable pages, but an AOT block
        // is deliberately bounded to the page containing its entry RIP.
        let pageRemaining = 4096 - Int(rip & 0xFFF)
        if instructionWindowLength > 0, instructionWindow[0] == 0xF3 {
            guard instructionWindowLength >= 2, pageRemaining >= 2 else { return false }
            if instructionWindow[1] == 0x90 { return true } // PAUSE
            guard instructionWindowLength >= 4, pageRemaining >= 4 else { return false }
            return instructionWindow[1] == 0x0F
                && instructionWindow[2] == 0x1E
                && instructionWindow[3] == 0xFA // ENDBR64
        }
        var cursor = 0
        var operandSizeOverride = false
        if cursor < min(instructionWindowLength, pageRemaining), instructionWindow[cursor] == 0x66 {
            operandSizeOverride = true
            cursor += 1
        }
        var rex: UInt8 = 0
        while cursor < min(instructionWindowLength, pageRemaining),
              (0x40...0x4F).contains(instructionWindow[cursor]) {
            rex = instructionWindow[cursor]
            cursor += 1
            if cursor >= 15 { return false }
        }
        guard cursor < instructionWindowLength, cursor < pageRemaining else { return false }
        switch instructionWindow[cursor] {
        case 0x90...0x97:
            return true
        case 0x98, 0x99:
            return true
        case 0x86:
            guard cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return instructionWindow[cursor + 1] >> 6 == 0b11
        case 0x87:
            guard cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return canTranslateRegisterXCHGAtCurrentWindow(opcodeOffset: cursor)
        case 0xB0...0xB7:
            // MOV r8, imm8 is exactly opcode plus one immediate byte.
            let instructionEnd = cursor + 2
            return instructionEnd <= 15
                && instructionEnd <= instructionWindowLength
                && instructionEnd <= pageRemaining
        case 0xB8...0xBF:
            let immediateBytes = rex & 0x08 != 0 ? 8 : (operandSizeOverride ? 2 : 4)
            let instructionEnd = cursor + 1 + immediateBytes
            return instructionEnd <= 15
                && instructionEnd <= instructionWindowLength
                && instructionEnd <= pageRemaining
        case 0x88, 0x8A:
            guard cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return instructionWindow[cursor + 1] >> 6 == 0b11
        case 0x89, 0x8B:
            guard cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return instructionWindow[cursor + 1] >> 6 == 0b11
        case 0xC7:
            return canTranslateRegisterImmediateMOVAtCurrentWindow(opcodeOffset: cursor, rex: rex,
                                                                    operandSizeOverride: operandSizeOverride)
        case 0xC6:
            return canTranslateRegisterImmediateByteMOVAtCurrentWindow(opcodeOffset: cursor, rex: rex)
        case 0x8D:
            return !operandSizeOverride && canTranslateLEAAtCurrentWindow(opcodeOffset: cursor, rex: rex)
        case 0x63:
            // All register-only MOVSXD widths are flag-neutral; REX.W takes
            // precedence over 0x66 just as it does in the translator.
            guard cursor + 2 <= 15,
                  cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return canTranslateRegisterExtensionAtCurrentWindow(modRMOffset: cursor + 1)
        case 0xF6, 0xF7:
            guard cursor + 2 <= 15,
                  cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            return canTranslateRegisterNOTAtCurrentWindow(opcodeOffset: cursor, rex: rex)
        case 0x0F:
            guard cursor + 2 <= 15,
                  cursor + 2 <= instructionWindowLength,
                  cursor + 2 <= pageRemaining else { return false }
            let secondOpcode = instructionWindow[cursor + 1]
            if operandSizeOverride && rex & 0x08 == 0
                && secondOpcode != 0x1F && secondOpcode != 0xB6 && secondOpcode != 0xBE
                && !(0x40...0x4F).contains(secondOpcode) { return false }
            switch secondOpcode {
            case 0x1F:
                // Multi-byte NOP is flag-neutral and never evaluates its effective
                // address; validate the /0 extension before offering it to AOT.
                guard cursor + 3 <= 15,
                      cursor + 3 <= instructionWindowLength,
                      cursor + 3 <= pageRemaining else { return false }
                let modRM = instructionWindow[cursor + 2]
                return ((modRM >> 3) & 0x07) == 0 && (rex & 0x04) == 0
            case 0x40...0x4F:
                guard cursor + 3 <= 15,
                      cursor + 3 <= instructionWindowLength,
                      cursor + 3 <= pageRemaining else { return false }
                return instructionWindow[cursor + 2] >> 6 == 0b11
            case 0xC8...0xCF:
                return true
            case 0xB6, 0xB7, 0xBE, 0xBF:
                guard cursor + 3 <= 15,
                      cursor + 3 <= instructionWindowLength,
                      cursor + 3 <= pageRemaining else { return false }
                return canTranslateRegisterExtensionAtCurrentWindow(modRMOffset: cursor + 2)
            default:
                return false
            }
        default:
            return false
        }
    }

    /// F6/F7 /2 NOT is eligible only for a complete register destination.
    /// Memory forms, other group extensions and REX.R forms remain interpreter side exits.
    private func canTranslateRegisterNOTAtCurrentWindow(opcodeOffset: Int, rex: UInt8) -> Bool {
        let modRMOffset = opcodeOffset + 1
        let instructionEnd = opcodeOffset + 2
        let pageRemaining = 4096 - Int(rip & 0xFFF)
        guard instructionEnd <= 15,
              instructionEnd <= instructionWindowLength,
              instructionEnd <= pageRemaining,
              modRMOffset < instructionWindowLength else { return false }
        let modRM = instructionWindow[modRMOffset]
        return modRM >> 6 == 0b11
            && ((modRM >> 3) & 0x07) == 2
            && rex & 0x04 == 0
    }

    private func canTranslateRegisterExtensionAtCurrentWindow(modRMOffset: Int) -> Bool {
        guard modRMOffset < instructionWindowLength else { return false }
        return instructionWindow[modRMOffset] >> 6 == 0b11
    }

    private func canTranslateRegisterXCHGAtCurrentWindow(opcodeOffset: Int) -> Bool {
        let modRMOffset = opcodeOffset + 1
        guard modRMOffset < instructionWindowLength else { return false }
        return instructionWindow[modRMOffset] >> 6 == 0b11
    }

    /// C6 /0 is AOT-eligible only for a complete register-immediate byte form.
    /// Memory destinations, other group extensions and REX.R forms side-exit.
    private func canTranslateRegisterImmediateByteMOVAtCurrentWindow(opcodeOffset: Int, rex: UInt8) -> Bool {
        let modRMOffset = opcodeOffset + 1
        let instructionEnd = opcodeOffset + 3
        let pageRemaining = 4096 - Int(rip & 0xFFF)
        guard instructionEnd <= 15,
              instructionEnd <= instructionWindowLength,
              instructionEnd <= pageRemaining,
              modRMOffset < instructionWindowLength else { return false }
        let modRM = instructionWindow[modRMOffset]
        return modRM >> 6 == 0b11
            && ((modRM >> 3) & 0x07) == 0
            && rex & 0x04 == 0
    }

    /// C7 /0 is AOT-eligible only for a complete 16/32/64-bit register-immediate form.
    /// Memory destinations, other group extensions and REX.R forms side-exit.
    private func canTranslateRegisterImmediateMOVAtCurrentWindow(
        opcodeOffset: Int, rex: UInt8, operandSizeOverride: Bool
    ) -> Bool {
        let modRMOffset = opcodeOffset + 1
        let pageRemaining = 4096 - Int(rip & 0xFFF)
        let immediateBytes = rex & 0x08 != 0 ? 4 : (operandSizeOverride ? 2 : 4)
        let instructionEnd = opcodeOffset + 2 + immediateBytes
        guard instructionEnd <= 15,
              instructionEnd <= instructionWindowLength,
              instructionEnd <= pageRemaining,
              modRMOffset < instructionWindowLength else { return false }
        let modRM = instructionWindow[modRMOffset]
        return modRM >> 6 == 0b11
            && ((modRM >> 3) & 0x07) == 0
            && rex & 0x04 == 0
    }

    /// Keep unsupported LEA forms on the interpreter path so one rejected
    /// instruction does not disable later AOT blocks for the rest of the run.
    private func canTranslateLEAAtCurrentWindow(opcodeOffset: Int, rex: UInt8) -> Bool {
        let modRMOffset = opcodeOffset + 1
        let pageRemaining = 4096 - Int(rip & 0xFFF)
        guard modRMOffset < instructionWindowLength else { return false }
        let modRM = instructionWindow[modRMOffset]
        let mode = modRM >> 6
        guard mode != 0b11 else { return false }

        let rmField = modRM & 0x07
        let hasSIB = rmField == 0x04
        var hasBase = true
        var hasIndex = false

        if hasSIB {
            let sibOffset = modRMOffset + 1
            guard sibOffset < instructionWindowLength else { return false }
            let sib = instructionWindow[sibOffset]
            let indexField = (sib >> 3) & 0x07
            let baseField = sib & 0x07
            hasIndex = indexField != 0x04 || (rex & 0x02) != 0
            if mode == 0 && baseField == 0x05 {
                hasBase = false
            }
        } else if mode == 0 && rmField == 0x05 {
            // AOT execution passes the guest block RIP to the translator.
            hasBase = false
        }

        let displacementBytes = mode == 1 ? 1 : ((mode == 2 || (mode == 0 && !hasBase)) ? 4 : 0)
        let displacementOffset = modRMOffset + 1 + (hasSIB ? 1 : 0)
        let instructionEnd = displacementOffset + displacementBytes
        guard instructionEnd <= 15, instructionEnd <= instructionWindowLength,
              instructionEnd <= pageRemaining else { return false }

        if (hasBase || hasIndex) && displacementBytes > 0 {
            let displacement: Int64
            if displacementBytes == 1 {
                displacement = Int64(Int8(bitPattern: instructionWindow[displacementOffset]))
            } else {
                let raw = UInt32(instructionWindow[displacementOffset])
                    | (UInt32(instructionWindow[displacementOffset + 1]) << 8)
                    | (UInt32(instructionWindow[displacementOffset + 2]) << 16)
                    | (UInt32(instructionWindow[displacementOffset + 3]) << 24)
                displacement = Int64(Int32(bitPattern: raw))
            }
            guard (-4095...4095).contains(displacement) else { return false }
        }
        return true
    }

    private func prepareInstructionWindow(at address: UInt64, maximumLength: Int) {
        let generation = memory.mutationGeneration
        if instructionFetchWindowGeneration == generation,
           address >= instructionFetchWindowAddress {
            let delta = address - instructionFetchWindowAddress
            if delta < UInt64(instructionFetchWindowLength) {
                let offset = Int(delta)
                let available = instructionFetchWindowLength - offset
                if available >= Self.maximumX86InstructionLength || !instructionFetchWindowWasFull {
                    let count = min(instructionWindow.count, available)
                    if count > 0 {
                        for index in 0..<count {
                            instructionWindow[index] = instructionFetchWindow[offset + index]
                        }
                    }
                    instructionWindowLength = count
                    instructionWindowCursor = 0
                    return
                }
            }
        }

        // One executable-prefix read feeds both AOT translation and interpreter
        // fallback. The mutation generation invalidates it after guest writes.
        let fetchLimit = min(maximumLength, instructionFetchWindow.count)
        let fetched = memory.readPrefix(
            offset: address,
            maximumLength: fetchLimit,
            into: &instructionFetchWindow
        ) ?? 0
        instructionFetchWindowAddress = address
        instructionFetchWindowLength = fetched
        instructionFetchWindowGeneration = generation
        instructionFetchWindowWasFull = fetched == fetchLimit
        let count = min(instructionWindow.count, fetched)
        if count > 0 {
            for index in 0..<count {
                instructionWindow[index] = instructionFetchWindow[index]
            }
        }
        instructionWindowLength = count
        instructionWindowCursor = 0
    }

    /// Executes x86 DIV/IDIV. A false result represents #DE (zero divisor or
    /// quotient overflow); architectural flags are undefined and left unchanged.
    private func executeOneOperandDivision(_ source: UInt64, width: Int, signed: Bool) -> Bool {
        switch width {
        case 8:
            let dividend = UInt16(truncatingIfNeeded: registers[0])
            if signed {
                let divisor = Int8(bitPattern: UInt8(truncatingIfNeeded: source))
                guard divisor != 0 else { return false }
                let signedDividend = Int16(bitPattern: dividend)
                let quotient = Int32(signedDividend) / Int32(divisor)
                let remainder = Int32(signedDividend) % Int32(divisor)
                guard quotient >= Int32(Int8.min), quotient <= Int32(Int8.max) else { return false }
                let quotientByte = UInt8(bitPattern: Int8(quotient))
                let remainderByte = UInt8(bitPattern: Int8(remainder))
                registers[0] = (registers[0] & ~UInt64(0xFFFF))
                    | UInt64(quotientByte) | (UInt64(remainderByte) << 8)
            } else {
                let divisor = UInt8(truncatingIfNeeded: source)
                guard divisor != 0 else { return false }
                let quotient = dividend / UInt16(divisor)
                let remainder = dividend % UInt16(divisor)
                guard quotient <= UInt16(UInt8.max) else { return false }
                registers[0] = (registers[0] & ~UInt64(0xFFFF))
                    | UInt64(UInt8(quotient)) | (UInt64(UInt8(remainder)) << 8)
            }
        case 16:
            let dividendBits = (UInt32(UInt16(truncatingIfNeeded: registers[2])) << 16)
                | UInt32(UInt16(truncatingIfNeeded: registers[0]))
            if signed {
                let divisor = Int16(bitPattern: UInt16(truncatingIfNeeded: source))
                guard divisor != 0 else { return false }
                let dividend = Int32(bitPattern: dividendBits)
                let quotient = Int64(dividend) / Int64(divisor)
                let remainder = Int64(dividend) % Int64(divisor)
                guard quotient >= Int64(Int16.min), quotient <= Int64(Int16.max) else { return false }
                registers[0] = (registers[0] & ~UInt64(0xFFFF))
                    | UInt64(UInt16(bitPattern: Int16(quotient)))
                registers[2] = (registers[2] & ~UInt64(0xFFFF))
                    | UInt64(UInt16(bitPattern: Int16(remainder)))
            } else {
                let divisor = UInt16(truncatingIfNeeded: source)
                guard divisor != 0,
                      UInt16(truncatingIfNeeded: dividendBits >> 16) < divisor else { return false }
                let quotient = dividendBits / UInt32(divisor)
                let remainder = dividendBits % UInt32(divisor)
                guard quotient <= UInt32(UInt16.max) else { return false }
                registers[0] = (registers[0] & ~UInt64(0xFFFF)) | UInt64(UInt16(quotient))
                registers[2] = (registers[2] & ~UInt64(0xFFFF)) | UInt64(UInt16(remainder))
            }
        case 32:
            let dividendBits = (UInt64(UInt32(truncatingIfNeeded: registers[2])) << 32)
                | UInt64(UInt32(truncatingIfNeeded: registers[0]))
            if signed {
                let divisor = Int32(bitPattern: UInt32(truncatingIfNeeded: source))
                guard divisor != 0 else { return false }
                let dividend = Int64(bitPattern: dividendBits)
                guard !(dividend == Int64.min && divisor == -1) else { return false }
                let quotient = dividend / Int64(divisor)
                let remainder = dividend % Int64(divisor)
                guard quotient >= Int64(Int32.min), quotient <= Int64(Int32.max) else { return false }
                registers[0] = UInt64(UInt32(bitPattern: Int32(quotient)))
                registers[2] = UInt64(UInt32(bitPattern: Int32(remainder)))
            } else {
                let divisor = UInt32(truncatingIfNeeded: source)
                guard divisor != 0,
                      UInt32(truncatingIfNeeded: dividendBits >> 32) < divisor else { return false }
                let quotient = dividendBits / UInt64(divisor)
                let remainder = dividendBits % UInt64(divisor)
                guard quotient <= UInt64(UInt32.max) else { return false }
                registers[0] = UInt64(UInt32(quotient))
                registers[2] = UInt64(UInt32(remainder))
            }
        case 64:
            if signed {
                let divisor = Int64(bitPattern: source)
                guard divisor != 0 else { return false }
                let dividendNegative = registers[2] & (UInt64(1) << 63) != 0
                let divisorNegative = divisor < 0
                let magnitudeHigh: UInt64
                let magnitudeLow: UInt64
                if dividendNegative {
                    let (low, carry) = (~registers[0]).addingReportingOverflow(1)
                    magnitudeLow = low
                    magnitudeHigh = (~registers[2]) &+ (carry ? 1 : 0)
                } else {
                    magnitudeHigh = registers[2]
                    magnitudeLow = registers[0]
                }
                let divisorMagnitude = divisor.magnitude
                guard magnitudeHigh < divisorMagnitude else { return false }
                let result = divisorMagnitude.dividingFullWidth((high: magnitudeHigh, low: magnitudeLow))
                let quotientNegative = dividendNegative != divisorNegative
                let quotient: UInt64
                if quotientNegative {
                    guard result.quotient <= (UInt64(1) << 63) else { return false }
                    quotient = 0 &- result.quotient
                } else {
                    guard result.quotient <= UInt64(Int64.max) else { return false }
                    quotient = result.quotient
                }
                let remainder = dividendNegative ? (0 &- result.remainder) : result.remainder
                registers[0] = quotient
                registers[2] = remainder
            } else {
                guard source != 0, registers[2] < source else { return false }
                let result = source.dividingFullWidth((high: registers[2], low: registers[0]))
                registers[0] = result.quotient
                registers[2] = result.remainder
            }
        default:
            return false
        }
        return true
    }

    private func executeOneOperandMultiply(_ source: UInt64, width: Int, signed: Bool) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        let overflow: Bool
        switch width {
        case 8:
            if signed {
                let lhs = Int16(Int8(bitPattern: UInt8(truncatingIfNeeded: registers[0])))
                let rhs = Int16(Int8(bitPattern: UInt8(truncatingIfNeeded: source)))
                let product = lhs * rhs
                low = UInt64(UInt16(bitPattern: product))
                overflow = product < Int16(Int8.min) || product > Int16(Int8.max)
            } else {
                let product = UInt16(UInt8(truncatingIfNeeded: registers[0])) * UInt16(UInt8(truncatingIfNeeded: source))
                low = UInt64(product)
                overflow = product > UInt16(UInt8.max)
            }
            registers[0] = (registers[0] & ~UInt64(0xFFFF)) | low
        case 16:
            if signed {
                let lhs = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: registers[0])))
                let rhs = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: source)))
                let product = lhs * rhs
                let bits = UInt32(bitPattern: product)
                low = UInt64(bits & 0xFFFF)
                high = UInt64(bits >> 16)
                overflow = product < Int32(Int16.min) || product > Int32(Int16.max)
            } else {
                let product = UInt32(UInt16(truncatingIfNeeded: registers[0])) * UInt32(UInt16(truncatingIfNeeded: source))
                low = UInt64(product & 0xFFFF)
                high = UInt64(product >> 16)
                overflow = high != 0
            }
            registers[0] = (registers[0] & ~UInt64(0xFFFF)) | low
            registers[2] = (registers[2] & ~UInt64(0xFFFF)) | high
        case 32:
            if signed {
                let lhs = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: registers[0])))
                let rhs = Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: source)))
                let product = lhs * rhs
                let bits = UInt64(bitPattern: product)
                low = bits & 0xFFFF_FFFF
                high = bits >> 32
                overflow = product != Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: bits)))
            } else {
                let product = UInt64(UInt32(truncatingIfNeeded: registers[0])) * UInt64(UInt32(truncatingIfNeeded: source))
                low = product & 0xFFFF_FFFF
                high = product >> 32
                overflow = high != 0
            }
            registers[0] = low
            registers[2] = high
        case 64:
            if signed {
                let product = Int64(bitPattern: registers[0]).multipliedFullWidth(by: Int64(bitPattern: source))
                low = product.low
                high = UInt64(bitPattern: product.high)
                let expectedHigh: Int64 = low & (UInt64(1) << 63) == 0 ? 0 : -1
                overflow = product.high != expectedHigh
            } else {
                let product = registers[0].multipliedFullWidth(by: source)
                low = product.low
                high = product.high
                overflow = high != 0
            }
            registers[0] = low
            registers[2] = high
        default:
            return
        }
        let multiplyFlags = X86_64ALU.carry | X86_64ALU.overflow
        flags = (flags & ~multiplyFlags) | (overflow ? multiplyFlags : 0)
    }

    private func memoryFaultExit(address: UInt64, instructionRIP: UInt64) -> GuestCPUExit {
        rip = instructionRIP
        return .memoryFault(address: address)
    }

    private func instructionFetchFailure(at instructionAddress: UInt64) -> GuestCPUExit {
        guard instructionLengthExceeded else {
            return memoryFaultExit(address: rip, instructionRIP: instructionAddress)
        }
        rip = instructionAddress
        return .unsupportedInstruction(address: instructionAddress)
    }

    private func fetchByte() -> UInt8? {
        guard instructionWindowCursor < 15 else {
            instructionLengthExceeded = true
            return nil
        }
        if instructionWindowCursor < instructionWindowLength {
            let value = instructionWindow[instructionWindowCursor]
            instructionWindowCursor += 1
            rip &+= 1
            return value
        }
        guard let value = memory.readExecuteByte(offset: rip) else { return nil }
        instructionWindowCursor += 1
        rip &+= 1
        return value
    }

    private func fetchUInt16() -> UInt16? {
        guard instructionWindowCursor <= 13 else {
            instructionLengthExceeded = true
            return nil
        }
        if instructionWindowCursor <= instructionWindowLength,
           instructionWindowLength - instructionWindowCursor >= 2 {
            let offset = instructionWindowCursor
            let value = instructionWindow.withUnsafeBytes { raw in
                UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            }
            instructionWindowCursor += 2
            rip &+= 2
            return value
        }
        var value: UInt16 = 0
        for index in 0..<2 {
            guard let byte = fetchByte() else { return nil }
            value |= UInt16(byte) << (index * 8)
        }
        return value
    }

    private func readExecutableInteger(at address: UInt64, byteCount: Int) -> UInt64? {
        guard (1...8).contains(byteCount) else { return nil }
        var value: UInt64 = 0
        for index in 0..<byteCount {
            let (byteAddress, overflow) = address.addingReportingOverflow(UInt64(index))
            guard !overflow, let byte = memory.readExecuteByte(offset: byteAddress) else { return nil }
            value |= UInt64(byte) << (index * 8)
        }
        return value
    }

    private func fetchUInt32() -> UInt32? {
        guard instructionWindowCursor <= 11 else {
            instructionLengthExceeded = true
            return nil
        }
        if instructionWindowCursor <= instructionWindowLength,
           instructionWindowLength - instructionWindowCursor >= 4 {
            let offset = instructionWindowCursor
            let value = instructionWindow.withUnsafeBytes { raw in
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            instructionWindowCursor += 4
            rip &+= 4
            return value
        }
        var value: UInt32 = 0
        for index in 0..<4 {
            guard let byte = fetchByte() else { return nil }
            value |= UInt32(byte) << (index * 8)
        }
        return value
    }

    private func fetchUInt64() -> UInt64? {
        guard instructionWindowCursor <= 7 else {
            instructionLengthExceeded = true
            return nil
        }
        if instructionWindowCursor <= instructionWindowLength,
           instructionWindowLength - instructionWindowCursor >= 8 {
            let offset = instructionWindowCursor
            let value = instructionWindow.withUnsafeBytes { raw in
                UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
            }
            instructionWindowCursor += 8
            rip &+= 8
            return value
        }
        var value: UInt64 = 0
        for index in 0..<8 {
            guard let byte = fetchByte() else { return nil }
            value |= UInt64(byte) << (index * 8)
        }
        return value
    }

    private func executeStringInstruction(
        opcode: UInt8,
        repeatPrefix: Bool,
        repeatWhileEqual: Bool,
        operandSizeOverride: Bool,
        rex: UInt8,
        instructionAddress: UInt64,
        maximumIterations: UInt64
    ) -> (iterationsExecuted: UInt64, completed: Bool, exit: GuestCPUExit?) {
        let isMove = opcode == 0xA4 || opcode == 0xA5
        let isCompare = opcode == 0xA6 || opcode == 0xA7
        let isStore = opcode == 0xAA || opcode == 0xAB
        let isLoad = opcode == 0xAC || opcode == 0xAD
        let isScan = opcode == 0xAE || opcode == 0xAF
        let isByteOperation = opcode == 0xA4 || opcode == 0xA6
            || opcode == 0xAA || opcode == 0xAC || opcode == 0xAE
        let width: UInt64 = isByteOperation
            ? 1 : ((rex & 0x08) != 0 ? 8 : (operandSizeOverride ? 2 : 4))
        let remaining = repeatPrefix ? registers[1] : 1
        guard remaining > 0 else { return (0, true, nil) }

        // Large REP operations are resumable. A run-budget exit keeps RIP at
        // this instruction while RCX and the string pointers retain progress.
        let iterationLimit = min(remaining, min(maximumIterations, 65_536))
        let backwards = flags & Self.rflagsDirectionMask != 0
        var iterationsExecuted: UInt64 = 0
        var conditionTerminated = false

        while iterationsExecuted < iterationLimit {
            if iterationsExecuted & 0xFF == 0 && (shouldStopExecution() || shouldPauseExecution()) {
                rip = instructionAddress
                return (iterationsExecuted, false, .interrupted)
            }

            let destinationAddress = registers[7]
            var sourceValue: UInt64 = 0
            if isMove || isCompare || isLoad {
                let (sourceAddress, overflow) = registers[6].addingReportingOverflow(activeSegmentBase)
                guard !overflow else {
                    rip = instructionAddress
                    return (iterationsExecuted, false, .memoryFault(address: registers[6]))
                }
                guard let value = readStringElement(at: sourceAddress, width: width) else {
                    rip = instructionAddress
                    return (iterationsExecuted, false, .memoryFault(address: sourceAddress))
                }
                sourceValue = value
            }

            if isMove {
                guard writeStringElement(sourceValue, to: destinationAddress, width: width) else {
                    rip = instructionAddress
                    return (iterationsExecuted, false, .memoryFault(address: destinationAddress))
                }
            } else if isStore {
                guard writeStringElement(registers[0], to: destinationAddress, width: width) else {
                    rip = instructionAddress
                    return (iterationsExecuted, false, .memoryFault(address: destinationAddress))
                }
            } else if isLoad {
                switch width {
                case 1:
                    registers[0] = (registers[0] & ~UInt64(0xFF)) | sourceValue
                case 2:
                    registers[0] = (registers[0] & ~UInt64(0xFFFF)) | sourceValue
                case 4:
                    registers[0] = UInt64(UInt32(truncatingIfNeeded: sourceValue))
                default:
                    registers[0] = sourceValue
                }
            } else if isCompare || isScan {
                guard let destinationValue = readStringElement(at: destinationAddress, width: width) else {
                    rip = instructionAddress
                    return (iterationsExecuted, false, .memoryFault(address: destinationAddress))
                }
                let lhs: UInt64
                if isCompare {
                    lhs = sourceValue
                } else {
                    switch width {
                    case 1: lhs = registers[0] & 0xFF
                    case 2: lhs = registers[0] & 0xFFFF
                    case 4: lhs = registers[0] & 0xFFFF_FFFF
                    default: lhs = registers[0]
                    }
                }
                updateStringComparisonFlags(lhs: lhs, rhs: destinationValue, width: width)
            }

            if isMove || isCompare || isLoad {
                registers[6] = backwards ? registers[6] &- width : registers[6] &+ width
            }
            if isMove || isStore || isCompare || isScan {
                registers[7] = backwards ? registers[7] &- width : registers[7] &+ width
            }
            if repeatPrefix {
                registers[1] &-= 1
            }
            iterationsExecuted &+= 1

            if repeatPrefix && (isCompare || isScan) {
                let isEqual = flags & X86_64ALU.zero != 0
                let shouldContinue = repeatWhileEqual ? isEqual : !isEqual
                if !shouldContinue {
                    conditionTerminated = true
                    break
                }
            }
        }

        let completed = !repeatPrefix || registers[1] == 0 || conditionTerminated
        if !completed { rip = instructionAddress }
        return (iterationsExecuted, completed, nil)
    }

    private func updateStringComparisonFlags(lhs: UInt64, rhs: UInt64, width: UInt64) {
        switch width {
        case 1:
            flags = X86_64ALU.subtract8(UInt8(truncatingIfNeeded: lhs),
                                        UInt8(truncatingIfNeeded: rhs), flags: flags).flags
        case 2:
            flags = X86_64ALU.subtract16(UInt16(truncatingIfNeeded: lhs),
                                         UInt16(truncatingIfNeeded: rhs), flags: flags).flags
        case 4:
            flags = X86_64ALU.subtract(lhs, rhs, width64: false, flags: flags).flags
        default:
            flags = X86_64ALU.subtract(lhs, rhs, width64: true, flags: flags).flags
        }
    }

    private func readStringElement(at address: UInt64, width: UInt64) -> UInt64? {
        switch width {
        case 1: return memory.readByte(offset: address).map(UInt64.init)
        case 2: return memory.readUInt16(offset: address).map(UInt64.init)
        case 4: return memory.readUInt32(offset: address).map(UInt64.init)
        default: return memory.readUInt64(offset: address)
        }
    }

    private func writeStringElement(_ value: UInt64, to address: UInt64, width: UInt64) -> Bool {
        switch width {
        case 1:
            return memory.writeByte(UInt8(truncatingIfNeeded: value), offset: address)
        case 2:
            return memory.write(Data([
                UInt8(truncatingIfNeeded: value),
                UInt8(truncatingIfNeeded: value >> 8)
            ]), offset: address)
        case 4:
            return memory.writeUInt32(UInt32(truncatingIfNeeded: value), offset: address)
        default:
            return memory.writeUInt64(value, offset: address)
        }
    }

    private func readUInt64(at address: UInt64) -> UInt64? {
        memory.readUInt64(offset: address)
    }

    private func addSigned(_ displacement: Int8, to base: UInt64) -> UInt64 {
        displacement >= 0 ? base &+ UInt64(displacement) : base &- UInt64(-Int16(displacement))
    }

    private func addSigned(_ displacement: Int32, to base: UInt64) -> UInt64 {
        displacement >= 0 ? base &+ UInt64(displacement) : base &- UInt64(-Int64(displacement))
    }
}
