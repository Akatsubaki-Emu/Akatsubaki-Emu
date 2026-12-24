import Foundation

struct VMConfiguration {
    enum Architecture: String { case x86_64 }
}

protocol GuestCPUBackend {
    var architecture: VMConfiguration.Architecture { get }
    var instructionCount: UInt64 { get }
    func reset(entryPoint: UInt64) throws
    func setInitialStackPointer(_ pointer: UInt64) throws
    func configureLinuxProcess(programBreak: UInt64, stackBase: UInt64) throws
    func requestStop()
    func resume()
    func run(maxInstructions: UInt64) throws -> GuestCPUExit
}

enum GuestCPUExit: Equatable {
    case halted, instructionLimit, interrupted
    case exited(Int32)
    case memoryFault(address: UInt64)
    case unsupportedInstruction(address: UInt64)
    case divideError(address: UInt64)
    case backendUnavailable(String)
}

enum GuestEngineError: Error {
    case backendNotInstalled(VMConfiguration.Architecture)
    case invalidInstructionBudget
    case invalidState(String)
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
    private(set) var readExecuteByteCalls = 0
    private(set) var readUInt16Calls = 0
    private(set) var readPrefixCalls = 0
    private(set) var mutationGeneration: UInt64 = 0
    private var executableBytes: [Bool]
    private let pageSize: UInt64 = 4096
    private var permissionsEnabled = false
    private var pagePermissions: [UInt64: UInt8] = [:]

    init(size: UInt64) {
        self.size = size
        bytes = [UInt8](repeating: 0, count: Int(size))
        executableBytes = [Bool](repeating: true, count: Int(size))
    }

    private func markMutation() {
        mutationGeneration &+= 1
    }

    func hasMappedPages(offset: UInt64, length: UInt64) -> Bool {
        guard length > 0, offset <= size, length <= size - offset else { return false }
        guard permissionsEnabled else { return true }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        return (first...last).allSatisfy { pagePermissions[$0] != nil }
    }

    func mapTransaction(offset: UInt64, length: UInt64, permissions: UInt8,
                        replaceExisting: Bool) -> GuestMemoryTransactionResult {
        guard offset % pageSize == 0, length > 0,
              permissions & ~UInt8(0x7) == 0,
              offset <= size, length <= size - offset else { return .invalid }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        if !replaceExisting && (first...last).contains(where: { pagePermissions[$0] != nil }) {
            return .alreadyMapped
        }
        permissionsEnabled = true
        for page in first...last {
            pagePermissions[page] = permissions
            let start = page * pageSize
            let end = start + min(pageSize, size - start)
            if start < end {
                bytes.replaceSubrange(Int(start)..<Int(end),
                                      with: repeatElement(0, count: Int(end - start)))
            }
        }
        markMutation()
        return .success
    }

    func protect(offset: UInt64, length: UInt64, permissions: UInt8) -> Bool {
        guard permissionsEnabled, offset % pageSize == 0, length > 0,
              permissions & ~UInt8(0x7) == 0,
              offset <= size, length <= size - offset else { return false }
        let first = offset / pageSize
        let last = (offset + length - 1) / pageSize
        guard (first...last).allSatisfy({ pagePermissions[$0] != nil }) else { return false }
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
            let end = start + min(pageSize, size - start)
            if start < end {
                bytes.replaceSubrange(Int(start)..<Int(end),
                                      with: repeatElement(0, count: Int(end - start)))
            }
        }
        markMutation()
        return true
    }

    func resizeBreak(from oldBreak: UInt64, to newBreak: UInt64) -> GuestMemoryTransactionResult {
        guard oldBreak <= size, newBreak <= size else { return .invalid }
        let generationBefore = mutationGeneration
        let firstNewPage = oldBreak / pageSize + (oldBreak % pageSize == 0 ? 0 : 1)
        let lastNewPage = newBreak / pageSize + (newBreak % pageSize == 0 ? 0 : 1)
        if newBreak > oldBreak, lastNewPage > firstNewPage {
            let result = mapTransaction(offset: firstNewPage * pageSize,
                                        length: (lastNewPage - firstNewPage) * pageSize,
                                        permissions: 3, replaceExisting: false)
            if case .success = result {
            } else {
                return result
            }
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
        if newBreak > oldBreak {
            bytes.replaceSubrange(Int(oldBreak)..<Int(newBreak),
                                  with: repeatElement(0, count: Int(newBreak - oldBreak)))
        } else if newBreak < oldBreak {
            bytes.replaceSubrange(Int(newBreak)..<Int(oldBreak),
                                  with: repeatElement(0, count: Int(oldBreak - newBreak)))
        }
        if oldBreak != newBreak, mutationGeneration == generationBefore {
            markMutation()
        }
        return .success
    }

    func readByte(offset: UInt64) -> UInt8? {
        readByteCalls += 1
        guard offset < size, canRead(offset: offset, length: 1) else { return nil }
        return bytes[Int(offset)]
    }

    func readExecuteByte(offset: UInt64) -> UInt8? {
        readExecuteByteCalls += 1
        guard offset < size, canExecute(offset: offset, length: 1),
              executableBytes[Int(offset)] else { return nil }
        return bytes[Int(offset)]
    }

    func readUInt16(offset: UInt64) -> UInt16? {
        readUInt16Calls += 1
        guard offset <= size, size - offset >= 2,
              canRead(offset: offset, length: 2) else { return nil }
        let index = Int(offset)
        return UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
    }

    func writeUInt16(_ value: UInt16, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 2, canWrite(offset: offset, length: 2) else { return false }
        let index = Int(offset)
        bytes[index] = UInt8(truncatingIfNeeded: value)
        bytes[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
        markMutation()
        return true
    }

    func writeByte(_ value: UInt8, offset: UInt64) -> Bool {
        guard offset < size, canWrite(offset: offset, length: 1) else { return false }
        bytes[Int(offset)] = value
        markMutation()
        return true
    }

    func exchangeByte(_ value: UInt8, offset: UInt64) -> UInt8? {
        guard let previous = readByte(offset: offset), writeByte(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt16(_ value: UInt16, offset: UInt64) -> UInt16? {
        guard let previous = readUInt16(offset: offset), writeUInt16(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt32(_ value: UInt32, offset: UInt64) -> UInt32? {
        guard let previous = readUInt32(offset: offset), writeUInt32(value, offset: offset) else { return nil }
        return previous
    }

    func exchangeUInt64(_ value: UInt64, offset: UInt64) -> UInt64? {
        guard let previous = readUInt64(offset: offset), writeUInt64(value, offset: offset) else { return nil }
        return previous
    }

    func readPrefix(offset: UInt64, maximumLength: Int? = nil, into buffer: inout [UInt8]) -> Int? {
        readPrefixCalls += 1
        guard offset <= size else { return nil }
        let limit = min(buffer.count, max(0, maximumLength ?? buffer.count))
        let maximumCount = Int(min(UInt64(limit), size - offset))
        let start = Int(offset)
        var count = 0
        while count < maximumCount && executableBytes[start + count]
            && canExecute(offset: offset + UInt64(count), length: 1) {
            buffer[count] = bytes[start + count]
            count += 1
        }
        return count
    }

    func setExecutable(_ enabled: Bool, offset: UInt64, length: Int) -> Bool {
        guard length >= 0, offset <= size, UInt64(length) <= size - offset else { return false }
        let start = Int(offset)
        for index in 0..<length { executableBytes[start + index] = enabled }
        markMutation()
        return true
    }

    func readUInt32(offset: UInt64) -> UInt32? {
        guard offset <= size, size - offset >= 4,
              canRead(offset: offset, length: 4) else { return nil }
        let index = Int(offset)
        return UInt32(bytes[index])
            | UInt32(bytes[index + 1]) << 8
            | UInt32(bytes[index + 2]) << 16
            | UInt32(bytes[index + 3]) << 24
    }

    func readUInt64(offset: UInt64) -> UInt64? {
        guard offset <= size, size - offset >= 8,
              canRead(offset: offset, length: 8) else { return nil }
        let index = Int(offset)
        var value: UInt64 = 0
        for shift in 0..<8 {
            value |= UInt64(bytes[index + shift]) << (shift * 8)
        }
        return value
    }

    func writeUInt32(_ value: UInt32, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 4, canWrite(offset: offset, length: 4) else { return false }
        let index = Int(offset)
        for shift in 0..<4 {
            bytes[index + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8))
        }
        markMutation()
        return true
    }

    func zero(offset: UInt64, length: UInt64) -> Bool {
        guard offset <= size, length <= size - offset, length <= UInt64(Int.max),
              canWrite(offset: offset, length: Int(length)) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset + length), with: repeatElement(0, count: Int(length)))
        markMutation()
        return true
    }

    func writeUInt64Pair(_ first: UInt64, _ second: UInt64, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 16, canWrite(offset: offset, length: 16) else { return false }
        let start = Int(offset)
        for index in 0..<8 {
            bytes[start + index] = UInt8(truncatingIfNeeded: first >> (index * 8))
            bytes[start + 8 + index] = UInt8(truncatingIfNeeded: second >> (index * 8))
        }
        markMutation()
        return true
    }

    func writeUInt64(_ value: UInt64, offset: UInt64) -> Bool {
        guard offset <= size, size - offset >= 8, canWrite(offset: offset, length: 8) else { return false }
        let index = Int(offset)
        for shift in 0..<8 {
            bytes[index + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8))
        }
        markMutation()
        return true
    }

    func read(offset: UInt64, length: Int) -> Data? {
        guard length >= 0, offset <= size, UInt64(length) <= size - offset,
              canRead(offset: offset, length: length) else { return nil }
        return Data(bytes[Int(offset)..<Int(offset) + length])
    }

    func read(offset: UInt64, length: Int, into data: inout Data,
              destinationOffset: Int) -> Bool {
        guard length >= 0, destinationOffset >= 0,
              destinationOffset <= data.count,
              length <= data.count - destinationOffset,
              offset <= size, UInt64(length) <= size - offset,
              canRead(offset: offset, length: length) else { return false }
        guard length > 0 else { return true }
        let sourceStart = Int(offset)
        data.replaceSubrange(
            destinationOffset..<(destinationOffset + length),
            with: bytes[sourceStart..<(sourceStart + length)]
        )
        return true
    }

    private func hasPermission(offset: UInt64, length: Int, required: UInt8) -> Bool {
        guard length >= 0, offset <= size,
              UInt64(length) <= size - offset else { return false }
        guard permissionsEnabled, length > 0 else { return true }
        let first = offset / pageSize
        let last = (offset + UInt64(length) - 1) / pageSize
        return (first...last).allSatisfy { page in
            guard let permissions = pagePermissions[page] else { return false }
            return permissions & required == required
        }
    }

    func canRead(offset: UInt64, length: Int) -> Bool {
        hasPermission(offset: offset, length: length, required: 0x1)
    }

    func canExecute(offset: UInt64, length: Int) -> Bool {
        hasPermission(offset: offset, length: length, required: 0x4)
    }

    func canWrite(offset: UInt64, length: Int) -> Bool {
        hasPermission(offset: offset, length: length, required: 0x2)
    }

    func write(_ data: Data, offset: UInt64) -> Bool {
        guard offset <= size, UInt64(data.count) <= size - offset,
              canWrite(offset: offset, length: data.count) else { return false }
        bytes.replaceSubrange(Int(offset)..<Int(offset) + data.count, with: data)
        markMutation()
        return true
    }
}

final class TestAOTExecutor: KenranButoAOTExecuting {
    let isAvailable: Bool
    private(set) var executeCalls = 0
    private(set) var refreshCalls = 0
    private(set) var invalidationCalls = 0
    private(set) var lastGuestCodeWindowLength = 0
    private(set) var lastInstructionBudget = 0

    init(isAvailable: Bool) { self.isAvailable = isAvailable }

    func refreshAvailability() -> Bool {
        refreshCalls += 1
        if !isAvailable { invalidateAll() }
        return isAvailable
    }

    func execute(guestCode: Data, registers: inout [UInt64], rip: UInt64,
                 rflags: UInt64, fsBase: UInt64, gsBase: UInt64,
                 memory: GuestMemory, maximumInstructions: Int) -> KenranButoAOTExecutionResult? {
        executeCalls += 1
        lastGuestCodeWindowLength = guestCode.count
        lastInstructionBudget = maximumInstructions
        return nil
    }

    func invalidateAll() { invalidationCalls += 1 }
}

final class MemoryFaultAOTExecutor: KenranButoAOTExecuting {
    let isAvailable = true
    let guestBytesConsumed: Int
    let instructionCount: Int
    let exitRIPDelta: UInt64
    private(set) var executeCalls = 0

    init(guestBytesConsumed: Int, instructionCount: Int, exitRIPDelta: UInt64) {
        self.guestBytesConsumed = guestBytesConsumed
        self.instructionCount = instructionCount
        self.exitRIPDelta = exitRIPDelta
    }

    func refreshAvailability() -> Bool { true }

    func execute(guestCode: Data, registers: inout [UInt64], rip: UInt64,
                 rflags: UInt64, fsBase: UInt64, gsBase: UInt64,
                 memory: GuestMemory, maximumInstructions: Int) -> KenranButoAOTExecutionResult? {
        executeCalls += 1
        return KenranButoAOTExecutionResult(
            guestBytesConsumed: guestBytesConsumed,
            instructionCount: instructionCount,
            exitReason: .memoryReadFault,
            exitRip: rip &+ exitRIPDelta,
            exitAddress: 0x4000
        )
    }

    func invalidateAll() {}
}

final class PartiallyExecutingInvalidAOTExecutor: KenranButoAOTExecuting {
    let isAvailable = true
    private(set) var executeCalls = 0

    func refreshAvailability() -> Bool { true }

    func execute(guestCode: Data, registers: inout [UInt64], rip: UInt64,
                 rflags: UInt64, fsBase: UInt64, gsBase: UInt64,
                 memory: GuestMemory, maximumInstructions: Int) -> KenranButoAOTExecutionResult? {
        executeCalls += 1
        // Model a native block that committed a guest-memory callback before
        // discovering an invalid post-invocation ABI/result state.
        precondition(memory.write(Data([0xA5]), offset: 128))
        return KenranButoAOTExecutionResult(
            guestBytesConsumed: 0,
            instructionCount: 0,
            exitReason: .invalidState,
            exitRip: rip,
            exitAddress: 0
        )
    }

    func invalidateAll() {}
}

final class EmulationLog {
    static let shared = EmulationLog()
    private(set) var messages: [String] = []
    func write(_ message: String) { messages.append(message) }
}

@main
struct InterpreterTests {
    static func main() throws {
        func runProgram(_ bytes: [UInt8]) throws -> (X86_64Interpreter, GuestCPUExit) {
            let memory = GuestMemory(size: 256)
            precondition(memory.write(Data(bytes), offset: 0))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 64)
            return (interpreter, exit)
        }
        // A JIT-unavailable device must stay on the interpreter without building
        // or copying the 4 KiB AOT window for each instruction.
        let noJITMemory = GuestMemory(size: 64)
        precondition(noJITMemory.write(Data([0xB8, 0x2A, 0, 0, 0, 0xF4]), offset: 0))
        let unavailableAOT = TestAOTExecutor(isAvailable: false)
        let noJITInterpreter = X86_64Interpreter(memory: noJITMemory, aotExecutor: unavailableAOT)
        try noJITInterpreter.reset(entryPoint: 0)
        let invalidationsBeforeRun = unavailableAOT.invalidationCalls
        let noJITExit = try noJITInterpreter.run(maxInstructions: 4)
        precondition(noJITExit == .halted)
        precondition(unavailableAOT.executeCalls == 0)
        precondition(unavailableAOT.refreshCalls == 1)
        precondition(unavailableAOT.invalidationCalls == invalidationsBeforeRun + 1)
        precondition(noJITMemory.readPrefixCalls == 1)

        // Once an AOT invocation reports an invalid post-execution state,
        // do not retry the same guest instruction in the interpreter: guest
        // memory callbacks may already have committed side effects.
        let partialExecutionMemory = GuestMemory(size: 256)
        precondition(partialExecutionMemory.write(
            Data([0xB8, 0x2A, 0x00, 0x00, 0x00, 0xF4]), offset: 0
        ))
        let partialExecutionAOT = PartiallyExecutingInvalidAOTExecutor()
        let partialExecutionInterpreter = X86_64Interpreter(
            memory: partialExecutionMemory,
            aotExecutor: partialExecutionAOT
        )
        try partialExecutionInterpreter.reset(entryPoint: 0)
        let partialExecutionExit = try partialExecutionInterpreter.run(maxInstructions: 8)
        precondition(
            partialExecutionExit == .backendUnavailable("Kenran Butō AOT guest-state ABI validation failed."),
            "Invalid post-invocation AOT state must fail closed instead of falling back"
        )
        precondition(partialExecutionAOT.executeCalls == 1)
        precondition(partialExecutionMemory.readByte(offset: 128) == 0xA5,
                     "The simulated native side effect was not retained")
        precondition(partialExecutionInterpreter.registerValue(0) == 0,
                     "The interpreter re-executed a partially completed AOT instruction")
        precondition(partialExecutionInterpreter.instructionCount == 0,
                     "A rejected AOT result must not count as a completed guest instruction")


        // AOT memory faults must preserve the exact guest instruction that
        // faulted after any preceding translated instructions have completed.
        let aotMemoryFaultMemory = GuestMemory(size: 64)
        precondition(aotMemoryFaultMemory.write(Data([0x90, 0xF4]), offset: 0))
        let aotMemoryFaultExecutor = MemoryFaultAOTExecutor(
            guestBytesConsumed: 1, instructionCount: 1, exitRIPDelta: 1
        )
        let aotMemoryFaultInterpreter = X86_64Interpreter(
            memory: aotMemoryFaultMemory, aotExecutor: aotMemoryFaultExecutor
        )
        try aotMemoryFaultInterpreter.reset(entryPoint: 0)
        let aotMemoryFaultExit = try aotMemoryFaultInterpreter.run(maxInstructions: 4)
        precondition(aotMemoryFaultExit == .memoryFault(address: 0x4000))
        precondition(aotMemoryFaultInterpreter.instructionPointer == 1)
        precondition(aotMemoryFaultInterpreter.instructionCount == 1)
        precondition(aotMemoryFaultExecutor.executeCalls == 1)

        // A native executor that reports an exit RIP inconsistent with its
        // consumed-byte count must fail closed instead of exposing a bad RIP.
        let invalidAOTMemoryFaultMemory = GuestMemory(size: 64)
        precondition(invalidAOTMemoryFaultMemory.write(Data([0x90, 0xF4]), offset: 0))
        let invalidAOTMemoryFaultExecutor = MemoryFaultAOTExecutor(
            guestBytesConsumed: 1, instructionCount: 1, exitRIPDelta: 2
        )
        let invalidAOTMemoryFaultInterpreter = X86_64Interpreter(
            memory: invalidAOTMemoryFaultMemory, aotExecutor: invalidAOTMemoryFaultExecutor
        )
        try invalidAOTMemoryFaultInterpreter.reset(entryPoint: 0)
        let invalidAOTMemoryFaultExit = try invalidAOTMemoryFaultInterpreter.run(maxInstructions: 4)
        precondition(invalidAOTMemoryFaultExit == .backendUnavailable(
            "Kenran Butō AOT memory fault did not preserve exact guest RIP."
        ))
        precondition(invalidAOTMemoryFaultInterpreter.instructionPointer == 0)
        precondition(invalidAOTMemoryFaultExecutor.executeCalls == 1)

        // Unsupported starts are rejected before asking the AOT executor to compile.
        let unsupportedStartMemory = GuestMemory(size: 64)
        precondition(unsupportedStartMemory.write(Data([0xCC]), offset: 0))
        let readyAOT = TestAOTExecutor(isAvailable: true)
        let unsupportedStart = X86_64Interpreter(memory: unsupportedStartMemory, aotExecutor: readyAOT)
        try unsupportedStart.reset(entryPoint: 0)
        let unsupportedStartExit = try unsupportedStart.run(maxInstructions: 1)
        precondition(unsupportedStartExit == .unsupportedInstruction(address: 0))
        precondition(readyAOT.executeCalls == 0)
        precondition(readyAOT.refreshCalls == 1)
        precondition(unsupportedStartMemory.readPrefixCalls == 1)

        // Multi-byte NOP is supported by the translator, so valid encodings must
        // also be eligible when they begin an AOT block.
        let multiByteNopStartPrograms: [[UInt8]] = [
            [0x0F, 0x1F, 0xC0, 0xCC],
            [0x66, 0x0F, 0x1F, 0xC0, 0xCC],
            [0x0F, 0x1F, 0x44, 0x00, 0x00, 0xCC],
            [0x48, 0x0F, 0x1F, 0x44, 0x24, 0x08, 0xCC]
        ]
        for program in multiByteNopStartPrograms {
            let memory = GuestMemory(size: 64)
            precondition(memory.write(Data(program), offset: 0))
            let aot = TestAOTExecutor(isAvailable: true)
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aot)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 2)
            precondition(exit == .unsupportedInstruction(address: UInt64(program.count - 1)))
            precondition(aot.executeCalls == 1)
            precondition(aot.refreshCalls == 1)
            precondition(interpreter.instructionCount == 1)
        }

        // Non-/0 and REX.R multi-byte NOP forms stay on the interpreter path.
        for program: [UInt8] in [
            [0x0F, 0x1F, 0xC8, 0xCC],
            [0x44, 0x0F, 0x1F, 0xC0, 0xCC]
        ] {
            let memory = GuestMemory(size: 64)
            precondition(memory.write(Data(program), offset: 0))
            let aot = TestAOTExecutor(isAvailable: true)
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aot)
            try interpreter.reset(entryPoint: 0)
            _ = try interpreter.run(maxInstructions: 2)
            precondition(aot.executeCalls == 0)
        }

        // Byte-immediate MOV forms are eligible at AOT block entry, including
        // legacy high-byte registers and REX-selected low-byte registers.
        let byteImmediateStartPrograms: [([UInt8], Int, UInt64)] = [
            ([0xB0, 0x7F, 0xCC], 0, 0x7F),
            ([0xB4, 0x80, 0xCC], 0, 0x8000),
            ([0x40, 0xB4, 0x42, 0xCC], 4, 0x42),
            ([0x41, 0xB4, 0x42, 0xCC], 12, 0x42),
            ([0x44, 0xB4, 0x42, 0xCC], 4, 0x42),
            ([0xC6, 0xC0, 0x7F, 0xCC], 0, 0x7F),
            ([0xC6, 0xC4, 0x80, 0xCC], 0, 0x8000),
            ([0x40, 0xC6, 0xC4, 0x42, 0xCC], 4, 0x42),
            ([0x41, 0xC6, 0xC4, 0x42, 0xCC], 12, 0x42)
        ]
        for (program, register, expectedValue) in byteImmediateStartPrograms {
            let memory = GuestMemory(size: 64)
            precondition(memory.write(Data(program), offset: 0))
            let aot = TestAOTExecutor(isAvailable: true)
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aot)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 2)
            precondition(exit == .unsupportedInstruction(address: UInt64(program.count - 1)))
            precondition(aot.executeCalls == 1)
            precondition(aot.lastGuestCodeWindowLength == 30)
            precondition(interpreter.registerValue(register) == expectedValue)
            precondition(interpreter.instructionCount == 1)
        }

        // A byte-immediate instruction crossing a guest page must stay interpreted.
        let bytePageBoundaryMemory = GuestMemory(size: 8192)
        precondition(bytePageBoundaryMemory.write(Data([0xB0, 0x7F, 0xCC]), offset: 0xFFF))
        let bytePageBoundaryAOT = TestAOTExecutor(isAvailable: true)
        let bytePageBoundaryInterpreter = X86_64Interpreter(
            memory: bytePageBoundaryMemory,
            aotExecutor: bytePageBoundaryAOT
        )
        try bytePageBoundaryInterpreter.reset(entryPoint: 0xFFF)
        let bytePageBoundaryExit = try bytePageBoundaryInterpreter.run(maxInstructions: 2)
        precondition(bytePageBoundaryExit == .unsupportedInstruction(address: 0x1001))
        precondition(bytePageBoundaryAOT.executeCalls == 0)
        precondition(bytePageBoundaryInterpreter.registerValue(0) == 0x7F)
        precondition(bytePageBoundaryInterpreter.instructionCount == 1)

        // A truncated immediate must not be offered to the AOT executor.
        let byteTruncatedMemory = GuestMemory(size: 1)
        precondition(byteTruncatedMemory.write(Data([0xB0]), offset: 0))
        let byteTruncatedAOT = TestAOTExecutor(isAvailable: true)
        let byteTruncatedInterpreter = X86_64Interpreter(
            memory: byteTruncatedMemory,
            aotExecutor: byteTruncatedAOT
        )
        try byteTruncatedInterpreter.reset(entryPoint: 0)
        let byteTruncatedExit = try byteTruncatedInterpreter.run(maxInstructions: 1)
        precondition(byteTruncatedExit == .memoryFault(address: 1))
        precondition(byteTruncatedAOT.executeCalls == 0)
        
        // C6 /0 crossing a guest page must remain on the interpreter path.
        let c6PageBoundaryMemory = GuestMemory(size: 8192)
        precondition(c6PageBoundaryMemory.write(Data([0xC6, 0xC0, 0x7F, 0xCC]), offset: 0xFFE))
        let c6PageBoundaryAOT = TestAOTExecutor(isAvailable: true)
        let c6PageBoundaryInterpreter = X86_64Interpreter(
            memory: c6PageBoundaryMemory, aotExecutor: c6PageBoundaryAOT
        )
        try c6PageBoundaryInterpreter.reset(entryPoint: 0xFFE)
        let c6PageBoundaryExit = try c6PageBoundaryInterpreter.run(maxInstructions: 2)
        precondition(c6PageBoundaryExit == .unsupportedInstruction(address: 0x1001))
        precondition(c6PageBoundaryAOT.executeCalls == 0)
        precondition(c6PageBoundaryInterpreter.registerValue(0) == 0x7F)

        // REX.R is not a valid C6 group extension for AOT; the interpreter owns it.
        let c6REXRMemory = GuestMemory(size: 64)
        precondition(c6REXRMemory.write(Data([0x44, 0xC6, 0xC0, 0x7F, 0xCC]), offset: 0))
        let c6REXRAOT = TestAOTExecutor(isAvailable: true)
        let c6REXRInterpreter = X86_64Interpreter(memory: c6REXRMemory, aotExecutor: c6REXRAOT)
        try c6REXRInterpreter.reset(entryPoint: 0)
        let c6REXRExit = try c6REXRInterpreter.run(maxInstructions: 2)
        precondition(c6REXRExit == .unsupportedInstruction(address: 4))
        precondition(c6REXRAOT.executeCalls == 0)
        precondition(c6REXRInterpreter.registerValue(0) == 0x7F)

        // C6 memory destinations must remain on the interpreter path.
        let c6MemoryOperandMemory = GuestMemory(size: 64)
        precondition(c6MemoryOperandMemory.write(Data([0xC6, 0x00, 0x7F, 0xCC]), offset: 0))
        let c6MemoryOperandAOT = TestAOTExecutor(isAvailable: true)
        let c6MemoryOperandInterpreter = X86_64Interpreter(
            memory: c6MemoryOperandMemory, aotExecutor: c6MemoryOperandAOT
        )
        try c6MemoryOperandInterpreter.reset(entryPoint: 0)
        let c6MemoryOperandExit = try c6MemoryOperandInterpreter.run(maxInstructions: 2)
        precondition(c6MemoryOperandExit == .unsupportedInstruction(address: 3))
        precondition(c6MemoryOperandAOT.executeCalls == 0)
        precondition(c6MemoryOperandMemory.readByte(offset: 0) == 0x7F)

        // A truncated C6 immediate must not be offered to the AOT executor.
        let c6TruncatedMemory = GuestMemory(size: 2)
        precondition(c6TruncatedMemory.write(Data([0xC6, 0xC0]), offset: 0))
        let c6TruncatedAOT = TestAOTExecutor(isAvailable: true)
        let c6TruncatedInterpreter = X86_64Interpreter(
            memory: c6TruncatedMemory, aotExecutor: c6TruncatedAOT
        )
        try c6TruncatedInterpreter.reset(entryPoint: 0)
        let c6TruncatedExit = try c6TruncatedInterpreter.run(maxInstructions: 1)
        precondition(c6TruncatedExit == .memoryFault(address: 2))
        precondition(c6TruncatedAOT.executeCalls == 0)

        // REX.B accumulator XCHG must be offered to the AOT executor at block entry.
        let xchgStartMemory = GuestMemory(size: 64)
        precondition(xchgStartMemory.write(Data([0x49, 0x90, 0xCC]), offset: 0))
        let xchgStartAOT = TestAOTExecutor(isAvailable: true)
        let xchgStartInterpreter = X86_64Interpreter(memory: xchgStartMemory, aotExecutor: xchgStartAOT)
        try xchgStartInterpreter.reset(entryPoint: 0)
        let xchgStartExit = try xchgStartInterpreter.run(maxInstructions: 2)
        precondition(xchgStartExit == .unsupportedInstruction(address: 2))
        precondition(xchgStartAOT.executeCalls == 1)
        precondition(xchgStartAOT.refreshCalls == 1)
        precondition(xchgStartAOT.lastGuestCodeWindowLength == 30)
        precondition(xchgStartAOT.lastGuestCodeWindowLength <= xchgStartAOT.lastInstructionBudget * 15)

        // Verify AOT admission separately from interpreter-only extension instructions.
        let instructionEntryCases: [([UInt8], UInt64, Bool)] = [
            ([0x63, 0xC0, 0x0F, 0x0B], 2, false), // MOVSXD EAX, EAX
            ([0x66, 0x63, 0xC0, 0x0F, 0x0B], 3, false), // MOVSXD AX, AX
            ([0x48, 0x63, 0xC0, 0x0F, 0x0B], 3, false), // MOVSXD RAX, EAX
            ([0x48, 0x0F, 0xB6, 0xC0, 0x0F, 0x0B], 4, false), // MOVZX RAX, AL
            ([0x48, 0x0F, 0xB7, 0xC0, 0x0F, 0x0B], 4, false), // MOVZX RAX, AX
            ([0x48, 0x0F, 0xBE, 0xC0, 0x0F, 0x0B], 4, false), // MOVSX RAX, AL
            ([0x48, 0x0F, 0xBF, 0xC0, 0x0F, 0x0B], 4, false), // MOVSX RAX, AX
            ([0x0F, 0xC8, 0x0F, 0x0B], 2, true), // BSWAP EAX
            ([0x49, 0x0F, 0xC9, 0x0F, 0x0B], 3, true), // BSWAP R9
            ([0xF6, 0xD0, 0x0F, 0x0B], 2, true), // NOT AL
            ([0x66, 0xF7, 0xD0, 0x0F, 0x0B], 3, true), // NOT AX
            ([0x49, 0xF7, 0xD1, 0x0F, 0x0B], 3, true), // NOT R9
            ([0x0F, 0x45, 0xC1, 0x0F, 0x0B], 3, true) // CMOVNE EAX, ECX
        ]
        for (program, sideExitAddress, expectsAOT) in instructionEntryCases {
            let extensionMemory = GuestMemory(size: 64)
            precondition(extensionMemory.write(Data(program), offset: 0))
            let extensionAOT = TestAOTExecutor(isAvailable: true)
            let extensionInterpreter = X86_64Interpreter(memory: extensionMemory, aotExecutor: extensionAOT)
            try extensionInterpreter.reset(entryPoint: 0)
            let extensionExit = try extensionInterpreter.run(maxInstructions: 2)
            precondition(extensionExit == .unsupportedInstruction(address: sideExitAddress))
            precondition(extensionAOT.executeCalls == (expectsAOT ? 1 : 0))
            precondition(extensionAOT.refreshCalls == 1)
            if expectsAOT {
                precondition(extensionAOT.lastGuestCodeWindowLength == 30)
                precondition(extensionAOT.lastGuestCodeWindowLength <= extensionAOT.lastInstructionBudget * 15)
            } else {
                precondition(extensionAOT.lastGuestCodeWindowLength == 0)
            }
            precondition(extensionInterpreter.instructionCount == 1)
        }

        // F6/F7 /2 register forms must be admitted at block entry on every host,
        // even when the native ARM64 AOT executor is represented by this test double.
        let notStartPrograms: [([UInt8], Int, UInt64)] = [
            ([0xF6, 0xD0, 0xCC], 0, 0xFF),                 // NOT AL
            ([0xF6, 0xD4, 0xCC], 0, 0xFF00),               // NOT AH
            ([0x40, 0xF6, 0xD4, 0xCC], 4, 0xC7),           // NOT SPL; initial RSP is 0x38
            ([0x66, 0xF7, 0xD0, 0xCC], 0, 0xFFFF),         // NOT AX
            ([0xF7, 0xD0, 0xCC], 0, 0xFFFF_FFFF),          // NOT EAX
            ([0x49, 0xF7, 0xD1, 0xCC], 9, UInt64.max)      // NOT R9
        ]
        for (program, register, expectedValue) in notStartPrograms {
            let memory = GuestMemory(size: 64)
            precondition(memory.write(Data(program), offset: 0))
            let aot = TestAOTExecutor(isAvailable: true)
            let interpreter = X86_64Interpreter(memory: memory, aotExecutor: aot)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 2)
            precondition(exit == .unsupportedInstruction(address: UInt64(program.count - 1)))
            precondition(aot.executeCalls == 1)
            precondition(aot.refreshCalls == 1)
            precondition(aot.lastGuestCodeWindowLength == 30)
            precondition(interpreter.registerValue(register) == expectedValue)
            precondition(interpreter.instructionCount == 1)
        }

        // Memory-destination NOT stays on the interpreter path and is never offered to AOT.
        let notMemoryStartMemory = GuestMemory(size: 0x2000)
        precondition(notMemoryStartMemory.write(Data([0xF7, 0x10, 0xCC]), offset: 0x1000))
        let notMemoryStartAOT = TestAOTExecutor(isAvailable: true)
        let notMemoryStartInterpreter = X86_64Interpreter(
            memory: notMemoryStartMemory, aotExecutor: notMemoryStartAOT
        )
        try notMemoryStartInterpreter.reset(entryPoint: 0x1000)
        let notMemoryStartExit = try notMemoryStartInterpreter.run(maxInstructions: 2)
        precondition(notMemoryStartExit == .unsupportedInstruction(address: 0x1002))
        precondition(notMemoryStartAOT.executeCalls == 0)
        precondition(notMemoryStartMemory.readUInt32(offset: 0) == 0xFFFF_FFFF)

        // Unsupported translator forms must stay on the architectural interpreter.
        let interpreterOnlyStartPrograms: [([UInt8], UInt64)] = [
            ([0x63, 0x00, 0x0F, 0x0B], 2), // MOVSXD memory source
            ([0x66, 0x63, 0x00, 0x0F, 0x0B], 3), // 16-bit MOVSXD memory source
            ([0x48, 0x63, 0x00, 0x0F, 0x0B], 3), // 64-bit MOVSXD memory source
            ([0x0F, 0xB6, 0x00, 0x0F, 0x0B], 3) // MOVZX memory source
        ]
        for (program, sideExitAddress) in interpreterOnlyStartPrograms {
            let interpreterOnlyMemory = GuestMemory(size: 64)
            precondition(interpreterOnlyMemory.write(Data(program), offset: 0))
            let interpreterOnlyAOT = TestAOTExecutor(isAvailable: true)
            let interpreterOnly = X86_64Interpreter(memory: interpreterOnlyMemory, aotExecutor: interpreterOnlyAOT)
            try interpreterOnly.reset(entryPoint: 0)
            let interpreterOnlyExit = try interpreterOnly.run(maxInstructions: 2)
            precondition(interpreterOnlyExit == .unsupportedInstruction(address: sideExitAddress))
            precondition(interpreterOnlyAOT.executeCalls == 0)
            precondition(interpreterOnly.instructionCount == 1)
        }

        // A translated block must also stop its input window at a guest-page boundary.
        let pageBoundaryAOTMemory = GuestMemory(size: 8192)
        precondition(pageBoundaryAOTMemory.write(Data([0x49, 0x90, 0xCC]), offset: 0xFF0))
        let pageBoundaryAOT = TestAOTExecutor(isAvailable: true)
        let pageBoundaryInterpreter = X86_64Interpreter(
            memory: pageBoundaryAOTMemory,
            aotExecutor: pageBoundaryAOT
        )
        try pageBoundaryInterpreter.reset(entryPoint: 0xFF0)
        let pageBoundaryExit = try pageBoundaryInterpreter.run(maxInstructions: 2)
        precondition(pageBoundaryExit == .unsupportedInstruction(address: 0xFF2))
        precondition(pageBoundaryAOT.lastGuestCodeWindowLength == 16)
        precondition(pageBoundaryAOT.lastGuestCodeWindowLength <= pageBoundaryAOT.lastInstructionBudget * 15)

        // A rejected native block must not rebuild a 4 KiB page window at each later instruction.
        let decliningAOTMemory = GuestMemory(size: 64)
        let decliningProgram: [UInt8] = [
            0xB8, 0x2A, 0, 0, 0,
            0xBB, 0x07, 0, 0, 0,
            0x90,
            0xCC
        ]
        precondition(decliningAOTMemory.write(Data(decliningProgram), offset: 0))
        let decliningAOT = TestAOTExecutor(isAvailable: true)
        let decliningAOTInterpreter = X86_64Interpreter(
            memory: decliningAOTMemory,
            aotExecutor: decliningAOT
        )
        try decliningAOTInterpreter.reset(entryPoint: 0)
        let decliningAOTExit = try decliningAOTInterpreter.run(maxInstructions: 8)
        precondition(decliningAOTExit == .unsupportedInstruction(address: 11))
        precondition(decliningAOT.executeCalls == 1)
        precondition(
            decliningAOTMemory.readPrefixCalls == 1,
            "sequential guest instructions must reuse the cached executable prefix; reads=\(decliningAOTMemory.readPrefixCalls)"
        )
        precondition(decliningAOTInterpreter.registerValue(0) == 42)
        precondition(decliningAOTInterpreter.registerValue(3) == 7)
        precondition(decliningAOTInterpreter.instructionCount == 3)

        let memory = GuestMemory(size: 4096)
        let program: [UInt8] = [
            0x48, 0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xBF, 0x01, 0x00, 0x00, 0x00,
            0xBE, 0x80, 0x00, 0x00, 0x00,
            0xBA, 0x0C, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0xB8, 0x3C, 0x00, 0x00, 0x00,
            0x31, 0xFF,
            0x0F, 0x05
        ]
        precondition(memory.write(Data(program), offset: 0))
        precondition(memory.write(Data("hello world\n".utf8), offset: 0x80))
        let interpreter = X86_64Interpreter(memory: memory)
        try interpreter.reset(entryPoint: 0)
        let interpreterExit = try interpreter.run(maxInstructions: 32)
        precondition(interpreterExit == .exited(0))
        precondition(interpreter.instructionCount == 9)
        precondition(EmulationLog.shared.messages.contains("[guest stdout] hello world\n"))

        let budgetMemory = GuestMemory(size: 32)
        precondition(budgetMemory.write(Data([0x90, 0x90]), offset: 0))
        let budget = X86_64Interpreter(memory: budgetMemory)
        try budget.reset(entryPoint: 0)
        let budgetExit = try budget.run(maxInstructions: 1)
        precondition(budgetExit == .instructionLimit)
        budget.requestStop()
        let interruptedExit = try budget.run(maxInstructions: 1)
        precondition(interruptedExit == .interrupted)
        budget.resume()
        let resumedExit = try budget.run(maxInstructions: 1)
        precondition(resumedExit == .instructionLimit)
        precondition(budget.instructionCount == 2)

        let faultMemory = GuestMemory(size: 2)
        precondition(faultMemory.write(Data([0xB8, 0x01]), offset: 0))
        let fault = X86_64Interpreter(memory: faultMemory)
        try fault.reset(entryPoint: 0)
        let faultExit = try fault.run(maxInstructions: 1)
        precondition(faultExit == .memoryFault(address: 2))

        let stackPointerMemory = GuestMemory(size: 1024)
        let stackPointerInterpreter = X86_64Interpreter(memory: stackPointerMemory)
        try stackPointerInterpreter.reset(entryPoint: 0)
        try stackPointerInterpreter.setInitialStackPointer(0x100)
        precondition(stackPointerInterpreter.registerValue(4) == 0x100)

        let arithmeticMemory = GuestMemory(size: 128)
        let arithmeticProgram: [UInt8] = [
            0xB8, 0xFF, 0xFF, 0xFF, 0xFF,
            0x83, 0xC0, 0x01,
            0x74, 0x05,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(arithmeticMemory.write(Data(arithmeticProgram), offset: 0))
        let arithmetic = X86_64Interpreter(memory: arithmeticMemory)
        try arithmetic.reset(entryPoint: 0)
        let arithmeticExit = try arithmetic.run(maxInstructions: 16)
        precondition(arithmeticExit == .unsupportedInstruction(address: 20))
        precondition(arithmetic.registerValue(3) == 2)
        precondition(arithmetic.conditionFlags & X86_64ALU.zero != 0)
        precondition(arithmetic.conditionFlags & X86_64ALU.carry != 0)

        let signedMemory = GuestMemory(size: 128)
        let signedProgram: [UInt8] = [
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0x83, 0xF8, 0x02,
            0x7C, 0x05,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(signedMemory.write(Data(signedProgram), offset: 0))
        let signed = X86_64Interpreter(memory: signedMemory)
        try signed.reset(entryPoint: 0)
        let signedExit = try signed.run(maxInstructions: 16)
        precondition(signedExit == .unsupportedInstruction(address: 20))
        precondition(signed.registerValue(3) == 2)
        precondition(signed.conditionFlags & X86_64ALU.carry != 0)
        precondition(signed.conditionFlags & X86_64ALU.sign != 0)

        // CMOVB consumes its source when taken; SETNE writes the condition byte.
        let conditionalMemory = GuestMemory(size: 256)
        let conditionalProgram: [UInt8] = [
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0xBB, 0x09, 0x00, 0x00, 0x00,
            0x39, 0xD8,
            0x0F, 0x42, 0xC3,
            0x0F, 0x95, 0xC1,
            0x0F, 0x0B
        ]
        precondition(conditionalMemory.write(Data(conditionalProgram), offset: 0))
        let conditional = X86_64Interpreter(memory: conditionalMemory)
        try conditional.reset(entryPoint: 0)
        let conditionalExit = try conditional.run(maxInstructions: 16)
        precondition(conditionalExit == .unsupportedInstruction(address: 18))
        precondition(conditional.registerValue(0) == 9)
        precondition(conditional.registerValue(1) == 1)

        // A false CMOV leaves its destination untouched; SETE AH tests high-byte selection.
        let falseConditionMemory = GuestMemory(size: 256)
        let falseConditionProgram: [UInt8] = [
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0xBB, 0x09, 0x00, 0x00, 0x00,
            0x39, 0xC0,
            0x0F, 0x45, 0xC3,
            0x0F, 0x94, 0xC4,
            0x0F, 0x0B
        ]
        precondition(falseConditionMemory.write(Data(falseConditionProgram), offset: 0))
        let falseCondition = X86_64Interpreter(memory: falseConditionMemory)
        try falseCondition.reset(entryPoint: 0)
        let falseConditionExit = try falseCondition.run(maxInstructions: 16)
        precondition(falseConditionExit == .unsupportedInstruction(address: 18))
        precondition(falseCondition.registerValue(0) == 0x105)

        // In 64-bit mode, a false 32-bit CMOV still zero-extends its destination.
        let falseDwordMemory = GuestMemory(size: 256)
        let falseDwordProgram: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x48, 0xBB, 0x34, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x39, 0xC0,
            0x0F, 0x45, 0xC3,
            0x0F, 0x0B
        ]
        precondition(falseDwordMemory.write(Data(falseDwordProgram), offset: 0))
        let falseDword = X86_64Interpreter(memory: falseDwordMemory)
        try falseDword.reset(entryPoint: 0)
        let falseDwordExit = try falseDword.run(maxInstructions: 8)
        precondition(falseDwordExit == .unsupportedInstruction(address: 26))
        precondition(falseDword.registerValue(0) == 0x0000000055667788)

        // A 16-bit CMOV updates AX while preserving the upper 48 bits of RAX.
        let wordConditionalMemory = GuestMemory(size: 256)
        let wordConditionalProgram: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x48, 0xBB, 0x34, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x39, 0xC0,
            0x66, 0x0F, 0x44, 0xC3,
            0x0F, 0x0B
        ]
        precondition(wordConditionalMemory.write(Data(wordConditionalProgram), offset: 0))
        let wordConditional = X86_64Interpreter(memory: wordConditionalMemory)
        try wordConditional.reset(entryPoint: 0)
        let wordConditionalExit = try wordConditional.run(maxInstructions: 16)
        precondition(wordConditionalExit == .unsupportedInstruction(address: 26))
        precondition(wordConditional.registerValue(0) == 0x1122334455661234)

        // A false 16-bit CMOV still reads exactly a word from its memory source.
        let wordReadMemory = GuestMemory(size: 66)
        let wordReadProgram: [UInt8] = [
            0x48, 0xB8, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x39, 0xC0,
            0x66, 0x0F, 0x45, 0x00,
            0x0F, 0x0B
        ]
        precondition(wordReadMemory.write(Data(wordReadProgram), offset: 0))
        precondition(wordReadMemory.write(Data([0x34, 0x12]), offset: 64))
        let wordRead = X86_64Interpreter(memory: wordReadMemory)
        try wordRead.reset(entryPoint: 0)
        let wordReadExit = try wordRead.run(maxInstructions: 8)
        precondition(wordReadExit == .unsupportedInstruction(address: 16))
        precondition(wordRead.registerValue(0) == 64)

        // CMOVcc must read a memory source even when its predicate is false.
        let conditionalFaultMemory = GuestMemory(size: 128)
        let conditionalFaultProgram: [UInt8] = [
            0x48, 0xB8, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x39, 0xC0,
            0x0F, 0x45, 0x00,
            0x0F, 0x0B
        ]
        precondition(conditionalFaultMemory.write(Data(conditionalFaultProgram), offset: 0))
        let conditionalFault = X86_64Interpreter(memory: conditionalFaultMemory)
        try conditionalFault.reset(entryPoint: 0)
        let conditionalFaultExit = try conditionalFault.run(maxInstructions: 8)
        precondition(conditionalFaultExit == .memoryFault(address: 0x1000))

        // SETE to a memory destination writes exactly one byte.
        let setMemory = GuestMemory(size: 256)
        let setProgram: [UInt8] = [
            0x48, 0xB8, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x39, 0xC0,
            0x0F, 0x94, 0x00,
            0x0F, 0x0B
        ]
        precondition(setMemory.write(Data(setProgram), offset: 0))
        let setInterpreter = X86_64Interpreter(memory: setMemory)
        try setInterpreter.reset(entryPoint: 0)
        let setExit = try setInterpreter.run(maxInstructions: 8)
        precondition(setExit == .unsupportedInstruction(address: 15))
        precondition(setMemory.readByte(offset: 0x40) == 1)

        let xorMemory = GuestMemory(size: 32)
        precondition(xorMemory.write(Data([0x31, 0xC0, 0x0F, 0x0B]), offset: 0))
        let xor = X86_64Interpreter(memory: xorMemory)
        try xor.reset(entryPoint: 0)
        let xorExit = try xor.run(maxInstructions: 4)
        precondition(xorExit == .unsupportedInstruction(address: 2))
        precondition(xor.registerValue(0) == 0)
        precondition(xor.conditionFlags & X86_64ALU.zero != 0)
        precondition(xor.conditionFlags & X86_64ALU.carry == 0)

        let ripRelativeMemory = GuestMemory(size: 256)
        let ripRelativeProgram: [UInt8] = [
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0x89, 0x05, 0x75, 0x00, 0x00, 0x00,
            0x8B, 0x1D, 0x6F, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(ripRelativeMemory.write(Data(ripRelativeProgram), offset: 0))
        let ripRelative = X86_64Interpreter(memory: ripRelativeMemory)
        try ripRelative.reset(entryPoint: 0)
        let ripRelativeExit = try ripRelative.run(maxInstructions: 8)
        precondition(ripRelativeExit == .unsupportedInstruction(address: 17))
        precondition(ripRelative.registerValue(3) == 0x12345678)
        precondition(ripRelativeMemory.readUInt32(offset: 0x80) == 0x12345678)

        let sibMemory = GuestMemory(size: 4096)
        let sibProgram: [UInt8] = [
            0x48, 0xBC, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x48, 0x89, 0x44, 0x24, 0x08,
            0x48, 0x8B, 0x5C, 0x24, 0x08,
            0x0F, 0x0B
        ]
        precondition(sibMemory.write(Data(sibProgram), offset: 0))
        let sib = X86_64Interpreter(memory: sibMemory)
        try sib.reset(entryPoint: 0)
        let sibExit = try sib.run(maxInstructions: 8)
        precondition(sibExit == .unsupportedInstruction(address: 30))
        precondition(sib.registerValue(3) == 0x1122334455667788)
        precondition(sibMemory.readUInt64(offset: 0x108) == 0x1122334455667788)

        let leaMemory = GuestMemory(size: 256)
        precondition(leaMemory.write(Data([0x48, 0x8D, 0x1D, 0x79, 0x00, 0x00, 0x00, 0x0F, 0x0B]), offset: 0))
        let lea = X86_64Interpreter(memory: leaMemory)
        try lea.reset(entryPoint: 0)
        let leaExit = try lea.run(maxInstructions: 4)
        precondition(leaExit == .unsupportedInstruction(address: 7))
        precondition(lea.registerValue(3) == 128)

        let memoryArithmeticMemory = GuestMemory(size: 256)
        precondition(memoryArithmeticMemory.write(Data([0x02, 0x00, 0x00, 0x00]), offset: 0x80))
        let memoryArithmeticProgram: [UInt8] = [
            0xB8, 0x03, 0x00, 0x00, 0x00,
            0x01, 0x05, 0x75, 0x00, 0x00, 0x00,
            0x8B, 0x1D, 0x6F, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(memoryArithmeticMemory.write(Data(memoryArithmeticProgram), offset: 0))
        let memoryArithmetic = X86_64Interpreter(memory: memoryArithmeticMemory)
        try memoryArithmetic.reset(entryPoint: 0)
        let memoryArithmeticExit = try memoryArithmetic.run(maxInstructions: 8)
        precondition(memoryArithmeticExit == .unsupportedInstruction(address: 17))
        precondition(memoryArithmetic.registerValue(3) == 5)
        precondition(memoryArithmeticMemory.readUInt32(offset: 0x80) == 5)

        let lea32Memory = GuestMemory(size: 256)
        let lea32Program: [UInt8] = [
            0x48, 0xBC, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00,
            0x8D, 0x5C, 0x24, 0x08,
            0x0F, 0x0B
        ]
        precondition(lea32Memory.write(Data(lea32Program), offset: 0))
        let lea32 = X86_64Interpreter(memory: lea32Memory)
        try lea32.reset(entryPoint: 0)
        let lea32Exit = try lea32.run(maxInstructions: 4)
        precondition(lea32Exit == .unsupportedInstruction(address: 14))
        precondition(lea32.registerValue(3) == 0x108)

        let zeroShiftMemory = GuestMemory(size: 64)
        let zeroShiftProgram: [UInt8] = [
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0x83, 0xF8, 0x02,
            0xB9, 0x00, 0x00, 0x00, 0x00,
            0xD3, 0xE0,
            0x0F, 0x0B
        ]
        precondition(zeroShiftMemory.write(Data(zeroShiftProgram), offset: 0))
        let zeroShift = X86_64Interpreter(memory: zeroShiftMemory)
        try zeroShift.reset(entryPoint: 0)
        let zeroShiftExit = try zeroShift.run(maxInstructions: 6)
        precondition(zeroShiftExit == .unsupportedInstruction(address: 15))
        precondition(zeroShift.registerValue(0) == 1)
        precondition(zeroShift.conditionFlags & X86_64ALU.carry != 0)
        precondition(zeroShift.conditionFlags & X86_64ALU.sign != 0)

        let truncatedShortMemory = GuestMemory(size: 1)
        precondition(truncatedShortMemory.write(Data([0x74]), offset: 0))
        let truncatedShort = X86_64Interpreter(memory: truncatedShortMemory)
        try truncatedShort.reset(entryPoint: 0)
        let truncatedShortExit = try truncatedShort.run(maxInstructions: 1)
        precondition(truncatedShortExit == .memoryFault(address: 1))

        let truncatedNearMemory = GuestMemory(size: 3)
        precondition(truncatedNearMemory.write(Data([0x0F, 0x84, 0x01]), offset: 0))
        let truncatedNear = X86_64Interpreter(memory: truncatedNearMemory)
        try truncatedNear.reset(entryPoint: 0)
        let truncatedNearExit = try truncatedNear.run(maxInstructions: 1)
        // The available displacement byte at 0x2 is consumed; the first missing byte is 0x3.
        precondition(truncatedNearExit == .memoryFault(address: 3))

        let orMemory = GuestMemory(size: 32)
        precondition(orMemory.write(Data([0xB8, 0x01, 0x00, 0x00, 0x00, 0x83, 0xC8, 0x02, 0x0F, 0x0B]), offset: 0))
        let orInterpreter = X86_64Interpreter(memory: orMemory)
        try orInterpreter.reset(entryPoint: 0)
        let orExit = try orInterpreter.run(maxInstructions: 8)
        precondition(orExit == .unsupportedInstruction(address: 8))
        precondition(orInterpreter.registerValue(0) == 3)
        precondition(orInterpreter.conditionFlags & X86_64ALU.carry == 0)
        precondition(orInterpreter.conditionFlags & X86_64ALU.overflow == 0)

        let c7Memory = GuestMemory(size: 32)
        precondition(c7Memory.write(Data([0x48, 0xC7, 0xC0, 0x78, 0x56, 0x34, 0x12, 0x0F, 0x0B]), offset: 0))
        let c7 = X86_64Interpreter(memory: c7Memory)
        try c7.reset(entryPoint: 0)
        let c7Exit = try c7.run(maxInstructions: 4)
        precondition(c7Exit == .unsupportedInstruction(address: 7))
        precondition(c7.registerValue(0) == 0x12345678)

        let leaveMemory = GuestMemory(size: 512)
        let leaveProgram: [UInt8] = [
            0x48, 0xBC, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x55, 0x48, 0x89, 0xE5, 0x48, 0x83, 0xEC, 0x08, 0xC9, 0x0F, 0x0B
        ]
        precondition(leaveMemory.write(Data(leaveProgram), offset: 0))
        let leave = X86_64Interpreter(memory: leaveMemory)
        try leave.reset(entryPoint: 0)
        let leaveExit = try leave.run(maxInstructions: 8)
        precondition(leaveExit == .unsupportedInstruction(address: 19))
        precondition(leave.registerValue(4) == 0x200)
        precondition(leave.registerValue(5) == 0)

        let indirectMemory = GuestMemory(size: 4096)
        var indirectProgram: [UInt8] = [
            0x48, 0xB8, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xFF, 0xD0, 0x0F, 0x0B
        ]
        indirectProgram += [UInt8](repeating: 0x90, count: 0x20 - indirectProgram.count)
        indirectProgram += [0xBB, 0x42, 0x00, 0x00, 0x00, 0xC3]
        precondition(indirectMemory.write(Data(indirectProgram), offset: 0))
        let indirect = X86_64Interpreter(memory: indirectMemory)
        try indirect.reset(entryPoint: 0)
        let indirectExit = try indirect.run(maxInstructions: 16)
        precondition(indirectExit == .unsupportedInstruction(address: 12))
        precondition(indirect.registerValue(3) == 0x42)
        precondition(indirect.registerValue(4) == 4088)

        let retImmediateMemory = GuestMemory(size: 512)
        precondition(retImmediateMemory.write(Data([0xC2, 0x08, 0x00, 0x0F, 0x0B]), offset: 0))
        precondition(retImmediateMemory.writeUInt64(3, offset: 0x100))
        let retImmediate = X86_64Interpreter(memory: retImmediateMemory)
        try retImmediate.reset(entryPoint: 0)
        try retImmediate.setInitialStackPointer(0x100)
        let retImmediateExit = try retImmediate.run(maxInstructions: 4)
        precondition(retImmediateExit == .unsupportedInstruction(address: 3))
        precondition(retImmediate.registerValue(4) == 0x110)

        let truncatedRetMemory = GuestMemory(size: 1)
        precondition(truncatedRetMemory.write(Data([0xC2]), offset: 0))
        let truncatedRet = X86_64Interpreter(memory: truncatedRetMemory)
        try truncatedRet.reset(entryPoint: 0)
        let truncatedRetExit = try truncatedRet.run(maxInstructions: 1)
        precondition(truncatedRetExit == .memoryFault(address: 1))

        let indirectFaultMemory = GuestMemory(size: 64)
        precondition(indirectFaultMemory.write(Data([0xFF, 0x25, 0x00, 0x10, 0x00, 0x00]), offset: 0))
        let indirectFault = X86_64Interpreter(memory: indirectFaultMemory)
        try indirectFault.reset(entryPoint: 0)
        let indirectFaultExit = try indirectFault.run(maxInstructions: 1)
        precondition(indirectFaultExit == .memoryFault(address: 0x1006))

        let movsxdMemory = GuestMemory(size: 32)
        precondition(movsxdMemory.write(Data([0xB8, 0xFF, 0xFF, 0xFF, 0xFF,
                                               0x48, 0x63, 0xC0, 0x0F, 0x0B]), offset: 0))
        let movsxd = X86_64Interpreter(memory: movsxdMemory)
        try movsxd.reset(entryPoint: 0)
        let movsxdExit = try movsxd.run(maxInstructions: 4)
        precondition(movsxdExit == .unsupportedInstruction(address: 8))
        precondition(movsxd.registerValue(0) == UInt64.max)

        // MOVSXD with 66 is a 16-bit copy that must preserve the upper 48 bits.
        let movsxd16Memory = GuestMemory(size: 64)
        precondition(movsxd16Memory.write(Data([
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0xBB, 0xFF, 0xFF, 0xFF, 0xFF,
            0x66, 0x63, 0xC3, 0x0F, 0x0B
        ]), offset: 0))
        let movsxd16 = X86_64Interpreter(memory: movsxd16Memory)
        try movsxd16.reset(entryPoint: 0)
        let movsxd16Exit = try movsxd16.run(maxInstructions: 4)
        precondition(movsxd16Exit == .unsupportedInstruction(address: 18))
        precondition(movsxd16.registerValue(0) == 0x112233445566FFFF)
        precondition(movsxd16.conditionFlags == 0x02)

        // The default 32-bit form zero-extends the destination register.
        let movsxd32Memory = GuestMemory(size: 64)
        precondition(movsxd32Memory.write(Data([
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0xBB, 0xFF, 0xFF, 0xFF, 0xFF,
            0x63, 0xC3, 0x0F, 0x0B
        ]), offset: 0))
        let movsxd32 = X86_64Interpreter(memory: movsxd32Memory)
        try movsxd32.reset(entryPoint: 0)
        let movsxd32Exit = try movsxd32.run(maxInstructions: 4)
        precondition(movsxd32Exit == .unsupportedInstruction(address: 17))
        precondition(movsxd32.registerValue(0) == 0x00000000FFFFFFFF)
        precondition(movsxd32.conditionFlags == 0x02)

        let bswap32Memory = GuestMemory(size: 32)
        precondition(bswap32Memory.write(Data([
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x0F, 0xC8, 0x0F, 0x0B
        ]), offset: 0))
        let bswap32 = X86_64Interpreter(memory: bswap32Memory)
        try bswap32.reset(entryPoint: 0)
        let bswap32Exit = try bswap32.run(maxInstructions: 4)
        precondition(bswap32Exit == .unsupportedInstruction(address: 12))
        precondition(bswap32.registerValue(0) == 0x88776655) // BSWAP EAX reverses only low 32 bits, then zero-extends
        precondition(bswap32.conditionFlags == 0x02)

        let bswap64Memory = GuestMemory(size: 32)
        precondition(bswap64Memory.write(Data([
            0x49, 0xB9, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x49, 0x0F, 0xC9, 0x0F, 0x0B
        ]), offset: 0))
        let bswap64 = X86_64Interpreter(memory: bswap64Memory)
        try bswap64.reset(entryPoint: 0)
        let bswap64Exit = try bswap64.run(maxInstructions: 4)
        precondition(bswap64Exit == .unsupportedInstruction(address: 13))
        precondition(bswap64.registerValue(9) == 0x8877665544332211)
        precondition(bswap64.conditionFlags == 0x02)

        let imulMemory = GuestMemory(size: 64)
        precondition(imulMemory.write(Data([0x48, 0xC7, 0xC0, 0xFE, 0xFF, 0xFF, 0xFF,
                                            0xBB, 0x03, 0x00, 0x00, 0x00,
                                            0x48, 0x0F, 0xAF, 0xC3, 0x0F, 0x0B]), offset: 0))
        let imul = X86_64Interpreter(memory: imulMemory)
        try imul.reset(entryPoint: 0)
        let imulExit = try imul.run(maxInstructions: 8)
        precondition(imulExit == .unsupportedInstruction(address: 16))
        precondition(imul.registerValue(0) == UInt64.max - 5)
        precondition(imul.conditionFlags & X86_64ALU.carry == 0)
        precondition(imul.conditionFlags & X86_64ALU.overflow == 0)

        let imulOverflowMemory = GuestMemory(size: 32)
        precondition(imulOverflowMemory.write(Data([0xB8, 0xFF, 0xFF, 0xFF, 0x7F,
                                                    0x6B, 0xC0, 0x02, 0x0F, 0x0B]), offset: 0))
        let imulOverflow = X86_64Interpreter(memory: imulOverflowMemory)
        try imulOverflow.reset(entryPoint: 0)
        let imulOverflowExit = try imulOverflow.run(maxInstructions: 4)
        precondition(imulOverflowExit == .unsupportedInstruction(address: 8))
        precondition(imulOverflow.registerValue(0) == 0xFFFF_FFFE)
        precondition(imulOverflow.conditionFlags & X86_64ALU.carry != 0)
        precondition(imulOverflow.conditionFlags & X86_64ALU.overflow != 0)

        let imulImmediateMemory = GuestMemory(size: 32)
        precondition(imulImmediateMemory.write(Data([0xB8, 0x04, 0x00, 0x00, 0x00,
                                                     0x69, 0xC0, 0xFE, 0xFF, 0xFF, 0xFF,
                                                     0x0F, 0x0B]), offset: 0))
        let imulImmediate = X86_64Interpreter(memory: imulImmediateMemory)
        try imulImmediate.reset(entryPoint: 0)
        let imulImmediateExit = try imulImmediate.run(maxInstructions: 4)
        precondition(imulImmediateExit == .unsupportedInstruction(address: 11))
        precondition(imulImmediate.registerValue(0) == 0xFFFF_FFF8)

        // 16-bit IMUL r16,r/m16 preserves the upper EAX half and reports 16-bit overflow.
        let imul16RegisterMemory = GuestMemory(size: 64)
        precondition(imul16RegisterMemory.write(Data([0xB8, 0x00, 0x00, 0x02, 0x00,
                                                      0x66, 0xB8, 0xFF, 0x7F,
                                                      0x66, 0xBB, 0x02, 0x00,
                                                      0x66, 0x0F, 0xAF, 0xC3,
                                                      0x0F, 0x0B]), offset: 0))
        let imul16Register = X86_64Interpreter(memory: imul16RegisterMemory)
        try imul16Register.reset(entryPoint: 0)
        let imul16RegisterExit = try imul16Register.run(maxInstructions: 5)
        precondition(
            imul16RegisterExit == .unsupportedInstruction(address: 17),
            "16-bit IMUL exit=\(imul16RegisterExit), RIP=\(imul16Register.instructionPointer), RAX=\(imul16Register.registerValue(0) ?? 0), RFLAGS=\(imul16Register.conditionFlags)"
        )
        precondition(imul16Register.registerValue(0)! & 0xFFFF_FFFF == 0x0002_FFFE)
        precondition(imul16Register.conditionFlags & X86_64ALU.carry != 0)
        precondition(imul16Register.conditionFlags & X86_64ALU.overflow != 0)

        // 16-bit IMUL r16,r/m16,imm8 sign-extends imm8 and preserves upper EAX bits.
        let imul16Immediate8Memory = GuestMemory(size: 64)
        precondition(imul16Immediate8Memory.write(Data([0xB8, 0x00, 0x00, 0x03, 0x00,
                                                        0x66, 0xBB, 0x03, 0x00,
                                                        0x66, 0x6B, 0xC3, 0xFE,
                                                        0x0F, 0x0B]), offset: 0))
        let imul16Immediate8 = X86_64Interpreter(memory: imul16Immediate8Memory)
        try imul16Immediate8.reset(entryPoint: 0)
        let imul16Immediate8Exit = try imul16Immediate8.run(maxInstructions: 4)
        precondition(imul16Immediate8Exit == .unsupportedInstruction(address: 13))
        precondition(imul16Immediate8.registerValue(0)! & 0xFFFF_FFFF == 0x0003_FFFA)
        precondition(imul16Immediate8.conditionFlags & X86_64ALU.carry == 0)
        precondition(imul16Immediate8.conditionFlags & X86_64ALU.overflow == 0)

        // 16-bit IMUL r16,r/m16,imm16 consumes only the 16-bit immediate.
        let imul16Immediate16Memory = GuestMemory(size: 64)
        precondition(imul16Immediate16Memory.write(Data([0xB8, 0x00, 0x00, 0x04, 0x00,
                                                         0x66, 0xBB, 0x03, 0x00,
                                                         0x66, 0x69, 0xC3, 0xFE, 0xFF,
                                                         0x0F, 0x0B]), offset: 0))
        let imul16Immediate16 = X86_64Interpreter(memory: imul16Immediate16Memory)
        try imul16Immediate16.reset(entryPoint: 0)
        let imul16Immediate16Exit = try imul16Immediate16.run(maxInstructions: 4)
        precondition(imul16Immediate16Exit == .unsupportedInstruction(address: 14))
        precondition(imul16Immediate16.registerValue(0)! & 0xFFFF_FFFF == 0x0004_FFFA)
        precondition(imul16Immediate16.conditionFlags & X86_64ALU.carry == 0)
        precondition(imul16Immediate16.conditionFlags & X86_64ALU.overflow == 0)

        let inc16Memory = GuestMemory(size: 64)
        precondition(inc16Memory.write(Data([0xB8, 0xFF, 0xFF, 0x02, 0x00, 0x66, 0xFF, 0xC0, 0x0F, 0x0B]), offset: 0))
        let inc16 = X86_64Interpreter(memory: inc16Memory)
        try inc16.reset(entryPoint: 0)
        let inc16Exit = try inc16.run(maxInstructions: 3)
        precondition(inc16Exit == .unsupportedInstruction(address: 8))
        precondition(inc16.registerValue(0)! & 0xFFFF_FFFF == 0x0002_0000)
        precondition(inc16.conditionFlags & X86_64ALU.carry == 0)
        precondition(inc16.conditionFlags & X86_64ALU.zero != 0)

        let dec16Memory = GuestMemory(size: 64)
        precondition(dec16Memory.write(Data([0xB8, 0x00, 0x00, 0x02, 0x00, 0x66, 0xFF, 0xC8, 0x0F, 0x0B]), offset: 0))
        let dec16 = X86_64Interpreter(memory: dec16Memory)
        try dec16.reset(entryPoint: 0)
        let dec16Exit = try dec16.run(maxInstructions: 3)
        precondition(dec16Exit == .unsupportedInstruction(address: 8))
        precondition(dec16.registerValue(0)! & 0xFFFF_FFFF == 0x0002_FFFF)
        precondition(dec16.conditionFlags & X86_64ALU.carry == 0)
        precondition(dec16.conditionFlags & X86_64ALU.sign != 0)

        let shl16Memory = GuestMemory(size: 64)
        precondition(shl16Memory.write(Data([0xB8, 0x01, 0x80, 0x02, 0x00, 0x66, 0xC1, 0xE0, 0x01, 0x0F, 0x0B]), offset: 0))
        let shl16 = X86_64Interpreter(memory: shl16Memory)
        try shl16.reset(entryPoint: 0)
        let shl16Exit = try shl16.run(maxInstructions: 3)
        precondition(shl16Exit == .unsupportedInstruction(address: 9))
        precondition(shl16.registerValue(0)! & 0xFFFF_FFFF == 0x0002_0002)
        precondition(shl16.conditionFlags & X86_64ALU.carry != 0)
        precondition(shl16.conditionFlags & X86_64ALU.overflow != 0)

        let shr16Memory = GuestMemory(size: 64)
        precondition(shr16Memory.write(Data([0xB8, 0x01, 0x80, 0x02, 0x00, 0x66, 0xC1, 0xE8, 0x01, 0x0F, 0x0B]), offset: 0))
        let shr16 = X86_64Interpreter(memory: shr16Memory)
        try shr16.reset(entryPoint: 0)
        let shr16Exit = try shr16.run(maxInstructions: 3)
        precondition(shr16Exit == .unsupportedInstruction(address: 9))
        precondition(shr16.registerValue(0)! & 0xFFFF_FFFF == 0x0002_4000)
        precondition(shr16.conditionFlags & X86_64ALU.carry != 0)
        precondition(shr16.conditionFlags & X86_64ALU.overflow != 0)

        let sar16Memory = GuestMemory(size: 64)
        precondition(sar16Memory.write(Data([0xB8, 0xFE, 0xFF, 0x02, 0x00, 0x66, 0xC1, 0xF8, 0x01, 0x0F, 0x0B]), offset: 0))
        let sar16 = X86_64Interpreter(memory: sar16Memory)
        try sar16.reset(entryPoint: 0)
        let sar16Exit = try sar16.run(maxInstructions: 3)
        precondition(sar16Exit == .unsupportedInstruction(address: 9))
        precondition(sar16.registerValue(0)! & 0xFFFF_FFFF == 0x0002_FFFF)
        precondition(sar16.conditionFlags & X86_64ALU.carry == 0)
        precondition(sar16.conditionFlags & X86_64ALU.overflow == 0)

        let shl16OverwidthMemory = GuestMemory(size: 64)
        precondition(shl16OverwidthMemory.write(Data([0xB8, 0x01, 0x80, 0x03, 0x00, 0x66, 0xC1, 0xE0, 0x11, 0x0F, 0x0B]), offset: 0))
        let shl16Overwidth = X86_64Interpreter(memory: shl16OverwidthMemory)
        try shl16Overwidth.reset(entryPoint: 0)
        let shl16OverwidthExit = try shl16Overwidth.run(maxInstructions: 3)
        precondition(shl16OverwidthExit == .unsupportedInstruction(address: 9))
        precondition(shl16Overwidth.registerValue(0)! & 0xFFFF_FFFF == 0x0003_0000)

        let mul8Memory = GuestMemory(size: 32)
        precondition(mul8Memory.write(Data([0xB0, 0x10, 0xB3, 0x10, 0xF6, 0xE3, 0x0F, 0x0B]), offset: 0))
        let mul8 = X86_64Interpreter(memory: mul8Memory)
        try mul8.reset(entryPoint: 0)
        let mul8Exit = try mul8.run(maxInstructions: 4)
        precondition(mul8Exit == .unsupportedInstruction(address: 6))
        precondition(mul8.registerValue(0)! & 0xFFFF == 0x0100)
        precondition(mul8.conditionFlags & X86_64ALU.carry != 0 && mul8.conditionFlags & X86_64ALU.overflow != 0)

        // MUL r/m8 reads AL only; a nonzero AH must not enter the product.
        let mul8AccumulatorWidthMemory = GuestMemory(size: 32)
        precondition(mul8AccumulatorWidthMemory.write(Data([0x66, 0xB8, 0x03, 0x01, 0xB3, 0x02, 0xF6, 0xE3, 0x0F, 0x0B]), offset: 0))
        let mul8AccumulatorWidth = X86_64Interpreter(memory: mul8AccumulatorWidthMemory)
        try mul8AccumulatorWidth.reset(entryPoint: 0)
        let mul8AccumulatorWidthExit = try mul8AccumulatorWidth.run(maxInstructions: 4)
        precondition(mul8AccumulatorWidthExit == .unsupportedInstruction(address: 8))
        precondition(mul8AccumulatorWidth.registerValue(0)! & 0xFFFF == 0x0006)
        precondition(mul8AccumulatorWidth.conditionFlags & X86_64ALU.carry == 0 && mul8AccumulatorWidth.conditionFlags & X86_64ALU.overflow == 0)

        // Operand-size override is ignored for byte-width ALU, shift and group operations.
        let bytePrefixCoreMemory = GuestMemory(size: 64)
        precondition(bytePrefixCoreMemory.write(Data([
            0xB8, 0x80, 0x00, 0x02, 0x00,
            0xB3, 0x02,
            0x66, 0xC0, 0xE0, 0x01,
            0x66, 0x10, 0xD8,
            0x66, 0xF6, 0xE3,
            0x66, 0xFE, 0xC0,
            0x0F, 0x0B
        ]), offset: 0))
        let bytePrefixCore = X86_64Interpreter(memory: bytePrefixCoreMemory)
        try bytePrefixCore.reset(entryPoint: 0)
        let bytePrefixCoreExit = try bytePrefixCore.run(maxInstructions: 7)
        precondition(
            bytePrefixCoreExit == .unsupportedInstruction(address: 20),
            "byte-prefix sequence must reach UD2 after six supported instructions: \(bytePrefixCoreExit)"
        )
        precondition(bytePrefixCore.registerValue(0)! & 0xFFFF_FFFF == 0x0002_0007)
        precondition(bytePrefixCore.conditionFlags & X86_64ALU.carry == 0)
        precondition(bytePrefixCore.conditionFlags & X86_64ALU.overflow == 0)

        let bytePrefixImmediateAddMemory = GuestMemory(size: 64)
        precondition(bytePrefixImmediateAddMemory.write(Data([
            0xB8, 0xFF, 0x00, 0x02, 0x00,
            0x66, 0x80, 0xC0, 0x01,
            0x0F, 0x0B
        ]), offset: 0))
        let bytePrefixImmediateAdd = X86_64Interpreter(memory: bytePrefixImmediateAddMemory)
        try bytePrefixImmediateAdd.reset(entryPoint: 0)
        let bytePrefixImmediateAddExit = try bytePrefixImmediateAdd.run(maxInstructions: 3)
        precondition(bytePrefixImmediateAddExit == .unsupportedInstruction(address: 9))
        precondition(bytePrefixImmediateAdd.registerValue(0)! & 0xFFFF_FFFF == 0x0002_0000)
        precondition(bytePrefixImmediateAdd.conditionFlags & X86_64ALU.carry != 0)
        precondition(bytePrefixImmediateAdd.conditionFlags & X86_64ALU.zero != 0)

        let bytePrefixShiftCLMemory = GuestMemory(size: 64)
        precondition(bytePrefixShiftCLMemory.write(Data([
            0xB8, 0x80, 0x00, 0x02, 0x00,
            0xB1, 0x01,
            0x66, 0xD2, 0xE0,
            0x0F, 0x0B
        ]), offset: 0))
        let bytePrefixShiftCL = X86_64Interpreter(memory: bytePrefixShiftCLMemory)
        try bytePrefixShiftCL.reset(entryPoint: 0)
        let bytePrefixShiftCLExit = try bytePrefixShiftCL.run(maxInstructions: 4)
        precondition(bytePrefixShiftCLExit == .unsupportedInstruction(address: 10))
        precondition(bytePrefixShiftCL.registerValue(0)! & 0xFFFF_FFFF == 0x0002_0000)
        precondition(bytePrefixShiftCL.conditionFlags & X86_64ALU.carry != 0)
        precondition(bytePrefixShiftCL.conditionFlags & X86_64ALU.overflow != 0)

        // MUL r/m16 reads AX only; upper EAX bits must not enter DX:AX.
        let mul16AccumulatorWidthMemory = GuestMemory(size: 32)
        precondition(mul16AccumulatorWidthMemory.write(Data([0xB8, 0x03, 0x00, 0x01, 0x00, 0x66, 0xBB, 0x02, 0x00, 0x66, 0xF7, 0xE3, 0x0F, 0x0B]), offset: 0))
        let mul16AccumulatorWidth = X86_64Interpreter(memory: mul16AccumulatorWidthMemory)
        try mul16AccumulatorWidth.reset(entryPoint: 0)
        let mul16AccumulatorWidthExit = try mul16AccumulatorWidth.run(maxInstructions: 4)
        precondition(mul16AccumulatorWidthExit == .unsupportedInstruction(address: 12))
        precondition(mul16AccumulatorWidth.registerValue(0)! & 0xFFFF_FFFF == 0x0001_0006)
        precondition(mul16AccumulatorWidth.registerValue(2)! & 0xFFFF == 0)
        precondition(mul16AccumulatorWidth.conditionFlags & X86_64ALU.carry == 0 && mul16AccumulatorWidth.conditionFlags & X86_64ALU.overflow == 0)

        let imul8Memory = GuestMemory(size: 32)
        precondition(imul8Memory.write(Data([0xB0, 0x80, 0xB3, 0x02, 0xF6, 0xEB, 0x0F, 0x0B]), offset: 0))
        let imul8 = X86_64Interpreter(memory: imul8Memory)
        try imul8.reset(entryPoint: 0)
        let imul8Exit = try imul8.run(maxInstructions: 4)
        precondition(imul8Exit == .unsupportedInstruction(address: 6))
        precondition(imul8.registerValue(0)! & 0xFFFF == 0xFF00)
        precondition(imul8.conditionFlags & X86_64ALU.carry != 0 && imul8.conditionFlags & X86_64ALU.overflow != 0)

        let imul16Memory = GuestMemory(size: 32)
        precondition(imul16Memory.write(Data([0x66,0xB8,0xFF,0x7F,0x66,0xBB,0x02,0x00,0x66,0xF7,0xEB,0x0F,0x0B]), offset: 0))
        let imul16 = X86_64Interpreter(memory: imul16Memory)
        try imul16.reset(entryPoint: 0)
        let imul16Exit = try imul16.run(maxInstructions: 4)
        precondition(imul16Exit == .unsupportedInstruction(address: 11))
        precondition(imul16.registerValue(0)! & 0xFFFF == 0xFFFE && imul16.registerValue(2)! & 0xFFFF == 0)
        precondition(imul16.conditionFlags & X86_64ALU.carry != 0 && imul16.conditionFlags & X86_64ALU.overflow != 0)

        let mul32Memory = GuestMemory(size: 32)
        precondition(mul32Memory.write(Data([0xB8,0xFF,0xFF,0xFF,0xFF,0xBB,0x02,0,0,0,0xF7,0xE3,0x0F,0x0B]), offset: 0))
        let mul32 = X86_64Interpreter(memory: mul32Memory)
        try mul32.reset(entryPoint: 0)
        let mul32Exit = try mul32.run(maxInstructions: 4)
        precondition(mul32Exit == .unsupportedInstruction(address: 12))
        precondition(mul32.registerValue(0) == 0xFFFF_FFFE && mul32.registerValue(2) == 1)
        precondition(mul32.conditionFlags & X86_64ALU.carry != 0 && mul32.conditionFlags & X86_64ALU.overflow != 0)

        let imul64Memory = GuestMemory(size: 64)
        precondition(imul64Memory.write(Data([0x48,0xB8,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0x7F,
                                              0x48,0xBB,0x02,0,0,0,0,0,0,0,0x48,0xF7,0xEB,0x0F,0x0B]), offset: 0))
        let imul64 = X86_64Interpreter(memory: imul64Memory)
        try imul64.reset(entryPoint: 0)
        let imul64Exit = try imul64.run(maxInstructions: 4)
        precondition(imul64Exit == .unsupportedInstruction(address: 23))
        precondition(imul64.registerValue(0) == 0xFFFF_FFFF_FFFF_FFFE && imul64.registerValue(2) == 0)
        precondition(imul64.conditionFlags & X86_64ALU.carry != 0 && imul64.conditionFlags & X86_64ALU.overflow != 0)

        let mul64Memory = GuestMemory(size: 64)
        precondition(mul64Memory.write(Data([0x48,0xB8,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,
                                             0x48,0xBB,0x02,0,0,0,0,0,0,0,0x48,0xF7,0xE3,0x0F,0x0B]), offset: 0))
        let mul64 = X86_64Interpreter(memory: mul64Memory)
        try mul64.reset(entryPoint: 0)
        let mul64Exit = try mul64.run(maxInstructions: 4)
        precondition(mul64Exit == .unsupportedInstruction(address: 23))
        precondition(mul64.registerValue(0) == 0xFFFF_FFFF_FFFF_FFFE && mul64.registerValue(2) == 1)
        precondition(mul64.conditionFlags & X86_64ALU.carry != 0 && mul64.conditionFlags & X86_64ALU.overflow != 0)

        // DIV/IDIV use the implicit AX, DX:AX, EDX:EAX and RDX:RAX dividends.
        let (div8, div8Exit) = try runProgram([
            0x66, 0xB8, 0xFF, 0x00, 0xB3, 0x02, 0xF6, 0xF3, 0x0F, 0x0B
        ])
        precondition(div8Exit == .unsupportedInstruction(address: 8))
        precondition(div8.registerValue(0)! & 0xFFFF == 0x017F, "DIV r/m8 must return quotient in AL and remainder in AH")

        let (idiv8, idiv8Exit) = try runProgram([
            0x66, 0xB8, 0xF1, 0xFF, 0xB3, 0x02, 0xF6, 0xFB, 0x0F, 0x0B
        ])
        precondition(idiv8Exit == .unsupportedInstruction(address: 8))
        precondition(idiv8.registerValue(0)! & 0xFFFF == 0xFFF9, "IDIV r/m8 must truncate quotient and remainder toward zero")

        let (div16, div16Exit) = try runProgram([
            0x66, 0xB8, 0x10, 0x00, 0x66, 0xBA, 0x00, 0x00,
            0x66, 0xBB, 0x03, 0x00, 0x66, 0xF7, 0xF3, 0x0F, 0x0B
        ])
        precondition(div16Exit == .unsupportedInstruction(address: 15))
        precondition(div16.registerValue(0)! & 0xFFFF == 5 && div16.registerValue(2)! & 0xFFFF == 1)

        let (idiv16, idiv16Exit) = try runProgram([
            0x66, 0xB8, 0x9C, 0xFF, 0x66, 0xBA, 0xFF, 0xFF,
            0x66, 0xBB, 0x07, 0x00, 0x66, 0xF7, 0xFB, 0x0F, 0x0B
        ])
        precondition(idiv16Exit == .unsupportedInstruction(address: 15))
        precondition(idiv16.registerValue(0)! & 0xFFFF == 0xFFF2 && idiv16.registerValue(2)! & 0xFFFF == 0xFFFE)

        let (div32, div32Exit) = try runProgram([
            0xB8, 0x10, 0x00, 0x00, 0x00, 0xBA, 0x00, 0x00, 0x00, 0x00,
            0xBB, 0x03, 0x00, 0x00, 0x00, 0xF7, 0xF3, 0x0F, 0x0B
        ])
        precondition(div32Exit == .unsupportedInstruction(address: 17))
        precondition(div32.registerValue(0) == 5 && div32.registerValue(2) == 1)

        let (idiv32, idiv32Exit) = try runProgram([
            0xB8, 0x9C, 0xFF, 0xFF, 0xFF, 0xBA, 0xFF, 0xFF, 0xFF, 0xFF,
            0xBB, 0x07, 0x00, 0x00, 0x00, 0xF7, 0xFB, 0x0F, 0x0B
        ])
        precondition(idiv32Exit == .unsupportedInstruction(address: 17))
        precondition(idiv32.registerValue(0) == 0xFFFF_FFF2 && idiv32.registerValue(2) == 0xFFFF_FFFE)

        let (div64, div64Exit) = try runProgram([
            0x48, 0xB8, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBA, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBB, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xF7, 0xF3, 0x0F, 0x0B
        ])
        precondition(div64Exit == .unsupportedInstruction(address: 33))
        precondition(div64.registerValue(0) == 6_148_914_691_236_517_205 && div64.registerValue(2) == 2)

        let (idiv64, idiv64Exit) = try runProgram([
            0x48, 0xB8, 0xF1, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x48, 0xBA, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x48, 0xBB, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xF7, 0xFB, 0x0F, 0x0B
        ])
        precondition(idiv64Exit == .unsupportedInstruction(address: 33))
        precondition(idiv64.registerValue(0) == 0xFFFF_FFFF_FFFF_FFF9 && idiv64.registerValue(2) == UInt64.max)

        let (divideByZero, divideByZeroExit) = try runProgram([
            0x66, 0xB8, 0x10, 0x00, 0xB3, 0x00, 0xF6, 0xF3
        ])
        precondition(divideByZeroExit == .divideError(address: 6))
        precondition(divideByZero.registerValue(0)! & 0xFFFF == 0x0010,
                     "A divide-by-zero fault must not partially update AX")

        let (quotientOverflow, quotientOverflowExit) = try runProgram([
            0x66, 0xB8, 0x00, 0x01, 0xB3, 0x01, 0xF6, 0xF3
        ])
        precondition(quotientOverflowExit == .divideError(address: 6))
        precondition(quotientOverflow.registerValue(0)! & 0xFFFF == 0x0100,
                     "An overflowing quotient must not partially update AX")

        let (signed64Overflow, signed64OverflowExit) = try runProgram([
            0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
            0x48, 0xBA, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x48, 0xBB, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x48, 0xF7, 0xFB
        ])
        precondition(signed64OverflowExit == .divideError(address: 30))
        precondition(signed64Overflow.registerValue(0) == 0x8000_0000_0000_0000
                     && signed64Overflow.registerValue(2) == UInt64.max,
                     "IDIV quotient overflow must leave the dividend registers unchanged")

        // ADC/SBB consume the incoming CF and update all arithmetic flags.
        let (adc8, adc8Exit) = try runProgram([
            0xB0, 0xFF, 0xB3, 0x01, 0x00, 0xD8, 0xB0, 0x7F, 0xB3, 0x00,
            0x10, 0xD8, 0x0F, 0x0B
        ])
        precondition(adc8Exit == .unsupportedInstruction(address: 12))
        precondition(adc8.registerValue(0)! & 0xFF == 0x80)
        precondition(adc8.conditionFlags & X86_64ALU.overflow != 0)
        precondition(adc8.conditionFlags & X86_64ALU.carry == 0)

        let (sbb8, sbb8Exit) = try runProgram([
            0xB0, 0x00, 0xB3, 0x01, 0x28, 0xD8, 0xB0, 0x80, 0xB3, 0x7F,
            0x18, 0xD8, 0x0F, 0x0B
        ])
        precondition(sbb8Exit == .unsupportedInstruction(address: 12))
        precondition(sbb8.registerValue(0)! & 0xFF == 0x00)
        precondition(sbb8.conditionFlags & X86_64ALU.overflow != 0)
        precondition(sbb8.conditionFlags & X86_64ALU.carry == 0)

        let (adc16, adc16Exit) = try runProgram([
            0x66, 0xB8, 0xFF, 0xFF, 0x66, 0xBB, 0x01, 0x00,
            0x66, 0x01, 0xD8, 0x66, 0x11, 0xD8, 0x0F, 0x0B
        ])
        precondition(adc16Exit == .unsupportedInstruction(address: 14))
        precondition(adc16.registerValue(0)! & 0xFFFF == 2)

        let (sbb16, sbb16Exit) = try runProgram([
            0x66, 0xB8, 0x00, 0x00, 0x66, 0xBB, 0x01, 0x00,
            0x66, 0x29, 0xD8, 0x66, 0x19, 0xD8, 0x0F, 0x0B
        ])
        precondition(sbb16Exit == .unsupportedInstruction(address: 14))
        precondition(sbb16.registerValue(0)! & 0xFFFF == 0xFFFD)

        let (adc32, adc32Exit) = try runProgram([
            0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x01, 0xD8, 0x11, 0xD8, 0x0F, 0x0B
        ])
        precondition(adc32Exit == .unsupportedInstruction(address: 14))
        precondition(adc32.registerValue(0) == 2)

        let (sbb32, sbb32Exit) = try runProgram([
            0xB8, 0x00, 0x00, 0x00, 0x00, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x29, 0xD8, 0x19, 0xD8, 0x0F, 0x0B
        ])
        precondition(sbb32Exit == .unsupportedInstruction(address: 14))
        precondition(sbb32.registerValue(0) == 0xFFFF_FFFD)

        let (adc64, adc64Exit) = try runProgram([
            0x48, 0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0x48, 0xBB, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x01, 0xD8, 0x48, 0x11, 0xD8, 0x0F, 0x0B
        ])
        precondition(adc64Exit == .unsupportedInstruction(address: 26))
        precondition(adc64.registerValue(0) == 2)

        let (sbb64, sbb64Exit) = try runProgram([
            0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBB, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x29, 0xD8, 0x48, 0x19, 0xD8, 0x0F, 0x0B
        ])
        precondition(sbb64Exit == .unsupportedInstruction(address: 26))
        precondition(sbb64.registerValue(0) == 0xFFFF_FFFF_FFFF_FFFD)

        let (adcImmediate, adcImmediateExit) = try runProgram([
            0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x01, 0xD8, 0x83, 0xD0, 0x00, 0x0F, 0x0B
        ])
        precondition(adcImmediateExit == .unsupportedInstruction(address: 15))
        precondition(adcImmediate.registerValue(0) == 1)

        let (sbbImmediate, sbbImmediateExit) = try runProgram([
            0xB8, 0x00, 0x00, 0x00, 0x00, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x29, 0xD8, 0x83, 0xD8, 0x00, 0x0F, 0x0B
        ])
        precondition(sbbImmediateExit == .unsupportedInstruction(address: 15))
        precondition(sbbImmediate.registerValue(0) == 0xFFFF_FFFE)

        let movExtendMemory = GuestMemory(size: 128)
        let movExtendProgram: [UInt8] = [
            0x48, 0x0F, 0xB7, 0x05, 0x18, 0x00, 0x00, 0x00,
            0x0F, 0xBF, 0x0D, 0x11, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(movExtendMemory.write(Data(movExtendProgram), offset: 0))
        precondition(movExtendMemory.write(Data([0x34, 0xF2]), offset: 0x20))
        let movExtend = X86_64Interpreter(memory: movExtendMemory)
        try movExtend.reset(entryPoint: 0)
        let movExtendExit = try movExtend.run(maxInstructions: 4)
        precondition(movExtendExit == .unsupportedInstruction(address: 15))
        precondition(movExtend.registerValue(0) == 0xF234)
        precondition(movExtend.registerValue(1) == 0xFFFF_F234)

        let byteExtendMemory = GuestMemory(size: 128)
        let byteExtendProgram: [UInt8] = [
            0x0F, 0xB6, 0x05, 0x19, 0x00, 0x00, 0x00,
            0x0F, 0xBE, 0x0D, 0x12, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ]
        precondition(byteExtendMemory.write(Data(byteExtendProgram), offset: 0))
        precondition(byteExtendMemory.write(Data([0xF2]), offset: 0x20))
        let byteExtend = X86_64Interpreter(memory: byteExtendMemory)
        try byteExtend.reset(entryPoint: 0)
        let byteExtendExit = try byteExtend.run(maxInstructions: 4)
        precondition(byteExtendExit == .unsupportedInstruction(address: 14))
        precondition(byteExtend.registerValue(0) == 0xF2)
        precondition(byteExtend.registerValue(1) == 0xFFFF_FFF2)

        let highByteMemory = GuestMemory(size: 32)
        precondition(highByteMemory.write(Data([0xB8, 0x78, 0x56, 0x34, 0x12,
                                                0x0F, 0xB6, 0xC4,
                                                0x40, 0x0F, 0xB6, 0xC4,
                                                0x0F, 0x0B]), offset: 0))
        let highByte = X86_64Interpreter(memory: highByteMemory)
        try highByte.reset(entryPoint: 0)
        let highByteExit = try highByte.run(maxInstructions: 5)
        precondition(highByteExit == .unsupportedInstruction(address: 12))
        precondition(highByte.registerValue(0) == 24)

        let shiftLeftMemory = GuestMemory(size: 32)
        precondition(shiftLeftMemory.write(Data([0xB8, 0x00, 0x00, 0x00, 0x80,
                                                 0xC1, 0xE0, 0x01, 0x0F, 0x0B]), offset: 0))
        let shiftLeft = X86_64Interpreter(memory: shiftLeftMemory)
        try shiftLeft.reset(entryPoint: 0)
        let shiftLeftExit = try shiftLeft.run(maxInstructions: 4)
        precondition(shiftLeftExit == .unsupportedInstruction(address: 8))
        precondition(shiftLeft.registerValue(0) == 0)
        precondition(shiftLeft.conditionFlags & X86_64ALU.carry != 0)
        precondition(shiftLeft.conditionFlags & X86_64ALU.overflow != 0)

        let shiftRightMemory = GuestMemory(size: 32)
        precondition(shiftRightMemory.write(Data([0xB8, 0x00, 0x00, 0x00, 0x80,
                                                  0xC1, 0xE8, 0x01, 0x0F, 0x0B]), offset: 0))
        let shiftRight = X86_64Interpreter(memory: shiftRightMemory)
        try shiftRight.reset(entryPoint: 0)
        let shiftRightExit = try shiftRight.run(maxInstructions: 4)
        precondition(shiftRightExit == .unsupportedInstruction(address: 8))
        precondition(shiftRight.registerValue(0) == 0x4000_0000)
        precondition(shiftRight.conditionFlags & X86_64ALU.overflow != 0)

        let shiftArithmeticMemory = GuestMemory(size: 32)
        precondition(shiftArithmeticMemory.write(Data([0xB8, 0x00, 0x00, 0x00, 0x80,
                                                       0xC1, 0xF8, 0x01, 0x0F, 0x0B]), offset: 0))
        let shiftArithmetic = X86_64Interpreter(memory: shiftArithmeticMemory)
        try shiftArithmetic.reset(entryPoint: 0)
        let shiftArithmeticExit = try shiftArithmetic.run(maxInstructions: 4)
        precondition(shiftArithmeticExit == .unsupportedInstruction(address: 8))
        precondition(shiftArithmetic.registerValue(0) == 0xC000_0000)
        precondition(shiftArithmetic.conditionFlags & X86_64ALU.overflow == 0)

        let shiftCLMemory = GuestMemory(size: 32)
        precondition(shiftCLMemory.write(Data([0xB8, 0x01, 0x00, 0x00, 0x00,
                                               0xB9, 0x02, 0x00, 0x00, 0x00,
                                               0xD3, 0xE0, 0x0F, 0x0B]), offset: 0))
        let shiftCL = X86_64Interpreter(memory: shiftCLMemory)
        try shiftCL.reset(entryPoint: 0)
        let shiftCLExit = try shiftCL.run(maxInstructions: 5)
        precondition(shiftCLExit == .unsupportedInstruction(address: 12))
        precondition(shiftCL.registerValue(0) == 4)

        let (shl8Immediate, shl8ImmediateExit) = try runProgram([
            0xB8, 0x80, 0x00, 0x00, 0x00,
            0xD0, 0xE0,
            0x0F, 0x0B
        ])
        precondition(shl8ImmediateExit == .unsupportedInstruction(address: 7))
        precondition(shl8Immediate.registerValue(0) == 0)
        precondition(shl8Immediate.conditionFlags & X86_64ALU.carry != 0)
        precondition(shl8Immediate.conditionFlags & X86_64ALU.overflow != 0)
        precondition(shl8Immediate.conditionFlags & X86_64ALU.zero != 0)
        precondition(shl8Immediate.conditionFlags & X86_64ALU.parity != 0)

        let (shr8One, shr8OneExit) = try runProgram([
            0xB8, 0x81, 0x00, 0x00, 0x00,
            0xD0, 0xE8,
            0x0F, 0x0B
        ])
        precondition(shr8OneExit == .unsupportedInstruction(address: 7))
        precondition(shr8One.registerValue(0) == 0x40)
        precondition(shr8One.conditionFlags & X86_64ALU.carry != 0)
        precondition(shr8One.conditionFlags & X86_64ALU.overflow != 0)

        let (sar8CL, sar8CLExit) = try runProgram([
            0xB8, 0x80, 0x00, 0x00, 0x00,
            0xB9, 0x02, 0x00, 0x00, 0x00,
            0xD2, 0xF8,
            0x0F, 0x0B
        ])
        precondition(sar8CLExit == .unsupportedInstruction(address: 12))
        precondition(sar8CL.registerValue(0) == 0xE0)
        precondition(sar8CL.conditionFlags & X86_64ALU.sign != 0)

        let (rol8, rol8Exit) = try runProgram([
            0xB8, 0x81, 0x00, 0x00, 0x00,
            0xD0, 0xC0,
            0x0F, 0x0B
        ])
        precondition(rol8Exit == .unsupportedInstruction(address: 7))
        precondition(rol8.registerValue(0) == 3)
        precondition(rol8.conditionFlags & X86_64ALU.carry != 0)
        precondition(rol8.conditionFlags & X86_64ALU.overflow != 0)

        let (ror8, ror8Exit) = try runProgram([
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xD0, 0xC8,
            0x0F, 0x0B
        ])
        precondition(ror8Exit == .unsupportedInstruction(address: 7))
        precondition(ror8.registerValue(0) == 0x80)
        precondition(ror8.conditionFlags & X86_64ALU.carry != 0)

        func assertByteAccumulatorImmediate(
            opcode: UInt8,
            initial: UInt8,
            immediate: UInt8,
            expected: UInt8,
            setCarry: Bool = false
        ) throws -> X86_64Interpreter {
            var bytes: [UInt8] = [0xB0, initial]
            if setCarry { bytes.append(0xF9) }
            bytes.append(contentsOf: [0x66, opcode, immediate, 0x0F, 0x0B])
            let exitAddress = UInt64(bytes.count - 2)
            let (interpreter, exit) = try runProgram(bytes)
            precondition(exit == .unsupportedInstruction(address: exitAddress))
            precondition((interpreter.registerValue(0) ?? 0) & 0xFF == UInt64(expected))
            return interpreter
        }
        let byteAddImmediate = try assertByteAccumulatorImmediate(
            opcode: 0x04, initial: 0xFF, immediate: 0x01, expected: 0x00
        )
        precondition(byteAddImmediate.conditionFlags & X86_64ALU.carry != 0)
        _ = try assertByteAccumulatorImmediate(opcode: 0x0C, initial: 0x50, immediate: 0x0F, expected: 0x5F)
        _ = try assertByteAccumulatorImmediate(opcode: 0x14, initial: 0x50, immediate: 0x0F, expected: 0x60, setCarry: true)
        _ = try assertByteAccumulatorImmediate(opcode: 0x1C, initial: 0x50, immediate: 0x0F, expected: 0x40, setCarry: true)
        _ = try assertByteAccumulatorImmediate(opcode: 0x24, initial: 0x5A, immediate: 0x0F, expected: 0x0A)
        _ = try assertByteAccumulatorImmediate(opcode: 0x2C, initial: 0x50, immediate: 0x0F, expected: 0x41)
        _ = try assertByteAccumulatorImmediate(opcode: 0x34, initial: 0x5A, immediate: 0x0F, expected: 0x55)
        _ = try assertByteAccumulatorImmediate(opcode: 0x3C, initial: 0x5A, immediate: 0x0F, expected: 0x5A)

        let (accumulatorImmediate16, accumulatorImmediate16Exit) = try runProgram([
            0x66, 0xB8, 0xFF, 0xFF,
            0x66, 0x05, 0x01, 0x00,
            0x0F, 0x0B
        ])
        precondition(accumulatorImmediate16Exit == .unsupportedInstruction(address: 8))
        precondition(accumulatorImmediate16.registerValue(0) == 0)
        precondition(accumulatorImmediate16.conditionFlags & X86_64ALU.carry != 0)

        let (accumulatorImmediate32, accumulatorImmediate32Exit) = try runProgram([
            0xB8, 0xFF, 0xFF, 0xFF, 0xFF,
            0x05, 0x01, 0x00, 0x00, 0x00,
            0x0F, 0x0B
        ])
        precondition(accumulatorImmediate32Exit == .unsupportedInstruction(address: 10))
        precondition(accumulatorImmediate32.registerValue(0) == 0)
        precondition(accumulatorImmediate32.conditionFlags & X86_64ALU.carry != 0)

        let (accumulatorImmediate64, accumulatorImmediate64Exit) = try runProgram([
            0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x05, 0xFF, 0xFF, 0xFF, 0xFF,
            0x0F, 0x0B
        ])
        precondition(accumulatorImmediate64Exit == .unsupportedInstruction(address: 16))
        precondition(accumulatorImmediate64.registerValue(0) == UInt64.max)

        let (rcl8, rcl8Exit) = try runProgram([
            0xB8, 0xFF, 0x00, 0x00, 0x00,
            0x04, 0x01,
            0xD0, 0xD0,
            0x0F, 0x0B
        ])
        precondition(
            rcl8Exit == .unsupportedInstruction(address: 9),
            "RCL8 exit=\(rcl8Exit), RIP=\(rcl8.instructionPointer), RAX=\(rcl8.registerValue(0) ?? 0), RFLAGS=\(rcl8.conditionFlags)"
        )
        precondition(rcl8.registerValue(0) == 1)
        precondition(rcl8.conditionFlags & X86_64ALU.carry == 0)

        let (rcr8, rcr8Exit) = try runProgram([
            0xB8, 0xFF, 0x00, 0x00, 0x00,
            0x04, 0x01,
            0xD0, 0xD8,
            0x0F, 0x0B
        ])
        precondition(
            rcr8Exit == .unsupportedInstruction(address: 9),
            "RCR8 exit=\(rcr8Exit), RIP=\(rcr8.instructionPointer), RAX=\(rcr8.registerValue(0) ?? 0), RFLAGS=\(rcr8.conditionFlags)"
        )
        precondition(rcr8.registerValue(0) == 0x80)
        precondition(rcr8.conditionFlags & X86_64ALU.carry == 0)

        let (rcl8NonOneCountOverflow, rcl8NonOneCountExit) = try runProgram([
            0xB0, 0x7F, 0x04, 0x01, 0xB0, 0x00,
            0xC0, 0xD0, 0x0A,
            0x0F, 0x0B
        ])
        precondition(rcl8NonOneCountExit == .unsupportedInstruction(address: 9))
        precondition(rcl8NonOneCountOverflow.registerValue(0)! & 0xFF == 0)
        precondition(rcl8NonOneCountOverflow.conditionFlags & X86_64ALU.carry == 0)
        precondition(rcl8NonOneCountOverflow.conditionFlags & X86_64ALU.overflow != 0)

        let (sal8GroupSix, sal8GroupSixExit) = try runProgram([
            0xB0, 0x80, 0x66, 0xC0, 0xF0, 0x01, 0x0F, 0x0B
        ])
        precondition(sal8GroupSixExit == .unsupportedInstruction(address: 6))
        precondition(sal8GroupSix.registerValue(0)! & 0xFF == 0)
        precondition(sal8GroupSix.conditionFlags & X86_64ALU.carry != 0)
        precondition(sal8GroupSix.conditionFlags & X86_64ALU.overflow != 0)

        let (ror16, ror16Exit) = try runProgram([
            0xB8, 0x01, 0x80, 0x00, 0x00,
            0x66, 0xD1, 0xC8,
            0x0F, 0x0B
        ])
        precondition(ror16Exit == .unsupportedInstruction(address: 8))
        precondition(ror16.registerValue(0) == 0xC000)
        precondition(ror16.conditionFlags & X86_64ALU.carry != 0)

        let (rol32, rol32Exit) = try runProgram([
            0xB8, 0x01, 0x00, 0x00, 0x80,
            0xD1, 0xC0,
            0x0F, 0x0B
        ])
        precondition(rol32Exit == .unsupportedInstruction(address: 7))
        precondition(rol32.registerValue(0) == 3)
        precondition(rol32.conditionFlags & X86_64ALU.carry != 0)

        let (rol64, rol64Exit) = try runProgram([
            0x48, 0xB8, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
            0x48, 0xD1, 0xC0,
            0x0F, 0x0B
        ])
        precondition(rol64Exit == .unsupportedInstruction(address: 13))
        precondition(rol64.registerValue(0) == 3)
        precondition(rol64.conditionFlags & X86_64ALU.carry != 0)

        let (shl8With66, shl8With66Exit) = try runProgram([
            0xB8, 0x80, 0x00, 0x00, 0x00,
            0x66, 0xD0, 0xE0,
            0x0F, 0x0B
        ])
        precondition(shl8With66Exit == .unsupportedInstruction(address: 8))
        precondition(shl8With66.registerValue(0) == 0)

        let (shlAH, shlAHExit) = try runProgram([
            0xB8, 0x00, 0x80, 0x00, 0x00,
            0xD0, 0xE4,
            0x0F, 0x0B
        ])
        precondition(shlAHExit == .unsupportedInstruction(address: 7))
        precondition(shlAH.registerValue(0) == 0)

        let (shlSPL, shlSPLExit) = try runProgram([
            0x40, 0xB4, 0x80,
            0x40, 0xD0, 0xE4,
            0x0F, 0x0B
        ])
        precondition(shlSPLExit == .unsupportedInstruction(address: 6))
        guard let shlSPLValue = shlSPL.registerValue(4) else {
            preconditionFailure("SPL test requires the RSP register to be readable")
        }
        precondition(shlSPLValue & 0xFF == 0)

        let shl8Memory = GuestMemory(size: 128)
        precondition(shl8Memory.write(Data([
            0xBF, 0x40, 0x00, 0x00, 0x00,
            0xC0, 0x27, 0x01,
            0x0F, 0x0B
        ]), offset: 0))
        precondition(shl8Memory.write(Data([0x81]), offset: 0x40))
        let shl8MemoryInterpreter = X86_64Interpreter(memory: shl8Memory)
        try shl8MemoryInterpreter.reset(entryPoint: 0)
        let shl8MemoryGeneration = shl8Memory.mutationGeneration
        let shl8MemoryExit = try shl8MemoryInterpreter.run(maxInstructions: 3)
        precondition(shl8MemoryExit == .unsupportedInstruction(address: 8))
        precondition(shl8Memory.readByte(offset: 0x40) == 0x02)
        precondition(shl8Memory.mutationGeneration == shl8MemoryGeneration + 1)

        func verifyGroup2ZeroCountMemory(_ modrm: UInt8, count: UInt8) throws {
            let memory = GuestMemory(size: 128)
            precondition(memory.write(Data([
                0xBF, 0x40, 0x00, 0x00, 0x00,
                0xC0, modrm, count,
                0x0F, 0x0B
            ]), offset: 0))
            precondition(memory.write(Data([0x81]), offset: 0x40))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0)
            let generation = memory.mutationGeneration
            let exit = try interpreter.run(maxInstructions: 3)
            precondition(exit == .unsupportedInstruction(address: 8))
            precondition(memory.readByte(offset: 0x40) == 0x81)
            precondition(memory.mutationGeneration == generation + 1) // Memory group-2 forms still require write access.
        }
        try verifyGroup2ZeroCountMemory(0x27, count: 0x20) // SHL count masked to zero
        try verifyGroup2ZeroCountMemory(0x07, count: 0x08) // ROL by operand width
        try verifyGroup2ZeroCountMemory(0x17, count: 0x09) // RCL by operand width plus carry

        // A zero masked count preserves value/flags but the memory operand remains read-modify-write.
        let zeroCountReadOnlyMemory = GuestMemory(size: 0x8000)
        let zeroCountReadOnlyProgram: [UInt8] = [
            0x48, 0xB8, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB1, 0x00,
            0x66, 0xD2, 0x20,
            0x0F, 0x0B
        ]
        precondition(zeroCountReadOnlyMemory.mapTransaction(
            offset: 0,
            length: 0x8000,
            permissions: 0x07,
            replaceExisting: false
        ) == .success)
        precondition(zeroCountReadOnlyMemory.write(Data(zeroCountReadOnlyProgram), offset: 0))
        precondition(zeroCountReadOnlyMemory.writeByte(0x81, offset: 0x4000))
        precondition(zeroCountReadOnlyMemory.protect(offset: 0x4000, length: 0x1000, permissions: 0x01))
        let zeroCountReadOnlyInterpreter = X86_64Interpreter(memory: zeroCountReadOnlyMemory)
        try zeroCountReadOnlyInterpreter.reset(entryPoint: 0)
        let zeroCountReadOnlyExit = try zeroCountReadOnlyInterpreter.run(maxInstructions: 3)
        precondition(zeroCountReadOnlyExit == .memoryFault(address: 0x4000))
        precondition(zeroCountReadOnlyMemory.readByte(offset: 0x4000) == 0x81)
        precondition(zeroCountReadOnlyInterpreter.conditionFlags
                     & (X86_64ALU.carry | X86_64ALU.parity | X86_64ALU.zero
                        | X86_64ALU.sign | X86_64ALU.overflow) == 0)

        let overwidthShift8 = X86_64ALU.shift8(
            0x80, count: 9, kind: .arithmeticRight,
            flags: X86_64ALU.carry | X86_64ALU.overflow | X86_64ALU.auxiliaryCarry
        )
        precondition(overwidthShift8.value == 0xFF)
        precondition(overwidthShift8.flags & X86_64ALU.carry != 0)
        precondition(overwidthShift8.flags & X86_64ALU.overflow != 0)
        precondition(overwidthShift8.flags & X86_64ALU.auxiliaryCarry != 0)

        let (xadd16Legacy, xadd16LegacyExit) = try runProgram([
            0xB8, 0x01, 0x00, 0xCD, 0xAB,
            0xB9, 0x02, 0x00, 0x00, 0x00,
            0x66, 0x0F, 0xC1, 0xC8,
            0x0F, 0x0B
        ])
        precondition(xadd16LegacyExit == .unsupportedInstruction(address: 14))
        precondition(xadd16Legacy.registerValue(0) == 0xABCD_0003)
        precondition(xadd16Legacy.registerValue(1) == 1)

        let (cmpxchg16, cmpxchg16Exit) = try runProgram([
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0xBB, 0x05, 0x00, 0x00, 0x00,
            0xB9, 0x07, 0x00, 0x00, 0x00,
            0x66, 0x0F, 0xB1, 0xCB,
            0x0F, 0x0B
        ])
        precondition(cmpxchg16Exit == .unsupportedInstruction(address: 19))
        precondition(cmpxchg16.registerValue(0) == 5)
        precondition(cmpxchg16.registerValue(3) == 7)
        precondition(cmpxchg16.conditionFlags & X86_64ALU.zero != 0)

        // CMPXCHG does not write its memory destination when AX != destination.
        // A read-only destination is therefore valid for the failed-comparison path.
        func runReadOnlyCMPXCHG(accumulator: UInt8) throws -> (GuestMemory, X86_64Interpreter, GuestCPUExit) {
            let memory = GuestMemory(size: 0x8000)
            let program: [UInt8] = [
                0x48, 0xBF, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xB8, accumulator, 0x00, 0x00, 0x00,
                0xB9, 0x09, 0x00, 0x00, 0x00,
                0x66, 0x0F, 0xB1, 0x0F,
                0x0F, 0x0B
            ]
            precondition(memory.mapTransaction(
                offset: 0, length: 0x1000, permissions: 7, replaceExisting: false
            ) == .success)
            precondition(memory.mapTransaction(
                offset: 0x4000, length: 0x1000, permissions: 3, replaceExisting: false
            ) == .success)
            precondition(memory.write(Data(program), offset: 0))
            precondition(memory.write(Data([0x07, 0x00]), offset: 0x4000))
            precondition(memory.protect(offset: 0, length: 0x1000, permissions: 0x05))
            precondition(memory.protect(offset: 0x4000, length: 0x1000, permissions: 0x01))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 8)
            return (memory, interpreter, exit)
        }

        let (cmpxchgReadOnlyMismatchMemory, cmpxchgReadOnlyMismatchInterpreter, cmpxchgReadOnlyMismatchExit) =
            try runReadOnlyCMPXCHG(accumulator: 0x05)
        // CMPXCHG performs a destination write cycle even when comparison fails.
        precondition(cmpxchgReadOnlyMismatchExit == .memoryFault(address: 0x4000))
        precondition(cmpxchgReadOnlyMismatchMemory.readByte(offset: 0x4000) == 0x07)
        precondition(cmpxchgReadOnlyMismatchInterpreter.registerValue(0) == 0x05)
        precondition(cmpxchgReadOnlyMismatchInterpreter.registerValue(1) == 0x09)
        precondition(cmpxchgReadOnlyMismatchInterpreter.conditionFlags == 0x2)

        // Equality requires a write; a write-protection fault must leave registers,
        // flags and guest memory unchanged.
        let (cmpxchgReadOnlyMatchMemory, cmpxchgReadOnlyMatchInterpreter, cmpxchgReadOnlyMatchExit) =
            try runReadOnlyCMPXCHG(accumulator: 0x07)
        precondition(cmpxchgReadOnlyMatchExit == .memoryFault(address: 0x4000))
        precondition(cmpxchgReadOnlyMatchMemory.readByte(offset: 0x4000) == 0x07)
        precondition(cmpxchgReadOnlyMatchInterpreter.registerValue(0) == 0x07)
        precondition(cmpxchgReadOnlyMatchInterpreter.registerValue(1) == 0x09)
        precondition(cmpxchgReadOnlyMatchInterpreter.conditionFlags == 0x2)


        // All read-modify-write instructions must defer architectural flag changes
        // until their memory write succeeds. A read-only destination faults after
        // the read, but must retain the original operand, mutation generation and flags.
        func runReadOnlyRMW(_ program: [UInt8]) throws
            -> (GuestMemory, X86_64Interpreter, GuestCPUExit, UInt64) {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.mapTransaction(
                offset: 0, length: 0x1000, permissions: 7, replaceExisting: false
            ) == .success)
            precondition(memory.mapTransaction(
                offset: 0x4000, length: 0x1000, permissions: 3, replaceExisting: false
            ) == .success)
            precondition(memory.write(Data(program), offset: 0))
            precondition(memory.write(Data([0x05, 0, 0, 0, 0, 0, 0, 0]), offset: 0x4000))
            precondition(memory.protect(offset: 0, length: 0x1000, permissions: 0x05))
            precondition(memory.protect(offset: 0x4000, length: 0x1000, permissions: 0x01))
            let generation = memory.mutationGeneration
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0)
            let exit = try interpreter.run(maxInstructions: 16)
            return (memory, interpreter, exit, generation)
        }

        func assertReadOnlyRMWFaultPreserves(
            _ name: String,
            program: [UInt8],
            flagMask: UInt64,
            expectedFlags: UInt64
        ) throws {
            let (memory, interpreter, exit, generation) = try runReadOnlyRMW(program)
            precondition(exit == .memoryFault(address: 0x4000),
                         "\(name) did not report the read-only destination fault")
            precondition(memory.readUInt64(offset: 0x4000) == 5,
                         "\(name) modified the read-only destination")
            precondition(memory.mutationGeneration == generation,
                         "\(name) changed guest memory before the fault")
            precondition(interpreter.conditionFlags & flagMask == expectedFlags,
                         "\(name) committed EFLAGS before its memory write succeeded")
        }

        let readOnlyRDI: [UInt8] = [
            0x48, 0xBF, 0x00, 0x40, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        let setZeroFlag: [UInt8] = [0x31, 0xC0] // xor eax, eax
        let clearCarryFlag: [UInt8] = [0xF8] // clc
        let setCarryFlag: [UInt8] = [0xF9] // stc
        let setRCXToOne: [UInt8] = [0xB9, 0x01, 0x00, 0x00, 0x00]
        let setCLToOne: [UInt8] = [0xB1, 0x01]
        let ud2: [UInt8] = [0x0F, 0x0B]
        let zeroMask = X86_64ALU.zero
        let carryMask = X86_64ALU.carry

        let readOnlyRMWCases: [(String, [UInt8], UInt64, UInt64)] = [
            ("NEG r/m8", clearCarryFlag + readOnlyRDI + [0xF6, 0x1F] + ud2,
             carryMask, 0),
            ("NEG r/m16", clearCarryFlag + readOnlyRDI + [0x66, 0xF7, 0x1F] + ud2,
             carryMask, 0),
            ("NEG r/m32", clearCarryFlag + readOnlyRDI + [0xF7, 0x1F] + ud2,
             carryMask, 0),
            ("NEG r/m64", clearCarryFlag + readOnlyRDI + [0x48, 0xF7, 0x1F] + ud2,
             carryMask, 0),
            ("INC r/m8", setZeroFlag + readOnlyRDI + [0xFE, 0x07] + ud2,
             zeroMask, zeroMask),
            ("INC r/m16", setZeroFlag + readOnlyRDI + [0x66, 0xFF, 0x07] + ud2,
             zeroMask, zeroMask),
            ("INC r/m32", setZeroFlag + readOnlyRDI + [0xFF, 0x07] + ud2,
             zeroMask, zeroMask),
            ("INC r/m64", setZeroFlag + readOnlyRDI + [0x48, 0xFF, 0x07] + ud2,
             zeroMask, zeroMask),
            ("DEC r/m8", setZeroFlag + readOnlyRDI + [0xFE, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("DEC r/m16", setZeroFlag + readOnlyRDI + [0x66, 0xFF, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("DEC r/m32", setZeroFlag + readOnlyRDI + [0xFF, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("DEC r/m64", setZeroFlag + readOnlyRDI + [0x48, 0xFF, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("SHL r/m8", setZeroFlag + readOnlyRDI + [0xD0, 0x27] + ud2,
             zeroMask, zeroMask),
            ("SHL r/m16", setZeroFlag + readOnlyRDI + [0x66, 0xD1, 0x27] + ud2,
             zeroMask, zeroMask),
            ("SHL r/m32", setZeroFlag + readOnlyRDI + [0xD1, 0x27] + ud2,
             zeroMask, zeroMask),
            ("SHL r/m64", setZeroFlag + readOnlyRDI + [0x48, 0xD1, 0x27] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m8, imm8", setZeroFlag + readOnlyRDI + [0x80, 0x07, 0x01] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m16, imm8", setZeroFlag + readOnlyRDI + [0x66, 0x83, 0x07, 0x01] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m32, imm8", setZeroFlag + readOnlyRDI + [0x83, 0x07, 0x01] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m64, imm8", setZeroFlag + readOnlyRDI + [0x48, 0x83, 0x07, 0x01] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m8, r8", setZeroFlag + readOnlyRDI + setCLToOne + [0x00, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m16, r16", setZeroFlag + readOnlyRDI + setRCXToOne + [0x66, 0x01, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m32, r32", setZeroFlag + readOnlyRDI + setRCXToOne + [0x01, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("ADD r/m64, r64", setZeroFlag + readOnlyRDI + setRCXToOne + [0x48, 0x01, 0x0F] + ud2,
             zeroMask, zeroMask),
            ("BTS r/m32, r32", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x0F, 0xAB, 0x0F] + ud2, carryMask, carryMask),
            ("BTS r/m64, r64", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x48, 0x0F, 0xAB, 0x0F] + ud2, carryMask, carryMask),
            ("BTR r/m32, r32", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x0F, 0xB3, 0x0F] + ud2, carryMask, carryMask),
            ("BTR r/m64, r64", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x48, 0x0F, 0xB3, 0x0F] + ud2, carryMask, carryMask),
            ("BTC r/m32, r32", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x0F, 0xBB, 0x0F] + ud2, carryMask, carryMask),
            ("BTC r/m64, r64", setCarryFlag + readOnlyRDI + setRCXToOne
                + [0x48, 0x0F, 0xBB, 0x0F] + ud2, carryMask, carryMask),
            ("SHLD r/m32, r32, imm8", setZeroFlag + readOnlyRDI + setRCXToOne
                + [0x0F, 0xA4, 0x0F, 0x01] + ud2, zeroMask, zeroMask),
            ("SHLD r/m64, r64, imm8", setZeroFlag + readOnlyRDI + setRCXToOne
                + [0x48, 0x0F, 0xA4, 0x0F, 0x01] + ud2, zeroMask, zeroMask),
            ("SHRD r/m32, r32, imm8", setZeroFlag + readOnlyRDI + setRCXToOne
                + [0x0F, 0xAC, 0x0F, 0x01] + ud2, zeroMask, zeroMask),
            ("SHRD r/m64, r64, imm8", setZeroFlag + readOnlyRDI + setRCXToOne
                + [0x48, 0x0F, 0xAC, 0x0F, 0x01] + ud2, zeroMask, zeroMask)
        ]
        for (name, program, flagMask, expectedFlags) in readOnlyRMWCases {
            try assertReadOnlyRMWFaultPreserves(
                name, program: program, flagMask: flagMask, expectedFlags: expectedFlags
            )
        }


        // Fault exits must leave RIP at the faulting instruction, not at the
        // next decoded byte. This is required for precise exceptions and future
        // Linux signal delivery/restart behavior.
        let (_, rmwFaultRIPInterpreter, rmwFaultRIPExit, _) =
            try runReadOnlyRMW(readOnlyRDI + [0x48, 0xF7, 0x1F] + ud2)
        precondition(rmwFaultRIPExit == .memoryFault(address: 0x4000))
        precondition(rmwFaultRIPInterpreter.instructionPointer == UInt64(readOnlyRDI.count))

        let unmappedReadMemory = GuestMemory(size: 0x8000)
        precondition(unmappedReadMemory.mapTransaction(
            offset: 0, length: 0x1000, permissions: 7, replaceExisting: false
        ) == .success)
        let initialRAX: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11
        ]
        let readFaultProgram = initialRAX + readOnlyRDI + [0x48, 0x8B, 0x07] + ud2
        precondition(unmappedReadMemory.write(Data(readFaultProgram), offset: 0))
        precondition(unmappedReadMemory.protect(offset: 0, length: 0x1000, permissions: 0x05))
        precondition(!unmappedReadMemory.canRead(offset: 0x4000, length: 1))
        precondition(!unmappedReadMemory.canWrite(offset: 0x4000, length: 1))
        precondition(!unmappedReadMemory.canExecute(offset: 0x4000, length: 1))
        precondition(unmappedReadMemory.readByte(offset: 0x4000) == nil)
        let unmappedReadInterpreter = X86_64Interpreter(memory: unmappedReadMemory)
        try unmappedReadInterpreter.reset(entryPoint: 0)
        let unmappedReadExit = try unmappedReadInterpreter.run(maxInstructions: 8)
        precondition(unmappedReadExit == .memoryFault(address: 0x4000))
        precondition(unmappedReadInterpreter.instructionPointer
            == UInt64(initialRAX.count + readOnlyRDI.count))
        precondition(unmappedReadInterpreter.registerValue(0) == 0x1122_3344_5566_7788)

        let truncatedFetchMemory = GuestMemory(size: 0x3000)
        precondition(truncatedFetchMemory.mapTransaction(
            offset: 0, length: 0x1000, permissions: 7, replaceExisting: false
        ) == .success)
        precondition(truncatedFetchMemory.write(Data([0x48, 0x8B]), offset: 0x0FFE))
        precondition(truncatedFetchMemory.protect(offset: 0, length: 0x1000, permissions: 0x05))
        let truncatedFetchInterpreter = X86_64Interpreter(memory: truncatedFetchMemory)
        try truncatedFetchInterpreter.reset(entryPoint: 0x0FFE)
        let truncatedFetchExit = try truncatedFetchInterpreter.run(maxInstructions: 1)
        precondition(truncatedFetchExit == .memoryFault(address: 0x1000))
        precondition(truncatedFetchInterpreter.instructionPointer == 0x0FFE)

        let (shld32, shld32Exit) = try runProgram([
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0xB9, 0xF0, 0xDE, 0xBC, 0x9A,
            0x0F, 0xA4, 0xC8, 0x04,
            0x0F, 0x0B
        ])
        precondition(shld32Exit == .unsupportedInstruction(address: 14))
        precondition(shld32.registerValue(0) == 0x2345_6789)
        precondition(shld32.conditionFlags & X86_64ALU.carry != 0)

        let (shrd32, shrd32Exit) = try runProgram([
            0xB8, 0x7F, 0x56, 0x34, 0x12,
            0xB9, 0xF1, 0xDE, 0xBC, 0x9A,
            0x0F, 0xAC, 0xC8, 0x04,
            0x0F, 0x0B
        ])
        precondition(shrd32Exit == .unsupportedInstruction(address: 14))
        precondition(shrd32.registerValue(0) == 0x1123_4567)
        precondition(shrd32.conditionFlags & X86_64ALU.carry != 0)

        let (shld16, shld16Exit) = try runProgram([
            0xB8, 0x34, 0x12, 0xCD, 0xAB,
            0xB9, 0x01, 0xEF, 0x00, 0x00,
            0x66, 0x0F, 0xA4, 0xC8, 0x04,
            0x0F, 0x0B
        ])
        precondition(shld16Exit == .unsupportedInstruction(address: 15))
        precondition(shld16.registerValue(0) == 0xABCD_234E)
        precondition(shld16.conditionFlags & X86_64ALU.carry != 0)

        let (shrd64, shrd64Exit) = try runProgram([
            0x48, 0xB8, 0x78, 0x56, 0x34, 0x12, 0x00, 0x00, 0x00, 0x80,
            0x48, 0xB9, 0xF1, 0xDE, 0xBC, 0x9A, 0x00, 0x00, 0x00, 0x40,
            0x48, 0x0F, 0xAC, 0xC8, 0x04,
            0x0F, 0x0B
        ])
        precondition(shrd64Exit == .unsupportedInstruction(address: 25))
        precondition(shrd64.registerValue(0) == 0x1800_0000_0123_4567)
        precondition(shrd64.conditionFlags & X86_64ALU.carry != 0)

        let (shldCL, shldCLExit) = try runProgram([
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0xB9, 0x04, 0xDE, 0xBC, 0x9A,
            0x0F, 0xA5, 0xC8,
            0x0F, 0x0B
        ])
        precondition(shldCLExit == .unsupportedInstruction(address: 13))
        precondition(shldCL.registerValue(0) == 0x2345_6789)

        let shldMemory = GuestMemory(size: 128)
        precondition(shldMemory.write(Data([
            0xB9, 0xF0, 0xDE, 0xBC, 0x9A,
            0xBF, 0x40, 0x00, 0x00, 0x00,
            0x0F, 0xA4, 0x0F, 0x04,
            0x0F, 0x0B
        ]), offset: 0))
        precondition(shldMemory.writeUInt32(0x1234_5678, offset: 0x40))
        let shldMemoryInterpreter = X86_64Interpreter(memory: shldMemory)
        try shldMemoryInterpreter.reset(entryPoint: 0)
        let shldMemoryExit = try shldMemoryInterpreter.run(maxInstructions: 4)
        precondition(shldMemoryExit == .unsupportedInstruction(address: 14))
        precondition(shldMemory.readUInt32(offset: 0x40) == 0x2345_6789)

        let (shldREXR, shldREXREXit) = try runProgram([
            0x41, 0xB9, 0xF0, 0xDE, 0xBC, 0x9A,
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0x44, 0x0F, 0xA4, 0xC8, 0x04,
            0x0F, 0x0B
        ])
        precondition(shldREXREXit == .unsupportedInstruction(address: 16))
        precondition(shldREXR.registerValue(0) == 0x2345_6789)

        let zeroCountFlags = X86_64ALU.carry | X86_64ALU.overflow | X86_64ALU.zero
        let zeroCountShift = X86_64ALU.doubleShift(
            0x1234_5678, source: 0x9ABC_DEF0, count: 0x20,
            width: 32, kind: .left, flags: zeroCountFlags
        )
        precondition(zeroCountShift.value == 0x1234_5678)
        precondition(zeroCountShift.flags == zeroCountFlags)

        let overwidthFlags = X86_64ALU.carry | X86_64ALU.overflow | X86_64ALU.auxiliaryCarry
        let overwidthShift = X86_64ALU.doubleShift(
            0x1234, source: 0xEF01, count: 17,
            width: 16, kind: .left, flags: overwidthFlags
        )
        precondition(overwidthShift.value == 0xDE02)
        precondition(overwidthShift.flags & X86_64ALU.carry != 0)
        precondition(overwidthShift.flags & X86_64ALU.overflow != 0)
        precondition(overwidthShift.flags & X86_64ALU.auxiliaryCarry != 0)

        let shldOne = X86_64ALU.doubleShift(
            0x8000_0000, source: 0, count: 1,
            width: 32, kind: .left, flags: 0
        )
        precondition(shldOne.value == 0)
        precondition(shldOne.flags & X86_64ALU.carry != 0)
        precondition(shldOne.flags & X86_64ALU.overflow != 0)
        precondition(shldOne.flags & X86_64ALU.zero != 0)
        precondition(shldOne.flags & X86_64ALU.parity != 0)

        let shrdOne = X86_64ALU.doubleShift(
            0x8000_0001, source: 0, count: 1,
            width: 32, kind: .right, flags: 0
        )
        precondition(shrdOne.value == 0x4000_0000)
        precondition(shrdOne.flags & X86_64ALU.carry != 0)
        precondition(shrdOne.flags & X86_64ALU.overflow != 0)

        let testImmediateMemory = GuestMemory(size: 32)
        precondition(testImmediateMemory.write(Data([0xB8, 0x00, 0x00, 0x00, 0x80,
                                                     0xF7, 0xC0, 0x01, 0x00, 0x00, 0x00,
                                                     0x0F, 0x0B]), offset: 0))
        let testImmediate = X86_64Interpreter(memory: testImmediateMemory)
        try testImmediate.reset(entryPoint: 0)
        let testImmediateExit = try testImmediate.run(maxInstructions: 4)
        precondition(testImmediateExit == .unsupportedInstruction(address: 11))
        precondition(testImmediate.registerValue(0) == 0x8000_0000)
        precondition(testImmediate.conditionFlags & X86_64ALU.zero != 0)

        let notMemory = GuestMemory(size: 32)
        precondition(notMemory.write(Data([0xB8, 0x78, 0x56, 0x34, 0x12,
                                           0xF7, 0xD0, 0x0F, 0x0B]), offset: 0))
        let notInterpreter = X86_64Interpreter(memory: notMemory)
        try notInterpreter.reset(entryPoint: 0)
        let notExit = try notInterpreter.run(maxInstructions: 4)
        precondition(notExit == .unsupportedInstruction(address: 7))
        precondition(notInterpreter.registerValue(0) == 0xEDCB_A987)

        let negMemory = GuestMemory(size: 32)
        precondition(negMemory.write(Data([0xB8, 0x01, 0x00, 0x00, 0x00,
                                           0xF7, 0xD8, 0x0F, 0x0B]), offset: 0))
        let negInterpreter = X86_64Interpreter(memory: negMemory)
        try negInterpreter.reset(entryPoint: 0)
        let negExit = try negInterpreter.run(maxInstructions: 4)
        precondition(negExit == .unsupportedInstruction(address: 7))
        precondition(negInterpreter.registerValue(0) == 0xFFFF_FFFF)
        precondition(negInterpreter.conditionFlags & X86_64ALU.carry != 0)

        let incMemory = GuestMemory(size: 32)
        precondition(incMemory.write(Data([0xB8, 0xFF, 0xFF, 0xFF, 0xFF,
                                           0xFF, 0xC0, 0x0F, 0x0B]), offset: 0))
        let incInterpreter = X86_64Interpreter(memory: incMemory)
        try incInterpreter.reset(entryPoint: 0)
        let incExit = try incInterpreter.run(maxInstructions: 4)
        precondition(incExit == .unsupportedInstruction(address: 7))
        precondition(incInterpreter.registerValue(0) == 0)
        precondition(incInterpreter.conditionFlags & X86_64ALU.zero != 0)
        precondition(incInterpreter.conditionFlags & X86_64ALU.carry == 0)

        let decMemory = GuestMemory(size: 32)
        precondition(decMemory.write(Data([0xB8, 0x00, 0x00, 0x00, 0x00,
                                           0xFF, 0xC8, 0x0F, 0x0B]), offset: 0))
        let decInterpreter = X86_64Interpreter(memory: decMemory)
        try decInterpreter.reset(entryPoint: 0)
        let decExit = try decInterpreter.run(maxInstructions: 4)
        precondition(decExit == .unsupportedInstruction(address: 7))
        precondition(decInterpreter.registerValue(0) == 0xFFFF_FFFF)
        precondition(decInterpreter.conditionFlags & X86_64ALU.carry == 0)

        let ripC7Memory = GuestMemory(size: 128)
        precondition(ripC7Memory.write(Data([0xC7, 0x05, 0x16, 0x00, 0x00, 0x00,
                                             0x78, 0x56, 0x34, 0x12, 0x0F, 0x0B]), offset: 0))
        let ripC7 = X86_64Interpreter(memory: ripC7Memory)
        try ripC7.reset(entryPoint: 0)
        let ripC7Exit = try ripC7.run(maxInstructions: 3)
        precondition(ripC7Exit == .unsupportedInstruction(address: 10))
        precondition(ripC7Memory.readUInt32(offset: 0x20) == 0x12345678)

        let ripTestMemory = GuestMemory(size: 128)
        precondition(ripTestMemory.write(Data([0xF7, 0x05, 0x16, 0x00, 0x00, 0x00,
                                               0x01, 0x00, 0x00, 0x00, 0x0F, 0x0B]), offset: 0))
        precondition(ripTestMemory.writeUInt32(1, offset: 0x20))
        let ripTest = X86_64Interpreter(memory: ripTestMemory)
        try ripTest.reset(entryPoint: 0)
        let ripTestExit = try ripTest.run(maxInstructions: 3)
        precondition(ripTestExit == .unsupportedInstruction(address: 10))
        precondition(ripTest.conditionFlags & X86_64ALU.zero == 0)

        let ripIMULMemory = GuestMemory(size: 128)
        precondition(ripIMULMemory.write(Data([0x6B, 0x05, 0x19, 0x00, 0x00, 0x00,
                                               0xFE, 0x0F, 0x0B]), offset: 0))
        precondition(ripIMULMemory.writeUInt32(4, offset: 0x20))
        let ripIMUL = X86_64Interpreter(memory: ripIMULMemory)
        try ripIMUL.reset(entryPoint: 0)
        let ripIMULExit = try ripIMUL.run(maxInstructions: 3)
        precondition(ripIMULExit == .unsupportedInstruction(address: 7))
        precondition(ripIMUL.registerValue(0) == 0xFFFF_FFF8)

        let ripAddMemory = GuestMemory(size: 128)
        precondition(ripAddMemory.write(Data([0x83, 0x05, 0x19, 0x00, 0x00, 0x00,
                                              0x02, 0x0F, 0x0B]), offset: 0))
        precondition(ripAddMemory.writeUInt32(5, offset: 0x20))
        let ripAdd = X86_64Interpreter(memory: ripAddMemory)
        try ripAdd.reset(entryPoint: 0)
        let ripAddExit = try ripAdd.run(maxInstructions: 3)
        precondition(ripAddExit == .unsupportedInstruction(address: 7))
        precondition(ripAddMemory.readUInt32(offset: 0x20) == 7)

        let test64Memory = GuestMemory(size: 64)
        precondition(test64Memory.write(Data([0x48, 0xB8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
                                              0x48, 0xF7, 0xC0, 0xFF, 0xFF, 0xFF, 0xFF,
                                              0x0F, 0x0B]), offset: 0))
        let test64 = X86_64Interpreter(memory: test64Memory)
        try test64.reset(entryPoint: 0)
        let test64Exit = try test64.run(maxInstructions: 3)
        precondition(test64Exit == .unsupportedInstruction(address: 17))
        precondition(test64.conditionFlags & X86_64ALU.zero == 0)

        let unsupportedF7Memory = GuestMemory(size: 16)
        precondition(unsupportedF7Memory.write(Data([0xF7, 0x0D, 0x00, 0x10, 0x00, 0x00]), offset: 0))
        let unsupportedF7 = X86_64Interpreter(memory: unsupportedF7Memory)
        try unsupportedF7.reset(entryPoint: 0)
        let unsupportedF7Exit = try unsupportedF7.run(maxInstructions: 1)
        precondition(unsupportedF7Exit == .unsupportedInstruction(address: 0))

        let retMemory = GuestMemory(size: 64)
        precondition(retMemory.writeUInt64(8, offset: 56))
        precondition(retMemory.write(Data([0xC3]), offset: 0))
        precondition(retMemory.write(Data([0x0F, 0x0B]), offset: 8))
        let ret = X86_64Interpreter(memory: retMemory)
        try ret.reset(entryPoint: 0)
        let retExit = try ret.run(maxInstructions: 3)
        precondition(retExit == .unsupportedInstruction(address: 8))
        precondition(ret.registerValue(4) == 64)

        let byteImmediateMemory = GuestMemory(size: 64)
        precondition(byteImmediateMemory.write(Data([0xB8, 0x78, 0x56, 0x34, 0x12,
                                                     0xB4, 0xAA, 0x0F, 0x0B]), offset: 0))
        let byteImmediate = X86_64Interpreter(memory: byteImmediateMemory)
        try byteImmediate.reset(entryPoint: 0)
        let byteImmediateExit = try byteImmediate.run(maxInstructions: 4)
        precondition(byteImmediateExit == .unsupportedInstruction(address: 7))
        precondition(byteImmediate.registerValue(0) == 0x1234_AA78)

        let byteStoreMemory = GuestMemory(size: 128)
        precondition(byteStoreMemory.write(Data([0xB8, 0x78, 0x56, 0x34, 0x12,
                                                 0x88, 0x25, 0x15, 0x00, 0x00, 0x00,
                                                 0x0F, 0x0B]), offset: 0))
        let byteStore = X86_64Interpreter(memory: byteStoreMemory)
        try byteStore.reset(entryPoint: 0)
        let byteStoreExit = try byteStore.run(maxInstructions: 4)
        precondition(byteStoreExit == .unsupportedInstruction(address: 11))
        precondition(byteStoreMemory.readByte(offset: 0x20) == 0x56)

        let byteLoadMemory = GuestMemory(size: 128)
        precondition(byteLoadMemory.write(Data([0x8A, 0x05, 0x1A, 0x00, 0x00, 0x00,
                                                0x0F, 0x0B]), offset: 0))
        precondition(byteLoadMemory.writeByte(0xAB, offset: 0x20))
        let byteLoad = X86_64Interpreter(memory: byteLoadMemory)
        try byteLoad.reset(entryPoint: 0)
        let byteLoadExit = try byteLoad.run(maxInstructions: 3)
        precondition(byteLoadExit == .unsupportedInstruction(address: 6))
        precondition(byteLoad.registerValue(0) == 0xAB)

        let byteImmediateStoreMemory = GuestMemory(size: 128)
        precondition(byteImmediateStoreMemory.write(Data([0xC6, 0x05, 0x19, 0x00, 0x00, 0x00,
                                                          0x7F, 0x0F, 0x0B]), offset: 0))
        let byteImmediateStore = X86_64Interpreter(memory: byteImmediateStoreMemory)
        try byteImmediateStore.reset(entryPoint: 0)
        let byteImmediateStoreExit = try byteImmediateStore.run(maxInstructions: 3)
        precondition(byteImmediateStoreExit == .unsupportedInstruction(address: 7))
        precondition(byteImmediateStoreMemory.readByte(offset: 0x20) == 0x7F)

        let rexByteMemory = GuestMemory(size: 32)
        precondition(rexByteMemory.write(Data([0x41, 0xB0, 0x7F, 0x0F, 0x0B]), offset: 0))
        let rexByte = X86_64Interpreter(memory: rexByteMemory)
        try rexByte.reset(entryPoint: 0)
        let rexByteExit = try rexByte.run(maxInstructions: 3)
        precondition(rexByteExit == .unsupportedInstruction(address: 3))
        precondition(rexByte.registerValue(8) == 0x7F)

        let unsupportedC6Memory = GuestMemory(size: 16)
        precondition(unsupportedC6Memory.write(Data([0xC6, 0x0D]), offset: 0))
        let unsupportedC6 = X86_64Interpreter(memory: unsupportedC6Memory)
        try unsupportedC6.reset(entryPoint: 0)
        let unsupportedC6Exit = try unsupportedC6.run(maxInstructions: 2)
        precondition(unsupportedC6Exit == .unsupportedInstruction(address: 0))

        let byteAddMemory = GuestMemory(size: 64)
        precondition(byteAddMemory.write(Data([0xB0, 0xFF, 0xB3, 0x01, 0x00, 0xD8, 0x0F, 0x0B]), offset: 0))
        let byteAdd = X86_64Interpreter(memory: byteAddMemory)
        try byteAdd.reset(entryPoint: 0)
        let byteAddExit = try byteAdd.run(maxInstructions: 5)
        precondition(byteAddExit == .unsupportedInstruction(address: 6))
        precondition(byteAdd.registerValue(0) == 0)
        precondition(byteAdd.conditionFlags & X86_64ALU.carry != 0)
        precondition(byteAdd.conditionFlags & X86_64ALU.zero != 0)
        precondition(byteAdd.conditionFlags & X86_64ALU.auxiliaryCarry != 0)
        precondition(byteAdd.conditionFlags & X86_64ALU.parity != 0)

        let byteSubtractMemory = GuestMemory(size: 64)
        precondition(byteSubtractMemory.write(Data([0xB0, 0x00, 0xB3, 0x01, 0x28, 0xD8, 0x0F, 0x0B]), offset: 0))
        let byteSubtract = X86_64Interpreter(memory: byteSubtractMemory)
        try byteSubtract.reset(entryPoint: 0)
        let byteSubtractExit = try byteSubtract.run(maxInstructions: 5)
        precondition(byteSubtractExit == .unsupportedInstruction(address: 6))
        precondition(byteSubtract.registerValue(0) == 0xFF)
        precondition(byteSubtract.conditionFlags & X86_64ALU.carry != 0)
        precondition(byteSubtract.conditionFlags & X86_64ALU.sign != 0)

        let byteTestMemory = GuestMemory(size: 64)
        precondition(byteTestMemory.write(Data([0xB0, 0x01, 0xB3, 0x01, 0x84, 0xD8, 0x0F, 0x0B]), offset: 0))
        let byteTest = X86_64Interpreter(memory: byteTestMemory)
        try byteTest.reset(entryPoint: 0)
        let byteTestExit = try byteTest.run(maxInstructions: 5)
        precondition(byteTestExit == .unsupportedInstruction(address: 6))
        precondition(byteTest.registerValue(0) == 1)
        precondition(byteTest.conditionFlags & X86_64ALU.zero == 0)

        let byteCompareMemory = GuestMemory(size: 64)
        precondition(byteCompareMemory.write(Data([0xB0, 0x01, 0xB3, 0x02, 0x38, 0xD8, 0x0F, 0x0B]), offset: 0))
        let byteCompare = X86_64Interpreter(memory: byteCompareMemory)
        try byteCompare.reset(entryPoint: 0)
        let byteCompareExit = try byteCompare.run(maxInstructions: 5)
        precondition(byteCompareExit == .unsupportedInstruction(address: 6))
        precondition(byteCompare.registerValue(0) == 1)
        precondition(byteCompare.conditionFlags & X86_64ALU.carry != 0)

        let byteImmediateAddMemory = GuestMemory(size: 64)
        precondition(byteImmediateAddMemory.write(Data([0xB0, 0x7F, 0x80, 0xC0, 0x01, 0x0F, 0x0B]), offset: 0))
        let byteImmediateAdd = X86_64Interpreter(memory: byteImmediateAddMemory)
        try byteImmediateAdd.reset(entryPoint: 0)
        let byteImmediateAddExit = try byteImmediateAdd.run(maxInstructions: 4)
        precondition(byteImmediateAddExit == .unsupportedInstruction(address: 5))
        precondition(byteImmediateAdd.registerValue(0) == 0x80)
        precondition(byteImmediateAdd.conditionFlags & X86_64ALU.overflow != 0)
        precondition(byteImmediateAdd.conditionFlags & X86_64ALU.sign != 0)

        let byteImmediateCompareMemory = GuestMemory(size: 64)
        precondition(byteImmediateCompareMemory.write(Data([0xB0, 0xFF, 0x80, 0xF8, 0x01, 0x0F, 0x0B]), offset: 0))
        let byteImmediateCompare = X86_64Interpreter(memory: byteImmediateCompareMemory)
        try byteImmediateCompare.reset(entryPoint: 0)
        let byteImmediateCompareExit = try byteImmediateCompare.run(maxInstructions: 4)
        precondition(byteImmediateCompareExit == .unsupportedInstruction(address: 5))
        precondition(byteImmediateCompare.registerValue(0) == 0xFF)
        precondition(byteImmediateCompare.conditionFlags & X86_64ALU.carry == 0)

        let byteTestImmediateMemory = GuestMemory(size: 64)
        precondition(byteTestImmediateMemory.write(Data([0xB0, 0x0F, 0xA8, 0xF0, 0x0F, 0x0B]), offset: 0))
        let byteTestImmediate = X86_64Interpreter(memory: byteTestImmediateMemory)
        try byteTestImmediate.reset(entryPoint: 0)
        let byteTestImmediateExit = try byteTestImmediate.run(maxInstructions: 4)
        precondition(byteTestImmediateExit == .unsupportedInstruction(address: 4))
        precondition(byteTestImmediate.registerValue(0) == 0x0F)
        precondition(byteTestImmediate.conditionFlags & X86_64ALU.zero != 0)

        let wordAddMemory = GuestMemory(size: 64)
        let wordAddProgram = Data([
            0x48, 0xB8, 0xFF, 0xFF, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x66, 0xBB, 0x01, 0x00, 0x66, 0x01, 0xD8, 0x0F, 0x0B
        ])
        precondition(wordAddMemory.write(wordAddProgram, offset: 0))
        let wordAdd = X86_64Interpreter(memory: wordAddMemory)
        try wordAdd.reset(entryPoint: 0)
        let wordAddExit = try wordAdd.run(maxInstructions: 4)
        precondition(wordAddExit == .unsupportedInstruction(address: 17))
        precondition(wordAdd.registerValue(0) == 0x1122_3344_5566_0000)
        precondition(wordAdd.conditionFlags & X86_64ALU.carry != 0)
        precondition(wordAdd.conditionFlags & X86_64ALU.zero != 0)
        precondition(wordAdd.conditionFlags & X86_64ALU.auxiliaryCarry != 0)
        precondition(wordAdd.conditionFlags & X86_64ALU.parity != 0)

        let wordSubtractMemory = GuestMemory(size: 64)
        let wordSubtractProgram = Data([
            0x48, 0xB8, 0x00, 0x00, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x66, 0xBB, 0x01, 0x00, 0x66, 0x29, 0xD8, 0x0F, 0x0B
        ])
        precondition(wordSubtractMemory.write(wordSubtractProgram, offset: 0))
        let wordSubtract = X86_64Interpreter(memory: wordSubtractMemory)
        try wordSubtract.reset(entryPoint: 0)
        let wordSubtractExit = try wordSubtract.run(maxInstructions: 4)
        precondition(wordSubtractExit == .unsupportedInstruction(address: 17))
        precondition(wordSubtract.registerValue(0) == 0x1122_3344_5566_FFFF)
        precondition(wordSubtract.conditionFlags & X86_64ALU.carry != 0)
        precondition(wordSubtract.conditionFlags & X86_64ALU.sign != 0)
        precondition(wordSubtract.conditionFlags & X86_64ALU.auxiliaryCarry != 0)

        let wordMemoryAddMemory = GuestMemory(size: 64)
        precondition(wordMemoryAddMemory.write(Data([0xFF, 0xFF]), offset: 0x20))
        let wordMemoryAddProgram = Data([
            0x48, 0xB8, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0xBB, 0x01, 0x00, 0x66, 0x01, 0x18, 0x0F, 0x0B
        ])
        precondition(wordMemoryAddMemory.write(wordMemoryAddProgram, offset: 0))
        let wordMemoryAdd = X86_64Interpreter(memory: wordMemoryAddMemory)
        try wordMemoryAdd.reset(entryPoint: 0)
        let wordMemoryAddExit = try wordMemoryAdd.run(maxInstructions: 4)
        precondition(wordMemoryAddExit == .unsupportedInstruction(address: 17))
        precondition(wordMemoryAddMemory.readUInt16(offset: 0x20) == 0)
        precondition(wordMemoryAdd.conditionFlags & X86_64ALU.carry != 0)
        precondition(wordMemoryAdd.conditionFlags & X86_64ALU.zero != 0)

        let wordImmediateAddMemory = GuestMemory(size: 64)
        let wordImmediateAddProgram = Data([0x66, 0xB8, 0x01, 0x00, 0x66, 0x83, 0xC0, 0xFF, 0x0F, 0x0B])
        precondition(wordImmediateAddMemory.write(wordImmediateAddProgram, offset: 0))
        let wordImmediateAdd = X86_64Interpreter(memory: wordImmediateAddMemory)
        try wordImmediateAdd.reset(entryPoint: 0)
        let wordImmediateAddExit = try wordImmediateAdd.run(maxInstructions: 3)
        precondition(wordImmediateAddExit == .unsupportedInstruction(address: 8))
        precondition(wordImmediateAdd.registerValue(0) == 0)
        precondition(wordImmediateAdd.conditionFlags & X86_64ALU.carry != 0)
        precondition(wordImmediateAdd.conditionFlags & X86_64ALU.zero != 0)

        let wordImmediateLogicMemory = GuestMemory(size: 64)
        let wordImmediateLogicProgram = Data([
            0x66, 0xB8, 0x0F, 0x0F,
            0x66, 0x81, 0xE0, 0x0F, 0x00,
            0x66, 0x81, 0xF0, 0xFF, 0x00,
            0x66, 0x81, 0xC8, 0x00, 0xF0,
            0x0F, 0x0B
        ])
        precondition(wordImmediateLogicMemory.write(wordImmediateLogicProgram, offset: 0))
        let wordImmediateLogic = X86_64Interpreter(memory: wordImmediateLogicMemory)
        try wordImmediateLogic.reset(entryPoint: 0)
        let wordImmediateLogicExit = try wordImmediateLogic.run(maxInstructions: 5)
        precondition(wordImmediateLogicExit == .unsupportedInstruction(address: 19))
        precondition(wordImmediateLogic.registerValue(0) == 0xF0F0)
        precondition(wordImmediateLogic.conditionFlags & X86_64ALU.sign != 0)
        precondition(wordImmediateLogic.conditionFlags & X86_64ALU.carry == 0)
        precondition(wordImmediateLogic.conditionFlags & X86_64ALU.overflow == 0)

        let wordCompareMemory = GuestMemory(size: 64)
        let wordCompareProgram = Data([0x66, 0xB8, 0x34, 0x12, 0x66, 0x81, 0xF8, 0x34, 0x12, 0x0F, 0x0B])
        precondition(wordCompareMemory.write(wordCompareProgram, offset: 0))
        let wordCompare = X86_64Interpreter(memory: wordCompareMemory)
        try wordCompare.reset(entryPoint: 0)
        let wordCompareExit = try wordCompare.run(maxInstructions: 3)
        precondition(wordCompareExit == .unsupportedInstruction(address: 9))
        precondition(wordCompare.registerValue(0) == 0x1234)
        precondition(wordCompare.conditionFlags & X86_64ALU.zero != 0)
        precondition(wordCompare.conditionFlags & X86_64ALU.carry == 0)

        let unsupportedByteImmediateMemory = GuestMemory(size: 16)
        precondition(unsupportedByteImmediateMemory.write(Data([0x80, 0x15]), offset: 0))
        let unsupportedByteImmediate = X86_64Interpreter(memory: unsupportedByteImmediateMemory)
        try unsupportedByteImmediate.reset(entryPoint: 0)
        let unsupportedByteImmediateExit = try unsupportedByteImmediate.run(maxInstructions: 2)
        precondition(unsupportedByteImmediateExit == .unsupportedInstruction(address: 0))

        // Linux exit and exit_group expose the low eight bits of the status.
        let exitCases: [(syscall: UInt32, requested: UInt32, expected: Int32)] = [
            (60, 0, 0),
            (60, 7, 7),
            (60, 256, 0),
            (231, UInt32.max, 255)
        ]
        for exitCase in exitCases {
            let exitMemory = GuestMemory(size: 32)
            let syscallNumber = exitCase.syscall
            let requestedStatus = exitCase.requested
            let exitProgram: [UInt8] = [
                0xB8,
                UInt8(truncatingIfNeeded: syscallNumber),
                UInt8(truncatingIfNeeded: syscallNumber >> 8),
                UInt8(truncatingIfNeeded: syscallNumber >> 16),
                UInt8(truncatingIfNeeded: syscallNumber >> 24),
                0xBF,
                UInt8(truncatingIfNeeded: requestedStatus),
                UInt8(truncatingIfNeeded: requestedStatus >> 8),
                UInt8(truncatingIfNeeded: requestedStatus >> 16),
                UInt8(truncatingIfNeeded: requestedStatus >> 24),
                0x0F, 0x05
            ]
            precondition(exitMemory.write(Data(exitProgram), offset: 0))
            let exitInterpreter = X86_64Interpreter(memory: exitMemory)
            try exitInterpreter.reset(entryPoint: 0)
            let exitResult = try exitInterpreter.run(maxInstructions: 3)
            precondition(
                exitResult == .exited(exitCase.expected),
                "Linux syscall \(syscallNumber) returned \(exitResult), expected status \(exitCase.expected)"
            )
        }

        let syscallMemory = GuestMemory(size: 4 * 1024 * 1024)
        let syscallProgram: [UInt8] = [
            0xB8, 0x0C, 0x00, 0x00, 0x00,
            0xBF, 0x00, 0x20, 0x00, 0x00,
            0x0F, 0x05,
            0xB8, 0x0C, 0x00, 0x00, 0x00,
            0x31, 0xFF,
            0x0F, 0x05,
            0x0F, 0x0B
        ]
        precondition(
            syscallMemory.mapTransaction(offset: 0, length: 0x1000, permissions: 7, replaceExisting: false) == .success,
            "The syscall program page must be mapped writable before the test program is initialized."
        )
        precondition(syscallMemory.write(Data(syscallProgram), offset: 0))
        precondition(
            syscallMemory.protect(offset: 0, length: 0x1000, permissions: 5),
            "The syscall program page must be read/execute before guest instruction fetch."
        )
        let syscallInterpreter = X86_64Interpreter(memory: syscallMemory)
        try syscallInterpreter.reset(entryPoint: 0)
        try syscallInterpreter.configureLinuxProcess(programBreak: 0x1000, stackBase: 0x3F0000)
        let syscallExit = try syscallInterpreter.run(maxInstructions: 12)
        precondition(syscallExit == .unsupportedInstruction(address: 21))
        precondition(syscallInterpreter.registerValue(0) == 0x2000)
        precondition(syscallInterpreter.registerValue(1) == 21)
        precondition(syscallInterpreter.registerValue(11) == 0x46)

        let unameInterpreterMemory = GuestMemory(size: 0x2000)
        let unameInterpreterProgram: [UInt8] = [
            0xB8, 0x3F, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0xB8, 0x3C, 0x00, 0x00, 0x00,
            0xBF, 0x00, 0x00, 0x00, 0x00,
            0x0F, 0x05
        ]
        precondition(unameInterpreterMemory.write(Data(unameInterpreterProgram), offset: 0))
        let unameInterpreter = X86_64Interpreter(memory: unameInterpreterMemory)
        try unameInterpreter.reset(entryPoint: 0)
        let unameInterpreterExit = try unameInterpreter.run(maxInstructions: 6)
        precondition(unameInterpreterExit == .exited(0))
        let unameInterpreterBytes = [UInt8](unameInterpreterMemory.read(offset: 0x1000, length: 390)!)
        let unameInterpreterFields = stride(from: 0, to: 390, by: 65).map { offset -> String in
            let field = unameInterpreterBytes[offset..<(offset + 65)]
            let end = field.firstIndex(of: 0) ?? field.endIndex
            return String(decoding: field[..<end], as: UTF8.self)
        }
        precondition(unameInterpreterFields == ["Linux", "akatsubaki", "6.0.0-akatsubaki", "Kenran Buto", "x86_64", "localdomain"])

        let fsSegmentMemory = GuestMemory(size: 0x2000)
        let fsSegmentProgram: [UInt8] = [
            0xBF, 0x02, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0x64, 0xC6, 0x04, 0x25, 0x20, 0x00, 0x00, 0x00, 0x5A,
            0xBF, 0x03, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x80, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0x64, 0x8A, 0x04, 0x25, 0x20, 0x00, 0x00, 0x00,
            0xF4
        ]
        precondition(fsSegmentMemory.write(Data(fsSegmentProgram), offset: 0))
        let fsSegment = X86_64Interpreter(memory: fsSegmentMemory)
        try fsSegment.reset(entryPoint: 0)
        let fsSegmentExit = try fsSegment.run(maxInstructions: 11)
        precondition(fsSegmentExit == .halted)
        precondition(fsSegmentMemory.readByte(offset: 0x1020) == 0x5A)
        precondition(fsSegment.registerValue(0) == 0x5A)
        precondition(fsSegmentMemory.readUInt64(offset: 0x1080) == 0x1000)

        let gsSegmentMemory = GuestMemory(size: 0x2000)
        let gsSegmentProgram: [UInt8] = [
            0xBF, 0x01, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0x65, 0xC6, 0x04, 0x25, 0x20, 0x00, 0x00, 0x00, 0x5A,
            0xBF, 0x04, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x80, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0x65, 0x8A, 0x04, 0x25, 0x20, 0x00, 0x00, 0x00,
            0xF4
        ]
        precondition(gsSegmentMemory.write(Data(gsSegmentProgram), offset: 0))
        let gsSegment = X86_64Interpreter(memory: gsSegmentMemory)
        try gsSegment.reset(entryPoint: 0)
        let gsSegmentExit = try gsSegment.run(maxInstructions: 11)
        precondition(gsSegmentExit == .halted)
        precondition(gsSegmentMemory.readByte(offset: 0x1020) == 0x5A)
        precondition(gsSegment.registerValue(0) == 0x5A)
        precondition(gsSegmentMemory.readUInt64(offset: 0x1080) == 0x1000)

        let invalidGSBaseMemory = GuestMemory(size: 0x2000)
        let invalidGSBaseProgram: [UInt8] = [
            0xBF, 0x01, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0xF4
        ]
        precondition(invalidGSBaseMemory.write(Data(invalidGSBaseProgram), offset: 0))
        let invalidGSBase = X86_64Interpreter(memory: invalidGSBaseMemory)
        try invalidGSBase.reset(entryPoint: 0)
        let invalidGSBaseExit = try invalidGSBase.run(maxInstructions: 5)
        precondition(invalidGSBaseExit == .halted)
        precondition(invalidGSBase.registerValue(0) == UInt64(bitPattern: Int64(-22)))

        let invalidGSReadMemory = GuestMemory(size: 0x2000)
        let invalidGSReadProgram: [UInt8] = [
            0xBF, 0x04, 0x10, 0x00, 0x00,
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x9E, 0x00, 0x00, 0x00,
            0x0F, 0x05,
            0xF4
        ]
        precondition(invalidGSReadMemory.write(Data(invalidGSReadProgram), offset: 0))
        let invalidGSRead = X86_64Interpreter(memory: invalidGSReadMemory)
        try invalidGSRead.reset(entryPoint: 0)
        let invalidGSReadExit = try invalidGSRead.run(maxInstructions: 5)
        precondition(invalidGSReadExit == .halted)
        precondition(invalidGSRead.registerValue(0) == UInt64(bitPattern: Int64(-14)))

        let unsupportedMemory = GuestMemory(size: 4)
        precondition(unsupportedMemory.write(Data([0x0F, 0x0B]), offset: 0))
        let unsupported = X86_64Interpreter(memory: unsupportedMemory)
        try unsupported.reset(entryPoint: 0)
        let unsupportedExit = try unsupported.run(maxInstructions: 1)
        precondition(unsupportedExit == .unsupportedInstruction(address: 0))
        let windowMemory = GuestMemory(size: 64)
        precondition(windowMemory.write(Data([0x90, 0x90, 0xF4]), offset: 0x20))
        let windowInterpreter = X86_64Interpreter(memory: windowMemory)
        try windowInterpreter.reset(entryPoint: 0x20)
        let windowExit = try windowInterpreter.run(maxInstructions: 8)
        precondition(windowExit == .halted)
        if windowMemory.readPrefixCalls != 1 {
            print("Fetch-window diagnostic: reads=\\(windowMemory.readPrefixCalls), mutationGeneration=\\(windowMemory.mutationGeneration)")
        }
        precondition(windowMemory.readPrefixCalls == 1, "The three-instruction fetch window must be reused without another executable-prefix read; observed \\(windowMemory.readPrefixCalls) reads.")
        precondition(windowMemory.readByteCalls == 0)

        let boundaryMemory = GuestMemory(size: 8192)
        precondition(boundaryMemory.write(Data([0xB8, 0x78, 0x56, 0x34, 0x12, 0xF4]), offset: 4094))
        let boundaryInterpreter = X86_64Interpreter(memory: boundaryMemory)
        try boundaryInterpreter.reset(entryPoint: 4094)
        let boundaryExit = try boundaryInterpreter.run(maxInstructions: 4)
        precondition(boundaryExit == .halted)
        precondition(boundaryInterpreter.registerValue(0) == 0x12345678)

        let edgeMemory = GuestMemory(size: 4096)
        precondition(edgeMemory.write(Data([0x90]), offset: 4095))
        let edgeInterpreter = X86_64Interpreter(memory: edgeMemory)
        try edgeInterpreter.reset(entryPoint: 4095)
        let edgeExit = try edgeInterpreter.run(maxInstructions: 2)
        precondition(edgeExit == .memoryFault(address: 4096))
        precondition(edgeMemory.readExecuteByteCalls == 1)
        precondition(edgeMemory.readByteCalls == 0)

        let executeBoundaryMemory = GuestMemory(size: 8192)
        precondition(executeBoundaryMemory.write(Data([0xB8, 0x78]), offset: 4094))
        precondition(executeBoundaryMemory.write(Data([0x56, 0x34, 0x12]), offset: 4096))
        precondition(executeBoundaryMemory.setExecutable(false, offset: 4096, length: 4096))
        let executeBoundaryInterpreter = X86_64Interpreter(memory: executeBoundaryMemory)
        try executeBoundaryInterpreter.reset(entryPoint: 4094)
        let executeBoundaryExit = try executeBoundaryInterpreter.run(maxInstructions: 1)
        precondition(executeBoundaryExit == .memoryFault(address: 4096))
        precondition(executeBoundaryMemory.readExecuteByteCalls == 1)
        precondition(executeBoundaryMemory.readByteCalls == 0)

        let executeBoundary64Memory = GuestMemory(size: 8192)
        precondition(executeBoundary64Memory.write(Data([
            0x48, 0xB8, 0x11, 0x22, 0x33, 0x44
        ]), offset: 4090))
        precondition(executeBoundary64Memory.write(Data([
            0x55, 0x66, 0x77, 0x88
        ]), offset: 4096))
        precondition(executeBoundary64Memory.setExecutable(false, offset: 4096, length: 4096))
        let executeBoundary64Interpreter = X86_64Interpreter(memory: executeBoundary64Memory)
        try executeBoundary64Interpreter.reset(entryPoint: 4090)
        let executeBoundary64Exit = try executeBoundary64Interpreter.run(maxInstructions: 1)
        precondition(executeBoundary64Exit == .memoryFault(address: 4096))
        precondition(executeBoundary64Memory.readExecuteByteCalls == 1)
        precondition(executeBoundary64Memory.readByteCalls == 0)

        let selfModifyingMemory = GuestMemory(size: 64)
        precondition(selfModifyingMemory.write(Data([
            0xB8, 0xF4, 0x00, 0x00, 0x00,
            0x89, 0x05, 0x00, 0x00, 0x00, 0x00,
            0x90, 0xF4
        ]), offset: 0))
        let selfModifyingInterpreter = X86_64Interpreter(memory: selfModifyingMemory)
        try selfModifyingInterpreter.reset(entryPoint: 0)
        let selfModifyingExit = try selfModifyingInterpreter.run(maxInstructions: 8)
        precondition(selfModifyingExit == .halted)
        precondition(selfModifyingMemory.readByte(offset: 11) == 0xF4)
        precondition(selfModifyingMemory.readPrefixCalls == 2, "The self-modifying store must invalidate the cached fetch window exactly once.")

        let zeroExtendMemory = GuestMemory(size: 256)
        precondition(zeroExtendMemory.write(Data([0x0F, 0xB7, 0x05, 0x79, 0x00, 0x00, 0x00, 0xF4]), offset: 0))
        precondition(zeroExtendMemory.write(Data([0xFF, 0x80]), offset: 0x80))
        let zeroExtend = X86_64Interpreter(memory: zeroExtendMemory)
        try zeroExtend.reset(entryPoint: 0)
        let zeroExtendExit = try zeroExtend.run(maxInstructions: 4)
        precondition(zeroExtendExit == .halted)
        precondition(zeroExtend.registerValue(0) == 0x80FF)
        precondition(zeroExtendMemory.readUInt16Calls == 1)
        precondition(zeroExtendMemory.readByteCalls == 0)

        let signExtendMemory = GuestMemory(size: 256)
        precondition(signExtendMemory.write(Data([0x48, 0x0F, 0xBF, 0x05, 0x78, 0x00, 0x00, 0x00, 0xF4]), offset: 0))
        precondition(signExtendMemory.write(Data([0xFF, 0x80]), offset: 0x80))
        let signExtend = X86_64Interpreter(memory: signExtendMemory)
        try signExtend.reset(entryPoint: 0)
        let signExtendExit = try signExtend.run(maxInstructions: 4)
        precondition(signExtendExit == .halted)
        precondition(signExtend.registerValue(0) == 0xFFFFFFFFFFFF80FF)
        precondition(signExtendMemory.readUInt16Calls == 1)
        precondition(signExtendMemory.readByteCalls == 0)

        let wordBoundaryMemory = GuestMemory(size: 256)
        precondition(wordBoundaryMemory.write(Data([0x0F, 0xB7, 0x05, 0xF8, 0x00, 0x00, 0x00]), offset: 0))
        precondition(wordBoundaryMemory.writeByte(0xA5, offset: 255))
        let wordBoundary = X86_64Interpreter(memory: wordBoundaryMemory)
        try wordBoundary.reset(entryPoint: 0)
        let wordBoundaryExit = try wordBoundary.run(maxInstructions: 1)
        precondition(wordBoundaryExit == .memoryFault(address: 255))
        precondition(wordBoundaryMemory.readUInt16Calls == 1)
        precondition(wordBoundaryMemory.readByteCalls == 0)

        let truncatedByteIncMemory = GuestMemory(size: 2)
        precondition(truncatedByteIncMemory.write(Data([0xFE, 0x04]), offset: 0))
        let truncatedByteInc = X86_64Interpreter(memory: truncatedByteIncMemory)
        try truncatedByteInc.reset(entryPoint: 0)
        let truncatedByteIncExit = try truncatedByteInc.run(maxInstructions: 1)
        precondition(truncatedByteIncExit == .memoryFault(address: 2))

        let truncatedMultiByteNopMemory = GuestMemory(size: 3)
        precondition(truncatedMultiByteNopMemory.write(Data([0x0F, 0x1F, 0x44]), offset: 0))
        let truncatedMultiByteNop = X86_64Interpreter(memory: truncatedMultiByteNopMemory)
        try truncatedMultiByteNop.reset(entryPoint: 0)
        let truncatedMultiByteNopExit = try truncatedMultiByteNop.run(maxInstructions: 1)
        precondition(truncatedMultiByteNopExit == .memoryFault(address: 3))

        let byteFlagMemory = GuestMemory(size: 64)
        precondition(byteFlagMemory.write(Data([
            0xB0, 0x80, 0xF6, 0xC0, 0x80, 0x0F, 0x98, 0xC3,
            0xFE, 0xC3, 0xFE, 0xCB, 0xF4
        ]), offset: 0))
        let byteFlagInterpreter = X86_64Interpreter(memory: byteFlagMemory)
        try byteFlagInterpreter.reset(entryPoint: 0)
        let byteFlagExit = try byteFlagInterpreter.run(maxInstructions: 12)
        precondition(byteFlagExit == .halted)
        precondition(byteFlagInterpreter.registerValue(3) == 1)

        let conditionalMoveMemory = GuestMemory(size: 64)
        precondition(conditionalMoveMemory.write(Data([
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0x83, 0xF8, 0x05,
            0xB9, 0x02, 0x00, 0x00, 0x00,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0x0F, 0x44, 0xD9, 0xF4
        ]), offset: 0))
        let conditionalMove = X86_64Interpreter(memory: conditionalMoveMemory)
        try conditionalMove.reset(entryPoint: 0)
        let conditionalMoveExit = try conditionalMove.run(maxInstructions: 12)
        precondition(conditionalMoveExit == .halted)
        precondition(conditionalMove.registerValue(3) == 2)

        let bitScanForwardMemory = GuestMemory(size: 64)
        precondition(bitScanForwardMemory.write(Data([
            0xBB, 0x80, 0x00, 0x00, 0x00,
            0x0F, 0xBC, 0xC3,
            0xF4
        ]), offset: 0))
        let bitScanForward = X86_64Interpreter(memory: bitScanForwardMemory)
        try bitScanForward.reset(entryPoint: 0)
        let bitScanForwardExit = try bitScanForward.run(maxInstructions: 3)
        precondition(bitScanForwardExit == .halted)
        precondition(bitScanForward.registerValue(0) == 7)
        precondition(bitScanForward.conditionFlags & X86_64ALU.zero == 0)

        let bitScanReverseMemory = GuestMemory(size: 64)
        precondition(bitScanReverseMemory.write(Data([
            0xBB, 0x00, 0x00, 0x00, 0x80,
            0x0F, 0xBD, 0xC3,
            0xF4
        ]), offset: 0))
        let bitScanReverse = X86_64Interpreter(memory: bitScanReverseMemory)
        try bitScanReverse.reset(entryPoint: 0)
        let bitScanReverseExit = try bitScanReverse.run(maxInstructions: 3)
        precondition(bitScanReverseExit == .halted)
        precondition(bitScanReverse.registerValue(0) == 31)
        precondition(bitScanReverse.conditionFlags & X86_64ALU.zero == 0)

        let bitScanZeroMemory = GuestMemory(size: 64)
        precondition(bitScanZeroMemory.write(Data([
            0xB8, 0x34, 0x12, 0x00, 0x00,
            0xBB, 0x00, 0x00, 0x00, 0x00,
            0x0F, 0xBC, 0xC3,
            0xF4
        ]), offset: 0))
        let bitScanZero = X86_64Interpreter(memory: bitScanZeroMemory)
        try bitScanZero.reset(entryPoint: 0)
        let bitScanZeroExit = try bitScanZero.run(maxInstructions: 4)
        precondition(bitScanZeroExit == .halted)
        precondition(bitScanZero.registerValue(0) == 0x1234)
        precondition(bitScanZero.conditionFlags & X86_64ALU.zero != 0)

        let bitScan16Memory = GuestMemory(size: 64)
        precondition(bitScan16Memory.write(Data([
            0xB8, 0x78, 0x56, 0x34, 0x12,
            0xBB, 0x00, 0x80, 0x00, 0x00,
            0x66, 0x0F, 0xBC, 0xC3,
            0xF4
        ]), offset: 0))
        let bitScan16 = X86_64Interpreter(memory: bitScan16Memory)
        try bitScan16.reset(entryPoint: 0)
        let bitScan16Exit = try bitScan16.run(maxInstructions: 4)
        precondition(bitScan16Exit == .halted)
        precondition(bitScan16.registerValue(0) == 0x1234000F)

        let bitScan64Memory = GuestMemory(size: 64)
        precondition(bitScan64Memory.write(Data([
            0x48, 0xBB, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
            0x48, 0x0F, 0xBD, 0xC3,
            0xF4
        ]), offset: 0))
        let bitScan64 = X86_64Interpreter(memory: bitScan64Memory)
        try bitScan64.reset(entryPoint: 0)
        let bitScan64Exit = try bitScan64.run(maxInstructions: 3)
        precondition(bitScan64Exit == .halted)
        precondition(bitScan64.registerValue(0) == 63)

        let bitScanExtendedRegistersMemory = GuestMemory(size: 64)
        precondition(bitScanExtendedRegistersMemory.write(Data([
            0x49, 0xB9, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x4D, 0x0F, 0xBC, 0xC1,
            0xF4
        ]), offset: 0))
        let bitScanExtendedRegisters = X86_64Interpreter(memory: bitScanExtendedRegistersMemory)
        try bitScanExtendedRegisters.reset(entryPoint: 0)
        let bitScanExtendedRegistersExit = try bitScanExtendedRegisters.run(maxInstructions: 3)
        precondition(bitScanExtendedRegistersExit == .halted)
        precondition(bitScanExtendedRegisters.registerValue(8) == 0)
        precondition(bitScanExtendedRegisters.conditionFlags & X86_64ALU.zero == 0)

        let (bitTestRegister, bitTestRegisterExit) = try runProgram([
            0xB8, 0x80, 0x00, 0x00, 0x00, 0xB9, 0x07, 0x00, 0x00, 0x00,
            0x0F, 0xA3, 0xC8, 0xF4
        ])
        precondition(bitTestRegisterExit == .halted)
        precondition(bitTestRegister.registerValue(0) == 0x80)
        precondition(bitTestRegister.conditionFlags & X86_64ALU.carry != 0)

        let (bitSetRegister, bitSetRegisterExit) = try runProgram([
            0xB8, 0x00, 0x00, 0x00, 0x00, 0xB9, 0x05, 0x00, 0x00, 0x00,
            0x0F, 0xAB, 0xC8, 0xF4
        ])
        precondition(bitSetRegisterExit == .halted)
        precondition(bitSetRegister.registerValue(0) == 0x20)
        precondition(bitSetRegister.conditionFlags & X86_64ALU.carry == 0)

        let (bitResetRegister, bitResetRegisterExit) = try runProgram([
            0xB8, 0xFF, 0x00, 0x00, 0x00, 0xB9, 0x03, 0x00, 0x00, 0x00,
            0x0F, 0xB3, 0xC8, 0xF4
        ])
        precondition(bitResetRegisterExit == .halted)
        precondition(bitResetRegister.registerValue(0) == 0xF7)
        precondition(bitResetRegister.conditionFlags & X86_64ALU.carry != 0)

        let (bitComplementRegister, bitComplementRegisterExit) = try runProgram([
            0xB8, 0x10, 0x00, 0x00, 0x00, 0xB9, 0x04, 0x00, 0x00, 0x00,
            0x0F, 0xBB, 0xC8, 0xF4
        ])
        precondition(bitComplementRegisterExit == .halted)
        precondition(bitComplementRegister.registerValue(0) == 0)
        precondition(bitComplementRegister.conditionFlags & X86_64ALU.carry != 0)

        let (bitTestImmediate, bitTestImmediateExit) = try runProgram([
            0xB8, 0x80, 0x00, 0x00, 0x00, 0x0F, 0xBA, 0xE0, 0x07, 0xF4
        ])
        precondition(bitTestImmediateExit == .halted)
        precondition(bitTestImmediate.registerValue(0) == 0x80)
        precondition(bitTestImmediate.conditionFlags & X86_64ALU.carry != 0)

        let (bitSetImmediate, bitSetImmediateExit) = try runProgram([
            0xB8, 0x00, 0x00, 0x00, 0x00, 0x0F, 0xBA, 0xE8, 0x05, 0xF4
        ])
        precondition(bitSetImmediateExit == .halted)
        precondition(bitSetImmediate.registerValue(0) == 0x20)
        precondition(bitSetImmediate.conditionFlags & X86_64ALU.carry == 0)

        let (bitResetImmediate, bitResetImmediateExit) = try runProgram([
            0xB8, 0xFF, 0x00, 0x00, 0x00, 0x0F, 0xBA, 0xF0, 0x03, 0xF4
        ])
        precondition(bitResetImmediateExit == .halted)
        precondition(bitResetImmediate.registerValue(0) == 0xF7)
        precondition(bitResetImmediate.conditionFlags & X86_64ALU.carry != 0)

        let (bitComplementImmediate, bitComplementImmediateExit) = try runProgram([
            0xB8, 0x10, 0x00, 0x00, 0x00, 0x0F, 0xBA, 0xF8, 0x04, 0xF4
        ])
        precondition(bitComplementImmediateExit == .halted)
        precondition(bitComplementImmediate.registerValue(0) == 0)
        precondition(bitComplementImmediate.conditionFlags & X86_64ALU.carry != 0)

        let (bitTestMemoryPositive, bitTestMemoryPositiveExit) = try runProgram([
            0xB8, 0x20, 0x00, 0x00, 0x00, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x89, 0x58, 0x04, 0xB9, 0x20, 0x00, 0x00, 0x00,
            0x0F, 0xA3, 0x08, 0xF4
        ])
        precondition(bitTestMemoryPositiveExit == .halted)
        precondition(bitTestMemoryPositive.conditionFlags & X86_64ALU.carry != 0)

        let (bitTestMemoryNegative, bitTestMemoryNegativeExit) = try runProgram([
            0xB8, 0x28, 0x00, 0x00, 0x00, 0xBB, 0x00, 0x00, 0x00, 0x80,
            0x89, 0x58, 0xFC, 0xB9, 0xFF, 0xFF, 0xFF, 0xFF,
            0x0F, 0xA3, 0x08, 0xF4
        ])
        precondition(bitTestMemoryNegativeExit == .halted)
        precondition(bitTestMemoryNegative.conditionFlags & X86_64ALU.carry != 0)

        let (bitTestMemoryImmediate, bitTestMemoryImmediateExit) = try runProgram([
            0xB8, 0x20, 0x00, 0x00, 0x00, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x89, 0x58, 0x04, 0x0F, 0xBA, 0x20, 0x20, 0xF4
        ])
        precondition(bitTestMemoryImmediateExit == .halted)
        precondition(bitTestMemoryImmediate.conditionFlags & X86_64ALU.carry != 0)

        let (bitTestMemory16, bitTestMemory16Exit) = try runProgram([
            0xB8, 0x20, 0x00, 0x00, 0x00, 0xBB, 0x01, 0x00, 0x00, 0x00,
            0x66, 0x89, 0x58, 0x02, 0xB9, 0x10, 0x00, 0x00, 0x00,
            0x66, 0x0F, 0xA3, 0x08, 0xF4
        ])
        precondition(bitTestMemory16Exit == .halted)
        precondition(bitTestMemory16.conditionFlags & X86_64ALU.carry != 0)

        let multiByteNopMemory = GuestMemory(size: 64)
        precondition(multiByteNopMemory.write(Data([0x0F, 0x1F, 0x44, 0x00, 0x00, 0xF4]), offset: 0))
        let multiByteNop = X86_64Interpreter(memory: multiByteNopMemory)
        try multiByteNop.reset(entryPoint: 0)
        let multiByteNopExit = try multiByteNop.run(maxInstructions: 4)
        precondition(multiByteNopExit == .halted)

        // ENDBR64 is a CET landing pad and has no guest-visible side effects.
        let endbr64Memory = GuestMemory(size: 64)
        precondition(endbr64Memory.write(Data([
            0x31, 0xC0,
            0xF3, 0x0F, 0x1E, 0xFA,
            0x74, 0x05,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00,
            0xF4
        ]), offset: 0))
        let endbr64 = X86_64Interpreter(memory: endbr64Memory)
        try endbr64.reset(entryPoint: 0)
        let endbr64Exit = try endbr64.run(maxInstructions: 5)
        precondition(endbr64Exit == .halted)
        precondition(endbr64.registerValue(3) == 2)

        let malformedEndbr64Memory = GuestMemory(size: 16)
        precondition(malformedEndbr64Memory.write(Data([0xF3, 0x0F, 0x1E, 0xFB]), offset: 0))
        let malformedEndbr64 = X86_64Interpreter(memory: malformedEndbr64Memory)
        try malformedEndbr64.reset(entryPoint: 0)
        let malformedEndbr64Exit = try malformedEndbr64.run(maxInstructions: 1)
        precondition(malformedEndbr64Exit == .unsupportedInstruction(address: 0))

        let truncatedEndbr64Memory = GuestMemory(size: 3)
        precondition(truncatedEndbr64Memory.write(Data([0xF3, 0x0F, 0x1E]), offset: 0))
        let truncatedEndbr64 = X86_64Interpreter(memory: truncatedEndbr64Memory)
        try truncatedEndbr64.reset(entryPoint: 0)
        let truncatedEndbr64Exit = try truncatedEndbr64.run(maxInstructions: 1)
        precondition(truncatedEndbr64Exit == .memoryFault(address: 3))

        // Exactly 15 bytes (14 redundant REX prefixes plus NOP) remain legal.
        let legal15ByteMemory = GuestMemory(size: 32)
        let legal15ByteProgram = [UInt8](repeating: 0x48, count: 14) + [0x90, 0xF4]
        precondition(legal15ByteMemory.write(Data(legal15ByteProgram), offset: 0))
        let legal15Byte = X86_64Interpreter(memory: legal15ByteMemory)
        try legal15Byte.reset(entryPoint: 0)
        let legal15ByteExit = try legal15Byte.run(maxInstructions: 2)
        precondition(legal15ByteExit == .halted)
        precondition(legal15Byte.instructionCount == 2)

        // The architectural 15-byte limit includes immediate bytes, not only prefixes.
        let overlongImmediateMemory = GuestMemory(size: 64)
        let overlongImmediateProgram = [UInt8](repeating: 0x48, count: 14)
            + [0xB8] + [UInt8](repeating: 0, count: 8)
        precondition(overlongImmediateMemory.write(Data(overlongImmediateProgram), offset: 0))
        let overlongImmediate = X86_64Interpreter(memory: overlongImmediateMemory)
        try overlongImmediate.reset(entryPoint: 0)
        let overlongImmediateExit = try overlongImmediate.run(maxInstructions: 1)
        precondition(overlongImmediateExit == .unsupportedInstruction(address: 0))
        precondition(overlongImmediate.instructionPointer == 0)

        // A ModRM/SIB displacement that crosses byte 15 must side-exit, not fault.
        let overlongSIBMemory = GuestMemory(size: 64)
        let overlongSIBProgram = [UInt8](repeating: 0x48, count: 11)
            + [0x8B, 0x04, 0x25, 0, 0, 0, 0]
        precondition(overlongSIBMemory.write(Data(overlongSIBProgram), offset: 0))
        let overlongSIB = X86_64Interpreter(memory: overlongSIBMemory)
        try overlongSIB.reset(entryPoint: 0)
        let overlongSIBExit = try overlongSIB.run(maxInstructions: 1)
        precondition(overlongSIBExit == .unsupportedInstruction(address: 0))
        precondition(overlongSIB.instructionPointer == 0)

        // Trailing immediate fetches are subject to the same whole-instruction bound.
        let overlongTrailingImmediateMemory = GuestMemory(size: 64)
        let overlongTrailingImmediateProgram = [UInt8](repeating: 0x48, count: 11)
            + [0xC7, 0xC0, 1, 0, 0, 0]
        precondition(overlongTrailingImmediateMemory.write(Data(overlongTrailingImmediateProgram), offset: 0))
        let overlongTrailingImmediate = X86_64Interpreter(memory: overlongTrailingImmediateMemory)
        try overlongTrailingImmediate.reset(entryPoint: 0)
        let overlongTrailingImmediateExit = try overlongTrailingImmediate.run(maxInstructions: 1)
        precondition(overlongTrailingImmediateExit == .unsupportedInstruction(address: 0))
        precondition(overlongTrailingImmediate.instructionPointer == 0)

        // ENDBR64 without its mandatory F3 prefix is not the landing-pad opcode.
        let unprefixedEndbr64Memory = GuestMemory(size: 16)
        precondition(unprefixedEndbr64Memory.write(Data([0x0F, 0x1E, 0xFA]), offset: 0))
        let unprefixedEndbr64 = X86_64Interpreter(memory: unprefixedEndbr64Memory)
        try unprefixedEndbr64.reset(entryPoint: 0)
        let unprefixedEndbr64Exit = try unprefixedEndbr64.run(maxInstructions: 1)
        precondition(unprefixedEndbr64Exit == .unsupportedInstruction(address: 0))
        precondition(unprefixedEndbr64.instructionPointer == 0)

        // REP/REPNE are ignored on SYSCALL; both prefixed encodings still execute.
        let prefixedSyscallMemory = GuestMemory(size: 16)
        precondition(prefixedSyscallMemory.write(
            Data([0xB8, 0x27, 0x00, 0x00, 0x00, 0xF3, 0x0F, 0x05]),
            offset: 0
        ))
        let prefixedSyscall = X86_64Interpreter(memory: prefixedSyscallMemory)
        try prefixedSyscall.reset(entryPoint: 0)
        let prefixedSyscallExit = try prefixedSyscall.run(maxInstructions: 2)
        precondition(prefixedSyscallExit == .instructionLimit)
        precondition(prefixedSyscall.instructionPointer == 8)
        precondition((prefixedSyscall.registerValue(0) ?? 0) > 0)

        let prefixedSyscallF2Memory = GuestMemory(size: 16)
        precondition(prefixedSyscallF2Memory.write(
            Data([0xB8, 0x27, 0x00, 0x00, 0x00, 0xF2, 0x0F, 0x05]),
            offset: 0
        ))
        let prefixedSyscallF2 = X86_64Interpreter(memory: prefixedSyscallF2Memory)
        try prefixedSyscallF2.reset(entryPoint: 0)
        let prefixedSyscallF2Exit = try prefixedSyscallF2.run(maxInstructions: 2)
        precondition(prefixedSyscallF2Exit == .instructionLimit)
        precondition(prefixedSyscallF2.instructionPointer == 8)
        precondition((prefixedSyscallF2.registerValue(0) ?? 0) > 0)

        let shortParityMemory = GuestMemory(size: 64)
        precondition(shortParityMemory.write(Data([
            0x31, 0xC0, 0x7A, 0x05,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00, 0xF4
        ]), offset: 0))
        let shortParity = X86_64Interpreter(memory: shortParityMemory)
        try shortParity.reset(entryPoint: 0)
        let shortParityExit = try shortParity.run(maxInstructions: 8)
        precondition(shortParityExit == .halted)
        precondition(shortParity.registerValue(3) == 2)

        let nearParityMemory = GuestMemory(size: 64)
        precondition(nearParityMemory.write(Data([
            0x31, 0xC0, 0x0F, 0x8A, 0x05, 0x00, 0x00, 0x00,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00, 0xF4
        ]), offset: 0))
        let nearParity = X86_64Interpreter(memory: nearParityMemory)
        try nearParity.reset(entryPoint: 0)
        let nearParityExit = try nearParity.run(maxInstructions: 8)
        precondition(nearParityExit == .halted)
        precondition(nearParity.registerValue(3) == 2)

        for code in UInt8(0)...UInt8(15) {
            for combination in 0..<32 {
                var flags: UInt64 = 0
                if combination & 0x1 != 0 { flags |= X86_64ALU.carry }
                if combination & 0x2 != 0 { flags |= X86_64ALU.zero }
                if combination & 0x4 != 0 { flags |= X86_64ALU.sign }
                if combination & 0x8 != 0 { flags |= X86_64ALU.overflow }
                if combination & 0x10 != 0 { flags |= X86_64ALU.parity }
                let cf = combination & 0x1 != 0
                let zf = combination & 0x2 != 0
                let sf = combination & 0x4 != 0
                let of = combination & 0x8 != 0
                let pf = combination & 0x10 != 0
                let expected: Bool
                switch code {
                case 0x0: expected = of
                case 0x1: expected = !of
                case 0x2: expected = cf
                case 0x3: expected = !cf
                case 0x4: expected = zf
                case 0x5: expected = !zf
                case 0x6: expected = cf || zf
                case 0x7: expected = !cf && !zf
                case 0x8: expected = sf
                case 0x9: expected = !sf
                case 0xA: expected = pf
                case 0xB: expected = !pf
                case 0xC: expected = sf != of
                case 0xD: expected = sf == of
                case 0xE: expected = zf || (sf != of)
                case 0xF: expected = !zf && (sf == of)
                default: expected = false
                }
                precondition(X86_64ALU.condition(code, flags: flags) == expected)
            }
        }

        let accumulatorExchange32Memory = GuestMemory(size: 64)
        let accumulatorExchange32Program: [UInt8] = [
            0x48, 0xB8, 0x44, 0x33, 0x22, 0x11, 0xDD, 0xCC, 0xBB, 0xAA,
            0x49, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x55, 0x66, 0x77, 0x88,
            0x41, 0x90,
            0x0F, 0x0B
        ]
        precondition(accumulatorExchange32Memory.write(Data(accumulatorExchange32Program), offset: 0))
        let accumulatorExchange32 = X86_64Interpreter(memory: accumulatorExchange32Memory)
        try accumulatorExchange32.reset(entryPoint: 0)
        let accumulatorExchange32Exit = try accumulatorExchange32.run(maxInstructions: 4)
        precondition(accumulatorExchange32Exit == .unsupportedInstruction(address: 22))
        precondition(accumulatorExchange32.registerValue(0) == 0x55667788)
        precondition(accumulatorExchange32.registerValue(8) == 0x11223344)

        let accumulatorExchange64Memory = GuestMemory(size: 64)
        let accumulatorExchange64Program: [UInt8] = [
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x49, 0xB8, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x49, 0x90,
            0x0F, 0x0B
        ]
        precondition(accumulatorExchange64Memory.write(Data(accumulatorExchange64Program), offset: 0))
        let accumulatorExchange64 = X86_64Interpreter(memory: accumulatorExchange64Memory)
        try accumulatorExchange64.reset(entryPoint: 0)
        let accumulatorExchange64Exit = try accumulatorExchange64.run(maxInstructions: 4)
        precondition(accumulatorExchange64Exit == .unsupportedInstruction(address: 22))
        precondition(accumulatorExchange64.registerValue(0) == 0x8877665544332211)
        precondition(accumulatorExchange64.registerValue(8) == 0x1122334455667788)


        let registerStackMemory = GuestMemory(size: 128)
        precondition(registerStackMemory.write(Data([
            0xB8, 0x44, 0x33, 0x22, 0x11,
            0x50,
            0xB8, 0x00, 0x00, 0x00, 0x00,
            0x58, 0xF4
        ]), offset: 0))
        let registerStack = X86_64Interpreter(memory: registerStackMemory)
        try registerStack.reset(entryPoint: 0)
        let registerStackExit = try registerStack.run(maxInstructions: 5)
        precondition(registerStackExit == .halted)
        precondition(registerStack.registerValue(0) == 0x11223344)
        precondition(registerStack.registerValue(4) == 120)

        let extendedStackMemory = GuestMemory(size: 128)
        precondition(extendedStackMemory.write(Data([
            0x41, 0xB8, 0x11, 0x22, 0x33, 0x44,
            0x41, 0x50,
            0x41, 0xB8, 0x00, 0x00, 0x00, 0x00,
            0x41, 0x58, 0xF4
        ]), offset: 0))
        let extendedStack = X86_64Interpreter(memory: extendedStackMemory)
        try extendedStack.reset(entryPoint: 0)
        let extendedStackExit = try extendedStack.run(maxInstructions: 5)
        precondition(extendedStackExit == .halted)
        precondition(extendedStack.registerValue(8) == 0x44332211)
        precondition(extendedStack.registerValue(4) == 120)

        let immediateByteStackMemory = GuestMemory(size: 128)
        precondition(immediateByteStackMemory.write(Data([0x6A, 0x80, 0x58, 0xF4]), offset: 0))
        let immediateByteStack = X86_64Interpreter(memory: immediateByteStackMemory)
        try immediateByteStack.reset(entryPoint: 0)
        let immediateByteStackExit = try immediateByteStack.run(maxInstructions: 3)
        precondition(immediateByteStackExit == .halted)
        precondition(immediateByteStack.registerValue(0) == 0xFFFFFFFFFFFFFF80)

        let immediateDwordStackMemory = GuestMemory(size: 128)
        precondition(immediateDwordStackMemory.write(Data([0x68, 0x00, 0x00, 0x00, 0x80, 0x58, 0xF4]), offset: 0))
        let immediateDwordStack = X86_64Interpreter(memory: immediateDwordStackMemory)
        try immediateDwordStack.reset(entryPoint: 0)
        let immediateDwordStackExit = try immediateDwordStack.run(maxInstructions: 3)
        precondition(immediateDwordStackExit == .halted)
        precondition(immediateDwordStack.registerValue(0) == 0xFFFFFFFF80000000)

        let pushStackPointerMemory = GuestMemory(size: 128)
        precondition(pushStackPointerMemory.write(Data([0x54, 0xF4]), offset: 0))
        let pushStackPointer = X86_64Interpreter(memory: pushStackPointerMemory)
        try pushStackPointer.reset(entryPoint: 0)
        let pushStackPointerExit = try pushStackPointer.run(maxInstructions: 2)
        precondition(pushStackPointerExit == .halted)
        precondition(pushStackPointer.registerValue(4) == 112)
        precondition(pushStackPointerMemory.readUInt64(offset: 112) == 120)

        let popStackPointerMemory = GuestMemory(size: 128)
        precondition(popStackPointerMemory.write(Data([0x5C, 0xF4]), offset: 0))
        precondition(popStackPointerMemory.writeUInt64(64, offset: 120))
        let popStackPointer = X86_64Interpreter(memory: popStackPointerMemory)
        try popStackPointer.reset(entryPoint: 0)
        let popStackPointerExit = try popStackPointer.run(maxInstructions: 2)
        precondition(popStackPointerExit == .halted)
        precondition(popStackPointer.registerValue(4) == 64)

        let stackUnderflowMemory = GuestMemory(size: 8)
        precondition(stackUnderflowMemory.write(Data([0x50]), offset: 0))
        let stackUnderflow = X86_64Interpreter(memory: stackUnderflowMemory)
        try stackUnderflow.reset(entryPoint: 0)
        let stackUnderflowExit = try stackUnderflow.run(maxInstructions: 1)
        precondition(stackUnderflowExit == .memoryFault(address: 0))
        precondition(stackUnderflow.registerValue(4) == 0)

        let callStackFaultMemory = GuestMemory(size: 64)
        let callStackFaultProgram: [UInt8] = [
            0x48, 0xBC, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xE8, 0x00, 0x00, 0x00, 0x00
        ]
        precondition(callStackFaultMemory.write(Data(callStackFaultProgram), offset: 0))
        let callStackFault = X86_64Interpreter(memory: callStackFaultMemory)
        try callStackFault.reset(entryPoint: 0)
        let callStackFaultExit = try callStackFault.run(maxInstructions: 2)
        precondition(callStackFaultExit == .memoryFault(address: UInt64.max - 8))
        precondition(callStackFault.registerValue(4) == UInt64.max)


        let relativeCallFaultMemory = GuestMemory(size: 64)
        let relativeCallFaultProgram: [UInt8] = [
            0x48, 0xBC, 0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xE8, 0x00, 0x00, 0x00, 0x00
        ]
        precondition(relativeCallFaultMemory.write(Data(relativeCallFaultProgram), offset: 0))
        let relativeCallFault = X86_64Interpreter(memory: relativeCallFaultMemory)
        try relativeCallFault.reset(entryPoint: 0)
        let relativeCallFaultExit = try relativeCallFault.run(maxInstructions: 2)
        precondition(relativeCallFaultExit == .memoryFault(address: 64))
        precondition(relativeCallFault.registerValue(4) == 72)

        let indirectCallFaultMemory = GuestMemory(size: 64)
        let indirectCallFaultProgram: [UInt8] = [
            0x48, 0xBC, 0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB8, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xFF, 0xD0
        ]
        precondition(indirectCallFaultMemory.write(Data(indirectCallFaultProgram), offset: 0))
        let indirectCallFault = X86_64Interpreter(memory: indirectCallFaultMemory)
        try indirectCallFault.reset(entryPoint: 0)
        let indirectCallFaultExit = try indirectCallFault.run(maxInstructions: 3)
        precondition(indirectCallFaultExit == .memoryFault(address: 64))
        precondition(indirectCallFault.registerValue(4) == 72)

        let indirectPushFaultMemory = GuestMemory(size: 64)
        let indirectPushFaultProgram: [UInt8] = [
            0x48, 0xBC, 0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xB8, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xFF, 0xF0
        ]
        precondition(indirectPushFaultMemory.write(Data(indirectPushFaultProgram), offset: 0))
        let indirectPushFault = X86_64Interpreter(memory: indirectPushFaultMemory)
        try indirectPushFault.reset(entryPoint: 0)
        let indirectPushFaultExit = try indirectPushFault.run(maxInstructions: 3)
        precondition(indirectPushFaultExit == .memoryFault(address: 64))
        precondition(indirectPushFault.registerValue(4) == 72)

        let leaveFaultMemory = GuestMemory(size: 64)
        precondition(leaveFaultMemory.write(Data([
            0x48, 0xBD, 0x48, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xC9
        ]), offset: 0))
        let leaveFault = X86_64Interpreter(memory: leaveFaultMemory)
        try leaveFault.reset(entryPoint: 0)
        let leaveFaultExit = try leaveFault.run(maxInstructions: 2)
        precondition(leaveFaultExit == .memoryFault(address: 72))
        precondition(leaveFault.registerValue(4) == 56)
        precondition(leaveFault.registerValue(5) == 72)

#if KENRAN_BUTO_AOT_TESTS
        precondition(MemoryLayout<KenranButoAOTGuestState>.size == 96)
        precondition(MemoryLayout<KenranButoAOTMemoryCallbacks>.size == 32)
        let callbackMemory = GuestMemory(size: 4096)
        precondition(callbackMemory.write(Data([0x11,0x22,0x33,0x44]), offset: 128))
        var callbacks = KenranButoAOTExecutor.makeMemoryCallbacks(for: callbackMemory)
        var callbackRegisters = [UInt64](repeating: 0, count: 16)
        var callbackState = KenranButoAOTGuestState()
        let stateReady = callbackRegisters.withUnsafeMutableBufferPointer { regs in
            withUnsafePointer(to: &callbacks) { cb in
                iSteamAOTGuestStateInitialize(&callbackState, regs.baseAddress, 0x1000, 0x202, 0, 0, cb, 16)
            }
        }
        precondition(stateReady && iSteamAOTGuestStateIsValid(&callbackState))
        var bytes = [UInt8](repeating: 0, count: 4)
        let readOK = bytes.withUnsafeMutableBufferPointer { p in
            iSteamAOTGuestMemoryRead(&callbackState, 128, UnsafeMutableRawPointer(p.baseAddress!), p.count)
        }
        precondition(readOK && bytes == [0x11,0x22,0x33,0x44])
        let replacement:[UInt8] = [0xAA,0xBB,0xCC,0xDD]
        let writeOK = replacement.withUnsafeBufferPointer { p in
            iSteamAOTGuestMemoryWrite(&callbackState, 132, UnsafeRawPointer(p.baseAddress!), p.count)
        }
        precondition(writeOK)
        var faultByte: UInt8 = 0
        let faultOK = withUnsafeMutablePointer(to: &faultByte) { p in
            iSteamAOTGuestMemoryRead(&callbackState, 4096, UnsafeMutableRawPointer(p), 1)
        }
        precondition(!faultOK && callbackState.exit_reason == 7)
        precondition(callbackState.exit_address == 4096 && callbackState.exit_rip == 0x1000)

        if iSteamAOTExecutableMemoryIsAvailable() {
            let program = Data([0xB8,0x01,0,0,0,0xBB,0x02,0,0,0,0x01,0xD8,0xF4])
            let hybridMemory = GuestMemory(size: 8192)
            precondition(hybridMemory.write(program, offset: 0x1000))
            let executor = KenranButoAOTExecutor()
            // Byte-immediate MOV lowering uses x16 as a scratch register.
            // Reload the guest-register pointer from the preserved x17 state pointer
            // before spilling registers, and compare every register with its seed.
            let byteImmediateProgram = Data([
                0xB0, 0x7F,             // mov al, 0x7f
                0xB4, 0x42,             // mov ah, 0x42
                0x41, 0xB0, 0x99,       // mov r8b, 0x99
                0x0F, 0x0B              // ud2: exact interpreter side exit
            ])
            var byteImmediateRegisters = (0..<16).map { UInt64($0) + 0x1000 }
            byteImmediateRegisters[0] = 0x1122334455667788
            byteImmediateRegisters[8] = 0xAABBCCDDEEFF0011
            let byteImmediateResult = executor.execute(
                guestCode: byteImmediateProgram,
                registers: &byteImmediateRegisters,
                rip: 0x1800, rflags: 0x202, fsBase: 0, gsBase: 0,
                memory: hybridMemory, maximumInstructions: 8
            )
            precondition(byteImmediateResult != nil &&
                         byteImmediateResult!.guestBytesConsumed == 7)
            precondition(byteImmediateResult!.instructionCount == 3 &&
                         byteImmediateResult!.exitRip == 0x1807)
            precondition(byteImmediateResult!.exitReason == .unsupportedInstruction)
            precondition(byteImmediateRegisters[0] == 0x112233445566427F)
            precondition(byteImmediateRegisters[8] == 0xAABBCCDDEEFF0099)
            for index in 1..<16 where index != 8 {
                precondition(byteImmediateRegisters[index] == UInt64(index) + 0x1000)
            }
            var regs = [UInt64](repeating: 0, count: 16)
            let sideExit = executor.execute(guestCode: program, registers: &regs, rip: 0x1000,
                rflags: 0x202, fsBase: 0, gsBase: 0, memory: hybridMemory, maximumInstructions: 8)
            precondition(sideExit != nil && sideExit!.guestBytesConsumed == 10)
            precondition(sideExit!.instructionCount == 2 && sideExit!.exitRip == 0x100A)
            precondition(sideExit!.exitReason == .unsupportedInstruction)
            precondition(regs[0] == 1 && regs[3] == 2)


            // Exercise all sixteen CMOVcc predicates against an independent x86
            // condition evaluator while executing the emitted ARM64 blocks.
            func cmovConditionHolds(_ condition: UInt8, flags: UInt64) -> Bool {
                let carry = flags & 0x01 != 0
                let parity = flags & 0x04 != 0
                let zero = flags & 0x40 != 0
                let sign = flags & 0x80 != 0
                let overflow = flags & 0x800 != 0
                switch condition {
                case 0x0: return overflow
                case 0x1: return !overflow
                case 0x2: return carry
                case 0x3: return !carry
                case 0x4: return zero
                case 0x5: return !zero
                case 0x6: return carry || zero
                case 0x7: return !carry && !zero
                case 0x8: return sign
                case 0x9: return !sign
                case 0xA: return parity
                case 0xB: return !parity
                case 0xC: return sign != overflow
                case 0xD: return sign == overflow
                case 0xE: return zero || (sign != overflow)
                case 0xF: return !zero && (sign == overflow)
                default: return false
                }
            }
            let cmovFlagVectors: [UInt64] = [0x002, 0x087, 0x042, 0x802, 0x8C3, 0x886]
            let cmovDestination: UInt64 = 0x1122334455667788
            let cmovSource: UInt64 = 0xAABBCCDDEEFF0011
            for condition in UInt8(0)...UInt8(15) {
                let cmovCode = Data([0x48, 0x0F, UInt8(0x40) &+ condition, 0xC1, 0x0F, 0x0B]) // REX.W: 64-bit CMOVcc
                for flags in cmovFlagVectors {
                    var registers = (0..<16).map { UInt64($0) + 0x1000 }
                    registers[0] = cmovDestination
                    registers[1] = cmovSource
                    let original = registers
                    let result = executor.execute(
                        guestCode: cmovCode, registers: &registers,
                        rip: 0x1800, rflags: flags, fsBase: 0, gsBase: 0,
                        memory: hybridMemory, maximumInstructions: 8
                    )
                    precondition(result != nil)
                    precondition(result!.guestBytesConsumed == 4 && result!.instructionCount == 1)
                    precondition(result!.exitRip == 0x1804)
                    precondition(result!.exitReason == .unsupportedInstruction)
                    let expected = cmovConditionHolds(condition, flags: flags)
                        ? cmovSource : cmovDestination
                    precondition(registers[0] == expected,
                                 "CMOV condition \(condition), RFLAGS=0x\(String(flags, radix: 16)): expected 0x\(String(expected, radix: 16)), got 0x\(String(registers[0], radix: 16))")
                    for index in 1..<16 {
                        precondition(registers[index] == original[index],
                                     "CMOV condition \\(condition) clobbered guest register \\(index)")
                    }
                }
            }

            func assertCMOVWidth(
                _ bytes: [UInt8], instructionLength: Int,
                destinationRegister: Int, sourceRegister: Int,
                expectedWhenTrue: UInt64, expectedWhenFalse: UInt64
            ) {
                var registers = (0..<16).map { UInt64($0) + 0x1000 }
                registers[destinationRegister] = cmovDestination
                registers[sourceRegister] = cmovSource
                let original = registers
                let result = executor.execute(
                    guestCode: Data(bytes + [0x0F,0x0B]), registers: &registers,
                    rip: 0x1900, rflags: 0x2, fsBase: 0, gsBase: 0,
                    memory: hybridMemory, maximumInstructions: 8
                )
                precondition(result != nil)
                precondition(result!.guestBytesConsumed == instructionLength)
                precondition(result!.instructionCount == 1 &&
                             result!.exitRip == 0x1900 + UInt64(instructionLength))
                precondition(registers[destinationRegister] == expectedWhenTrue)
                for index in 0..<16 where index != destinationRegister {
                    precondition(registers[index] == original[index])
                }
                var falseRegisters = original
                let falseResult = executor.execute(
                    guestCode: Data(bytes + [0x0F,0x0B]), registers: &falseRegisters,
                    rip: 0x1900, rflags: 0x42, fsBase: 0, gsBase: 0,
                    memory: hybridMemory, maximumInstructions: 8
                )
                precondition(falseResult != nil)
                precondition(falseRegisters[destinationRegister] == expectedWhenFalse,
                             "CMOVNE false condition produced an incorrect destination value")
                for index in 0..<16 where index != destinationRegister {
                    precondition(falseRegisters[index] == original[index],
                                 "CMOVNE false condition clobbered guest register \(index)")
                }
            }
            assertCMOVWidth(
                [0x66,0x0F,0x45,0xC1], instructionLength: 4,
                destinationRegister: 0, sourceRegister: 1,
                expectedWhenTrue: 0x1122334455660011,
                expectedWhenFalse: cmovDestination
            )
            assertCMOVWidth(
                [0x0F,0x45,0xC1], instructionLength: 3,
                destinationRegister: 0, sourceRegister: 1,
                expectedWhenTrue: 0x00000000EEFF0011,
                expectedWhenFalse: 0x0000000055667788
            )
            assertCMOVWidth(
                [0x48,0x0F,0x45,0xC1], instructionLength: 4,
                destinationRegister: 0, sourceRegister: 1,
                expectedWhenTrue: cmovSource,
                expectedWhenFalse: cmovDestination
            )
            assertCMOVWidth(
                [0x4D,0x0F,0x45,0xC1], instructionLength: 4,
                destinationRegister: 8, sourceRegister: 9,
                expectedWhenTrue: cmovSource,
                expectedWhenFalse: cmovDestination
            )

            let multiProgram = Data([
                0xB8,0x01,0,0,0, 0xBB,0x02,0,0,0,
                0xB9,0x03,0,0,0, 0xBA,0x04,0,0,0, 0x0F,0x0B
            ])
            let multiMemory = GuestMemory(size: 8192)
            precondition(multiMemory.write(multiProgram, offset: 0x1000))
            var multiRegisters = [UInt64](repeating: 0, count: 16)
            let multiResult = executor.execute(guestCode: multiProgram, registers: &multiRegisters,
                rip: 0x1000, rflags: 0x202, fsBase: 0, gsBase: 0, memory: multiMemory, maximumInstructions: 8)
            precondition(multiResult != nil && multiResult!.guestBytesConsumed == 20)
            precondition(multiResult!.instructionCount == 4 && multiResult!.exitRip == 0x1014)
            precondition(multiResult!.exitReason == .unsupportedInstruction)
            precondition(multiRegisters[0] == 1 && multiRegisters[3] == 2 &&
                         multiRegisters[1] == 3 && multiRegisters[2] == 4)

            let multiInterpreter = X86_64Interpreter(memory: multiMemory, aotExecutor: executor)
            try multiInterpreter.reset(entryPoint: 0x1000)
            let multiExit = try multiInterpreter.run(maxInstructions: 8)
            precondition(multiExit == .unsupportedInstruction(address: 0x1014))
            precondition(multiInterpreter.instructionCount == 4)
            precondition(executor.cachedBlockCount <= 64)
            precondition(executor.cachedExecutableBytes <= 16 * 1024 * 1024)
            for index in 0..<96 {
                let value = UInt32(index)
                let code = Data([0xB8, UInt8(truncatingIfNeeded: value), 0, 0, 0])
                var cacheRegisters = [UInt64](repeating: 0, count: 16)
                let cacheResult = executor.execute(guestCode: code, registers: &cacheRegisters,
                    rip: 0x1000 + UInt64(index) * 16, rflags: 0x202, fsBase: 0, gsBase: 0,
                    memory: multiMemory, maximumInstructions: 4)
                precondition(cacheResult != nil)
            }
            precondition(executor.cachedBlockCount <= 64)
            precondition(executor.cachedExecutableBytes <= 16 * 1024 * 1024)

            // Differentially execute MOV + SIB LEA through AOT, then side-exit
            // at UD2 and resume in the architectural interpreter.
            let leaProgram = Data([
                0x48,0xB8,0x00,0x01,0,0,0,0,0,0,
                0x48,0xB9,0x20,0,0,0,0,0,0,0,
                0x48,0x8D,0x54,0x88,0x10,
                0x0F,0x0B
            ])
            let leaMemory = GuestMemory(size: 8192)
            precondition(leaMemory.write(leaProgram, offset: 0x1000))
            var leaRegisters = [UInt64](repeating: 0, count: 16)
            let leaResult = executor.execute(guestCode: leaProgram, registers: &leaRegisters,
                rip: 0x1000, rflags: 0x202, fsBase: 0, gsBase: 0,
                memory: leaMemory, maximumInstructions: 8)
            precondition(leaResult != nil && leaResult!.guestBytesConsumed == 25)
            precondition(leaResult!.instructionCount == 3 && leaResult!.exitRip == 0x1019)
            precondition(leaResult!.exitReason == .unsupportedInstruction)
            precondition(leaRegisters[0] == 0x100 && leaRegisters[1] == 0x20 && leaRegisters[2] == 0x190)

            let leaBaseline = X86_64Interpreter(memory: leaMemory)
            try leaBaseline.reset(entryPoint: 0x1000)
            let leaBaselineExit = try leaBaseline.run(maxInstructions: 8)
            let leaHybrid = X86_64Interpreter(memory: leaMemory, aotExecutor: executor)
            try leaHybrid.reset(entryPoint: 0x1000)
            let leaHybridExit = try leaHybrid.run(maxInstructions: 8)
            precondition(leaHybridExit == leaBaselineExit)
            precondition(leaHybridExit == .unsupportedInstruction(address: 0x1019))
            precondition(leaHybrid.instructionCount == leaBaseline.instructionCount)
            for index in 0..<16 {
                precondition(leaHybrid.registerValue(index) == leaBaseline.registerValue(index))
            }
            precondition(leaHybrid.registerValue(2) == 0x190)

            // LEA must also be eligible when it is the first instruction in a block.
            // This catches the interpreter's AOT start-probe lagging behind the decoder.
            let leaFirstProgram = Data([0x48, 0x8D, 0x54, 0x88, 0x10, 0x0F, 0x0B])
            let leaFirstMemory = GuestMemory(size: 8192)
            precondition(leaFirstMemory.write(leaFirstProgram, offset: 0x1000))
            let blocksBeforeLEAFirst = executor.blocksExecuted
            let leaFirstBaseline = X86_64Interpreter(memory: leaFirstMemory)
            try leaFirstBaseline.reset(entryPoint: 0x1000)
            let leaFirstBaselineExit = try leaFirstBaseline.run(maxInstructions: 8)
            let leaFirstHybrid = X86_64Interpreter(memory: leaFirstMemory, aotExecutor: executor)
            try leaFirstHybrid.reset(entryPoint: 0x1000)
            let leaFirstHybridExit = try leaFirstHybrid.run(maxInstructions: 8)
            precondition(leaFirstHybridExit == leaFirstBaselineExit)
            precondition(leaFirstHybridExit == .unsupportedInstruction(address: 0x1005))
            precondition(leaFirstHybrid.instructionCount == leaFirstBaseline.instructionCount)
            precondition(leaFirstHybrid.registerValue(2) == 16)
            precondition(executor.blocksExecuted == blocksBeforeLEAFirst + 1)

            // MOVMSKPS/MOVMSKPD are interpreter fallbacks: the AOT block must
            // stop at the SIMD instruction, then resume at that exact guest RIP.
            let movmskCases: [(String, Data, UInt64)] = [
                ("MOVMSKPS", Data([
                    0xB8, 0x01, 0, 0, 0,
                    0x0F, 0x50, 0xC1,
                    0x0F, 0x0B
                ]), 0x1008),
                ("MOVMSKPD", Data([
                    0xB8, 0x01, 0, 0, 0,
                    0x66, 0x0F, 0x50, 0xC1,
                    0x0F, 0x0B
                ]), 0x1009)
            ]
            for (index, testCase) in movmskCases.enumerated() {
                let (name, program, expectedExit) = testCase
                let movmskMemory = GuestMemory(size: 8192)
                precondition(movmskMemory.write(program, offset: 0x1000))

                var directRegisters = [UInt64](repeating: 0, count: 16)
                let directAOT = executor.execute(
                    guestCode: program,
                    registers: &directRegisters,
                    rip: 0x2000 + UInt64(index) * 0x20,
                    rflags: 0x202,
                    fsBase: 0,
                    gsBase: 0,
                    memory: movmskMemory,
                    maximumInstructions: 8
                )
                precondition(directAOT != nil, "\(name) AOT prefix should compile")
                precondition(directAOT!.instructionCount == 1)
                precondition(directAOT!.guestBytesConsumed == 5)
                precondition(directAOT!.exitRip == 0x2005 + UInt64(index) * 0x20)
                precondition(directAOT!.exitReason == .unsupportedInstruction)
                precondition(directRegisters[0] == 1)

                let blocksBeforeMOVMSK = executor.blocksExecuted
                let baseline = X86_64Interpreter(memory: movmskMemory)
                let hybrid = X86_64Interpreter(memory: movmskMemory, aotExecutor: executor)
                try baseline.reset(entryPoint: 0x1000)
                try hybrid.reset(entryPoint: 0x1000)
                let baselineExit = try baseline.run(maxInstructions: 8)
                let hybridExit = try hybrid.run(maxInstructions: 8)
                precondition(hybridExit == baselineExit, "\(name) hybrid exit must match interpreter")
                precondition(hybridExit == .unsupportedInstruction(address: expectedExit))
                precondition(hybrid.instructionCount == baseline.instructionCount)
                for registerIndex in 0..<16 {
                    precondition(hybrid.registerValue(registerIndex) == baseline.registerValue(registerIndex))
                }
                precondition(hybrid.registerValue(0) == 0)
                precondition(executor.blocksExecuted == blocksBeforeMOVMSK + 1)
            }

            // Register-immediate C7 /0 must also enter AOT directly and preserve
            // x86's sign-extension of imm32 into a 64-bit destination.
            // RIP-relative LEA must use the guest block RIP, and identical
            // bytes at another address must not reuse the first absolute target.
            let leaRipRelativeProgram = Data([
                0x48, 0x8D, 0x35, 0xEF, 0x00, 0x00, 0x00, 0x0F, 0x0B
            ])
            let leaRipRelativeMemory = GuestMemory(size: 0x600000)
            precondition(leaRipRelativeMemory.write(leaRipRelativeProgram, offset: 0x40020A))
            precondition(leaRipRelativeMemory.write(leaRipRelativeProgram, offset: 0x50020A))

            let blocksBeforeLEARIP = executor.blocksExecuted
            let leaRipRelativeBaseline = X86_64Interpreter(memory: leaRipRelativeMemory)
            try leaRipRelativeBaseline.reset(entryPoint: 0x40020A)
            let leaRipRelativeBaselineExit = try leaRipRelativeBaseline.run(maxInstructions: 8)
            let leaRipRelativeHybrid = X86_64Interpreter(memory: leaRipRelativeMemory, aotExecutor: executor)
            try leaRipRelativeHybrid.reset(entryPoint: 0x40020A)
            let leaRipRelativeHybridExit = try leaRipRelativeHybrid.run(maxInstructions: 8)
            precondition(leaRipRelativeHybridExit == leaRipRelativeBaselineExit)
            precondition(leaRipRelativeHybridExit == .unsupportedInstruction(address: 0x400211))
            precondition(leaRipRelativeHybrid.instructionCount == leaRipRelativeBaseline.instructionCount)
            for index in 0..<16 {
                precondition(leaRipRelativeHybrid.registerValue(index) == leaRipRelativeBaseline.registerValue(index))
            }
            precondition(leaRipRelativeHybrid.registerValue(6) == 0x400300)
            precondition(executor.blocksExecuted == blocksBeforeLEARIP + 1)

            let blocksBeforeSecondRIP = executor.blocksExecuted
            let secondRIPBaseline = X86_64Interpreter(memory: leaRipRelativeMemory)
            try secondRIPBaseline.reset(entryPoint: 0x50020A)
            let secondRIPBaselineExit = try secondRIPBaseline.run(maxInstructions: 8)
            let secondRIPHybrid = X86_64Interpreter(memory: leaRipRelativeMemory, aotExecutor: executor)
            try secondRIPHybrid.reset(entryPoint: 0x50020A)
            let secondRIPHybridExit = try secondRIPHybrid.run(maxInstructions: 8)
            precondition(secondRIPHybridExit == secondRIPBaselineExit)
            precondition(secondRIPHybridExit == .unsupportedInstruction(address: 0x500211))
            precondition(secondRIPHybrid.instructionCount == secondRIPBaseline.instructionCount)
            for index in 0..<16 {
                precondition(secondRIPHybrid.registerValue(index) == secondRIPBaseline.registerValue(index))
            }
            precondition(secondRIPHybrid.registerValue(6) == 0x500300)
            precondition(executor.blocksExecuted == blocksBeforeSecondRIP + 1)

            let movImmediateFirstProgram = Data([
                0x48, 0xC7, 0xC0, 0x00, 0x00, 0x00, 0x80, 0x0F, 0x0B
            ])
            let movImmediateFirstMemory = GuestMemory(size: 8192)
            precondition(movImmediateFirstMemory.write(movImmediateFirstProgram, offset: 0x1000))
            let blocksBeforeMovImmediate = executor.blocksExecuted
            let movImmediateFirstBaseline = X86_64Interpreter(memory: movImmediateFirstMemory)
            try movImmediateFirstBaseline.reset(entryPoint: 0x1000)
            let movImmediateFirstBaselineExit = try movImmediateFirstBaseline.run(maxInstructions: 8)
            let movImmediateFirstHybrid = X86_64Interpreter(memory: movImmediateFirstMemory, aotExecutor: executor)
            try movImmediateFirstHybrid.reset(entryPoint: 0x1000)
            let movImmediateFirstHybridExit = try movImmediateFirstHybrid.run(maxInstructions: 8)
            precondition(movImmediateFirstHybridExit == movImmediateFirstBaselineExit)
            precondition(movImmediateFirstHybridExit == .unsupportedInstruction(address: 0x1007))
            precondition(movImmediateFirstHybrid.instructionCount == movImmediateFirstBaseline.instructionCount)
            precondition(movImmediateFirstHybrid.registerValue(0) == 0xFFFF_FFFF_8000_0000)
            precondition(executor.blocksExecuted == blocksBeforeMovImmediate + 1)

            // Operand-size override must be recognized by the interpreter's AOT start probe.
            let wordFirstProgram = Data([0x66, 0xB8, 0x34, 0x12, 0x0F, 0x0B])
            let wordFirstMemory = GuestMemory(size: 8192)
            precondition(wordFirstMemory.write(wordFirstProgram, offset: 0x1000))
            let blocksBeforeWordFirst = executor.blocksExecuted
            let wordFirstBaseline = X86_64Interpreter(memory: wordFirstMemory)
            let wordFirstHybrid = X86_64Interpreter(memory: wordFirstMemory, aotExecutor: executor)
            try wordFirstBaseline.reset(entryPoint: 0x1000)
            try wordFirstHybrid.reset(entryPoint: 0x1000)
            let wordFirstBaselineExit = try wordFirstBaseline.run(maxInstructions: 4)
            let wordFirstHybridExit = try wordFirstHybrid.run(maxInstructions: 4)
            precondition(wordFirstHybridExit == wordFirstBaselineExit)
            precondition(wordFirstHybridExit == .unsupportedInstruction(address: 0x1004))
            precondition(wordFirstHybrid.instructionCount == wordFirstBaseline.instructionCount)
            precondition(wordFirstHybrid.registerValue(0) == 0x1234)
            precondition(executor.blocksExecuted == blocksBeforeWordFirst + 1)

            // Operand-size-prefixed sign-extension instructions can begin AOT blocks.
            for (name, program) in [
                ("CBW", Data([0x66, 0x98, 0x0F, 0x0B])),
                ("CWD", Data([0x66, 0x99, 0x0F, 0x0B]))
            ] {
                let memory = GuestMemory(size: 8192)
                precondition(memory.write(program, offset: 0x1000))
                let blocksBefore = executor.blocksExecuted
                let baseline = X86_64Interpreter(memory: memory)
                let hybrid = X86_64Interpreter(memory: memory, aotExecutor: executor)
                try baseline.reset(entryPoint: 0x1000)
                try hybrid.reset(entryPoint: 0x1000)
                let baselineExit = try baseline.run(maxInstructions: 4)
                let hybridExit = try hybrid.run(maxInstructions: 4)
                precondition(hybridExit == baselineExit, "\\(name) AOT start-probe parity")
                precondition(hybridExit == .unsupportedInstruction(address: 0x1002))
                precondition(hybrid.instructionCount == baseline.instructionCount)
                for index in 0..<16 {
                    precondition(hybrid.registerValue(index) == baseline.registerValue(index))
                }
                precondition(executor.blocksExecuted == blocksBefore + 1,
                             "\\(name) must enter the AOT executor at block start")
            }

            let wordC7FirstProgram = Data([0x66, 0xC7, 0xC0, 0x78, 0x56, 0x0F, 0x0B])
            let wordC7FirstMemory = GuestMemory(size: 8192)
            precondition(wordC7FirstMemory.write(wordC7FirstProgram, offset: 0x1000))
            let blocksBeforeWordC7 = executor.blocksExecuted
            let wordC7FirstBaseline = X86_64Interpreter(memory: wordC7FirstMemory)
            let wordC7FirstHybrid = X86_64Interpreter(memory: wordC7FirstMemory, aotExecutor: executor)
            try wordC7FirstBaseline.reset(entryPoint: 0x1000)
            try wordC7FirstHybrid.reset(entryPoint: 0x1000)
            let wordC7BaselineExit = try wordC7FirstBaseline.run(maxInstructions: 4)
            let wordC7HybridExit = try wordC7FirstHybrid.run(maxInstructions: 4)
            precondition(wordC7HybridExit == wordC7BaselineExit)
            precondition(wordC7HybridExit == .unsupportedInstruction(address: 0x1005))
            precondition(wordC7FirstHybrid.registerValue(0) == 0x5678)
            precondition(executor.blocksExecuted == blocksBeforeWordC7 + 1)

            let wordXchgFirstProgram = Data([0x66, 0x87, 0xC8, 0x0F, 0x0B])
            let wordXchgFirstMemory = GuestMemory(size: 8192)
            precondition(wordXchgFirstMemory.write(wordXchgFirstProgram, offset: 0x1000))
            let blocksBeforeWordXchg = executor.blocksExecuted
            let wordXchgFirstBaseline = X86_64Interpreter(memory: wordXchgFirstMemory)
            let wordXchgFirstHybrid = X86_64Interpreter(memory: wordXchgFirstMemory, aotExecutor: executor)
            try wordXchgFirstBaseline.reset(entryPoint: 0x1000)
            try wordXchgFirstHybrid.reset(entryPoint: 0x1000)
            let wordXchgBaselineExit = try wordXchgFirstBaseline.run(maxInstructions: 4)
            let wordXchgHybridExit = try wordXchgFirstHybrid.run(maxInstructions: 4)
            precondition(wordXchgHybridExit == wordXchgBaselineExit)
            precondition(wordXchgHybridExit == .unsupportedInstruction(address: 0x1003))
            precondition(executor.blocksExecuted == blocksBeforeWordXchg + 1)

            // Both directions of register-only 16-bit MOV preserve the destination's upper bits.
            let wordMoveProgram = Data([
                0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x48, 0xB9, 0x34, 0x12, 0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA,
                0x66, 0x89, 0xC8,
                0x66, 0x8B, 0xC1,
                0x0F, 0x0B
            ])
            let wordMoveMemory = GuestMemory(size: 8192)
            precondition(wordMoveMemory.write(wordMoveProgram, offset: 0x1000))
            let wordMoveBaseline = X86_64Interpreter(memory: wordMoveMemory)
            let wordMoveHybrid = X86_64Interpreter(memory: wordMoveMemory, aotExecutor: executor)
            try wordMoveBaseline.reset(entryPoint: 0x1000)
            try wordMoveHybrid.reset(entryPoint: 0x1000)
            let wordMoveBaselineExit = try wordMoveBaseline.run(maxInstructions: 8)
            let wordMoveHybridExit = try wordMoveHybrid.run(maxInstructions: 8)
            precondition(wordMoveHybridExit == wordMoveBaselineExit)
            precondition(wordMoveHybridExit == .unsupportedInstruction(address: 0x101A))
            precondition(wordMoveHybrid.registerValue(0) == 0x1122334455661234)
            precondition(wordMoveHybrid.registerValue(1) == 0xAABBCCDDEEFF1234)

            // A 16-bit memory XCHG falls back from AOT and uses the atomic guest-memory primitive.
            let wordMemoryExchangeProgram = Data([
                0x48, 0xB8, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xB9, 0x34, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x66, 0x87, 0x08,
                0x0F, 0x0B
            ])
            let wordMemoryExchangeBaselineMemory = GuestMemory(size: 0x3000)
            let wordMemoryExchangeHybridMemory = GuestMemory(size: 0x3000)
            for memory in [wordMemoryExchangeBaselineMemory, wordMemoryExchangeHybridMemory] {
                precondition(memory.write(Data([0x78, 0x56]), offset: 0x2000))
                precondition(memory.write(wordMemoryExchangeProgram, offset: 0x1000))
            }
            let wordMemoryExchangeBaseline = X86_64Interpreter(memory: wordMemoryExchangeBaselineMemory)
            let wordMemoryExchangeHybrid = X86_64Interpreter(memory: wordMemoryExchangeHybridMemory, aotExecutor: executor)
            try wordMemoryExchangeBaseline.reset(entryPoint: 0x1000)
            try wordMemoryExchangeHybrid.reset(entryPoint: 0x1000)
            let wordMemoryExchangeBaselineExit = try wordMemoryExchangeBaseline.run(maxInstructions: 8)
            let wordMemoryExchangeHybridExit = try wordMemoryExchangeHybrid.run(maxInstructions: 8)
            precondition(wordMemoryExchangeHybridExit == wordMemoryExchangeBaselineExit)
            precondition(wordMemoryExchangeHybridExit == .unsupportedInstruction(address: 0x1017))
            precondition(wordMemoryExchangeHybrid.registerValue(0) == 0x2000)
            precondition(wordMemoryExchangeHybrid.registerValue(1) == 0x5678)
            precondition(wordMemoryExchangeBaselineMemory.readUInt16(offset: 0x2000) == 0x1234)
            precondition(wordMemoryExchangeHybridMemory.readUInt16(offset: 0x2000) == 0x1234)

            // Extension opcodes use the interpreter when they begin a block.
            let extensionAtEntryProgram = Data([0x66, 0x0F, 0xB6, 0xC4, 0x0F, 0x0B])
            let extensionAtEntryMemory = GuestMemory(size: 8192)
            precondition(extensionAtEntryMemory.write(extensionAtEntryProgram, offset: 0x1000))
            let blocksBeforeExtensionAtEntry = executor.blocksExecuted
            let extensionAtEntryBaseline = X86_64Interpreter(memory: extensionAtEntryMemory)
            let extensionAtEntryHybrid = X86_64Interpreter(memory: extensionAtEntryMemory, aotExecutor: executor)
            try extensionAtEntryBaseline.reset(entryPoint: 0x1000)
            try extensionAtEntryHybrid.reset(entryPoint: 0x1000)
            let baselineEntryExit = try extensionAtEntryBaseline.run(maxInstructions: 4)
            let hybridEntryExit = try extensionAtEntryHybrid.run(maxInstructions: 4)
            precondition(hybridEntryExit == baselineEntryExit)
            precondition(hybridEntryExit == .unsupportedInstruction(address: 0x1004))
            precondition(executor.blocksExecuted == blocksBeforeExtensionAtEntry)
            for register in 0..<16 {
                precondition(extensionAtEntryHybrid.registerValue(register)
                             == extensionAtEntryBaseline.registerValue(register))
            }

            // A translated MOV prefix may complete before MOVZX/MOVSX side-exit to the interpreter.
            let extensionAfterPrefixProgram = Data([
                0x48, 0xB8, 0x77, 0x88, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x48, 0xBB, 0x34, 0x12, 0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA,
                0x66, 0x0F, 0xB6, 0xDC,
                0x66, 0x0F, 0xBE, 0xDC,
                0x0F, 0x0B
            ])
            let extensionAfterPrefixMemory = GuestMemory(size: 8192)
            precondition(extensionAfterPrefixMemory.write(extensionAfterPrefixProgram, offset: 0x1000))
            let blocksBeforeExtensionAfterPrefix = executor.blocksExecuted
            let extensionAfterPrefixBaseline = X86_64Interpreter(memory: extensionAfterPrefixMemory)
            let extensionAfterPrefixHybrid = X86_64Interpreter(memory: extensionAfterPrefixMemory, aotExecutor: executor)
            try extensionAfterPrefixBaseline.reset(entryPoint: 0x1000)
            try extensionAfterPrefixHybrid.reset(entryPoint: 0x1000)
            let baselinePrefixExit = try extensionAfterPrefixBaseline.run(maxInstructions: 8)
            let hybridPrefixExit = try extensionAfterPrefixHybrid.run(maxInstructions: 8)
            precondition(hybridPrefixExit == baselinePrefixExit)
            precondition(hybridPrefixExit == .unsupportedInstruction(address: 0x101C))
            precondition(executor.blocksExecuted == blocksBeforeExtensionAfterPrefix + 1)
            precondition(extensionAfterPrefixHybrid.registerValue(0) == 0x1122334455668877)
            precondition(extensionAfterPrefixHybrid.registerValue(3) == 0xAABBCCDDEEFF_FF88)
            for register in 0..<16 {
                precondition(extensionAfterPrefixHybrid.registerValue(register)
                             == extensionAfterPrefixBaseline.registerValue(register))
            }

            // AOT must preserve both upper 48-bit halves across 16-bit MOV/XCHG.
            let wordProgram = Data([
                0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x48, 0xB9, 0x11, 0x00, 0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA,
                0x66, 0xB8, 0x34, 0x12,
                0x66, 0x91,
                0x0F, 0x0B
            ])
            let wordMemory = GuestMemory(size: 8192)
            precondition(wordMemory.write(wordProgram, offset: 0x1000))
            let wordBaseline = X86_64Interpreter(memory: wordMemory)
            let wordHybrid = X86_64Interpreter(memory: wordMemory, aotExecutor: executor)
            try wordBaseline.reset(entryPoint: 0x1000)
            try wordHybrid.reset(entryPoint: 0x1000)
            let wordBaselineExit = try wordBaseline.run(maxInstructions: 8)
            let wordHybridExit = try wordHybrid.run(maxInstructions: 8)
            precondition(wordHybridExit == wordBaselineExit)
            precondition(wordHybridExit == .unsupportedInstruction(address: 0x101A))
            precondition(wordHybrid.instructionCount == wordBaseline.instructionCount)
            precondition(wordHybrid.registerValue(0) == 0x1122334455660011)
            precondition(wordHybrid.registerValue(1) == 0xAABBCCDDEEFF1234)
            for index in 0..<16 {
                precondition(wordHybrid.registerValue(index) == wordBaseline.registerValue(index))
            }

            // NOT /2 must enter AOT after an interpreter-only PUSH, including
            // a 16-bit operand-size override and a following 32-bit write.
            let notProgram = Data([
                0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x50,
                0x66, 0xF7, 0xD0,
                0xF7, 0xD0,
                0x0F, 0x0B
            ])
            let notBaselineMemory = GuestMemory(size: 0x4000)
            let notHybridMemory = GuestMemory(size: 0x4000)
            precondition(notBaselineMemory.write(notProgram, offset: 0x1000))
            precondition(notHybridMemory.write(notProgram, offset: 0x1000))
            let notBaseline = X86_64Interpreter(memory: notBaselineMemory)
            let notHybrid = X86_64Interpreter(memory: notHybridMemory, aotExecutor: executor)
            try notBaseline.reset(entryPoint: 0x1000)
            try notHybrid.reset(entryPoint: 0x1000)
            try notBaseline.setInitialStackPointer(0x3000)
            try notHybrid.setInitialStackPointer(0x3000)
            let blocksBeforeNOT = executor.blocksExecuted
            let notBaselineExit = try notBaseline.run(maxInstructions: 8)
            let notHybridExit = try notHybrid.run(maxInstructions: 8)
            precondition(notHybridExit == notBaselineExit)
            precondition(notHybridExit == .unsupportedInstruction(address: 0x1010))
            precondition(notHybrid.instructionCount == notBaseline.instructionCount)
            precondition(notHybrid.registerValue(0) == 0x0000_0000_AA99_7788)
            precondition(notHybrid.conditionFlags == notBaseline.conditionFlags)
            precondition(notHybridMemory.readUInt64(offset: 0x2FF8) == 0x1122_3344_5566_7788)
            for index in 0..<16 {
                precondition(notHybrid.registerValue(index) == notBaseline.registerValue(index))
            }
            precondition(executor.blocksExecuted == blocksBeforeNOT + 2)

            // A C7 instruction crossing the guest-page boundary must not start
            // an AOT block because the translator receives only the current page.
            let pageCrossingProgram = Data([0x48, 0xC7, 0xC0, 0x2A, 0x00, 0x00, 0x00, 0x0F, 0x0B])
            let pageCrossingMemory = GuestMemory(size: 0x3000)
            precondition(pageCrossingMemory.write(pageCrossingProgram, offset: 0x1FFB))
            let pageCrossingBaseline = X86_64Interpreter(memory: pageCrossingMemory)
            let pageCrossingHybrid = X86_64Interpreter(memory: pageCrossingMemory, aotExecutor: executor)
            try pageCrossingBaseline.reset(entryPoint: 0x1FFB)
            try pageCrossingHybrid.reset(entryPoint: 0x1FFB)
            let blocksBeforePageCrossing = executor.blocksExecuted
            let pageCrossingBaselineExit = try pageCrossingBaseline.run(maxInstructions: 8)
            let pageCrossingHybridExit = try pageCrossingHybrid.run(maxInstructions: 8)
            precondition(pageCrossingBaselineExit == .unsupportedInstruction(address: 0x2002))
            precondition(pageCrossingHybridExit == pageCrossingBaselineExit)
            precondition(pageCrossingHybrid.instructionCount == pageCrossingBaseline.instructionCount)
            precondition(pageCrossingHybrid.registerValue(0) == 42)
            precondition(executor.blocksExecuted == blocksBeforePageCrossing)


            // MOVs form the first AOT block, PUSH side-exits to the interpreter,
            // and XCHG must then be admitted as the next AOT block.
            let xchgProgram = Data([
                0xB8, 0x01, 0, 0, 0,
                0xB9, 0x02, 0, 0, 0,
                0x50,
                0x91,
                0x0F, 0x0B
            ])
            let xchgExtendedRegisterProgram = Data([
                0x49, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, // mov r8, 0x1122334455667788
                0x49, 0xB9, 0x00, 0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA, 0x99, // mov r9, 0x99AABBCCDDEEFF00
                0x4D, 0x87, 0xC8,                                           // xchg r8, r9
                0x0F, 0x0B
            ])
            let xchgExtendedBaselineMemory = GuestMemory(size: 0x4000)
            let xchgExtendedHybridMemory = GuestMemory(size: 0x4000)
            precondition(xchgExtendedBaselineMemory.write(xchgExtendedRegisterProgram, offset: 0x2000))
            precondition(xchgExtendedHybridMemory.write(xchgExtendedRegisterProgram, offset: 0x2000))
            let xchgExtendedBaseline = X86_64Interpreter(memory: xchgExtendedBaselineMemory)
            let xchgExtendedHybrid = X86_64Interpreter(memory: xchgExtendedHybridMemory, aotExecutor: executor)
            try xchgExtendedBaseline.reset(entryPoint: 0x2000)
            try xchgExtendedHybrid.reset(entryPoint: 0x2000)
            let blocksBeforeXCHGExtended = executor.blocksExecuted
            let xchgExtendedBaselineExit = try xchgExtendedBaseline.run(maxInstructions: 8)
            let xchgExtendedHybridExit = try xchgExtendedHybrid.run(maxInstructions: 8)
            precondition(xchgExtendedBaselineExit == .unsupportedInstruction(address: 0x2017))
            precondition(xchgExtendedHybridExit == xchgExtendedBaselineExit)
            for index in 0..<16 {
                precondition(xchgExtendedBaseline.registerValue(index) == xchgExtendedHybrid.registerValue(index))
            }
            precondition(xchgExtendedBaseline.conditionFlags == xchgExtendedHybrid.conditionFlags)
            precondition(xchgExtendedHybrid.registerValue(8) == 0x99AABBCCDDEEFF00)
            precondition(xchgExtendedHybrid.registerValue(9) == 0x1122334455667788)
            precondition(executor.blocksExecuted == blocksBeforeXCHGExtended + 1)

            // XCHG EAX,EAX is not a 64-bit no-op: its 32-bit destination write clears RAX[63:32].
            let xchgSameRegister32Program = Data([
                0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, // mov rax, 0x1122334455667788
                0x87, 0xC0,                                                 // xchg eax, eax
                0x0F, 0x0B
            ])
            let xchgSame32BaselineMemory = GuestMemory(size: 0x4000)
            let xchgSame32HybridMemory = GuestMemory(size: 0x4000)
            precondition(xchgSame32BaselineMemory.write(xchgSameRegister32Program, offset: 0x3000))
            precondition(xchgSame32HybridMemory.write(xchgSameRegister32Program, offset: 0x3000))
            let xchgSame32Baseline = X86_64Interpreter(memory: xchgSame32BaselineMemory)
            let xchgSame32Hybrid = X86_64Interpreter(memory: xchgSame32HybridMemory, aotExecutor: executor)
            try xchgSame32Baseline.reset(entryPoint: 0x3000)
            try xchgSame32Hybrid.reset(entryPoint: 0x3000)
            let blocksBeforeXCHGSame32 = executor.blocksExecuted
            let xchgSame32BaselineExit = try xchgSame32Baseline.run(maxInstructions: 8)
            let xchgSame32HybridExit = try xchgSame32Hybrid.run(maxInstructions: 8)
            precondition(xchgSame32BaselineExit == .unsupportedInstruction(address: 0x300C))
            precondition(xchgSame32HybridExit == xchgSame32BaselineExit)
            for index in 0..<16 {
                precondition(xchgSame32Baseline.registerValue(index) == xchgSame32Hybrid.registerValue(index))
            }
            precondition(xchgSame32Baseline.conditionFlags == xchgSame32Hybrid.conditionFlags)
            precondition(xchgSame32Hybrid.registerValue(0) == 0x55667788)
            precondition(executor.blocksExecuted == blocksBeforeXCHGSame32 + 1)

            // Byte XCHG uses AOT register-only translation for REX.B and REX.R register extensions.
            let xchgByteProgram = Data([
                0xB0, 0x12,
                0x41, 0xB0, 0x34,
                0x41, 0x86, 0xC0,
                0x44, 0x86, 0xC0,
                0x0F, 0x0B
            ])
            let xchgByteBaselineMemory = GuestMemory(size: 0x5000)
            let xchgByteHybridMemory = GuestMemory(size: 0x5000)
            precondition(xchgByteBaselineMemory.write(xchgByteProgram, offset: 0x4000))
            precondition(xchgByteHybridMemory.write(xchgByteProgram, offset: 0x4000))
            let xchgByteBaseline = X86_64Interpreter(memory: xchgByteBaselineMemory)
            let xchgByteHybrid = X86_64Interpreter(memory: xchgByteHybridMemory, aotExecutor: executor)
            try xchgByteBaseline.reset(entryPoint: 0x4000)
            try xchgByteHybrid.reset(entryPoint: 0x4000)
            let blocksBeforeByteXCHG = executor.blocksExecuted
            let xchgByteBaselineExit = try xchgByteBaseline.run(maxInstructions: 8)
            let xchgByteHybridExit = try xchgByteHybrid.run(maxInstructions: 8)
            precondition(xchgByteBaselineExit == .unsupportedInstruction(address: 0x400B))
            precondition(xchgByteHybridExit == xchgByteBaselineExit)
            precondition(xchgByteHybrid.instructionCount == xchgByteBaseline.instructionCount)
            precondition(xchgByteHybrid.conditionFlags == xchgByteBaseline.conditionFlags)
            precondition(xchgByteHybrid.registerValue(0)! & 0xFF == 0x12)
            precondition(xchgByteHybrid.registerValue(8)! & 0xFF == 0x34)
            // Both MOVs and both byte XCHG instructions execute in one AOT block; UD2 is the side exit.
            precondition(executor.blocksExecuted == blocksBeforeByteXCHG + 1)

            let xchgBaselineMemory = GuestMemory(size: 8192)
            let xchgHybridMemory = GuestMemory(size: 8192)
            precondition(xchgBaselineMemory.write(xchgProgram, offset: 0x1000))
            precondition(xchgHybridMemory.write(xchgProgram, offset: 0x1000))
            let xchgBaseline = X86_64Interpreter(memory: xchgBaselineMemory)
            try xchgBaseline.reset(entryPoint: 0x1000)
            let xchgBaselineExit = try xchgBaseline.run(maxInstructions: 8)
            let blocksBeforeXCHG = executor.blocksExecuted
            let xchgHybrid = X86_64Interpreter(memory: xchgHybridMemory, aotExecutor: executor)
            try xchgHybrid.reset(entryPoint: 0x1000)
            let xchgHybridExit = try xchgHybrid.run(maxInstructions: 8)
            precondition(xchgHybridExit == xchgBaselineExit)
            precondition(xchgHybridExit == .unsupportedInstruction(address: 0x100C))
            precondition(xchgHybrid.instructionCount == xchgBaseline.instructionCount)
            precondition(xchgHybrid.conditionFlags == xchgBaseline.conditionFlags)
            for index in 0..<16 {
                precondition(xchgHybrid.registerValue(index) == xchgBaseline.registerValue(index))
            }
            precondition(xchgHybrid.registerValue(0) == 2)
            precondition(xchgHybrid.registerValue(1) == 1)
            let xchgHybridStack = xchgHybrid.registerValue(4)!
            let xchgBaselineStack = xchgBaseline.registerValue(4)!
            precondition(xchgHybridMemory.readUInt64(offset: xchgHybridStack) == 1)
            precondition(xchgBaselineMemory.readUInt64(offset: xchgBaselineStack) == 1)
            precondition(executor.blocksExecuted == blocksBeforeXCHG + 2)

            // 64-bit memory XCHG is implicitly atomic and returns the previous memory value.
            let xchgMemoryProgram = Data([
                0x48, 0xB8, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xB9, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x48, 0x87, 0x08,
                0x0F, 0x0B
            ])
            let xchgMemory = GuestMemory(size: 0x4000)
            precondition(xchgMemory.write(xchgMemoryProgram, offset: 0x1000))
            precondition(xchgMemory.writeUInt64(0x0123456789ABCDEF, offset: 0x2000))
            let xchgMemoryInterpreter = X86_64Interpreter(memory: xchgMemory)
            try xchgMemoryInterpreter.reset(entryPoint: 0x1000)
            let xchgMemoryExit = try xchgMemoryInterpreter.run(maxInstructions: 8)
            precondition(xchgMemoryExit == .unsupportedInstruction(address: 0x1017))
            precondition(xchgMemoryInterpreter.instructionCount == 3)
            precondition(xchgMemoryInterpreter.registerValue(0) == 0x2000)
            precondition(xchgMemoryInterpreter.registerValue(1) == 0x0123456789ABCDEF)
            precondition(xchgMemory.readUInt64(offset: 0x2000) == 0x1122334455667788)

            // LOCK-prefixed 32-bit memory XCHG preserves zero-extension and the old value.
            let xchgMemory32Program = Data([
                0xB8, 0x00, 0x20, 0x00, 0x00,
                0xB9, 0x88, 0x77, 0x66, 0x55,
                0xF0, 0x87, 0x08,
                0x0F, 0x0B
            ])
            let xchgMemory32 = GuestMemory(size: 0x4000)
            precondition(xchgMemory32.write(xchgMemory32Program, offset: 0x1200))
            precondition(xchgMemory32.writeUInt32(0x01234567, offset: 0x2000))
            let xchgMemory32Interpreter = X86_64Interpreter(memory: xchgMemory32)
            try xchgMemory32Interpreter.reset(entryPoint: 0x1200)
            let xchgMemory32Exit = try xchgMemory32Interpreter.run(maxInstructions: 8)
            precondition(xchgMemory32Exit == .unsupportedInstruction(address: 0x120D))
            precondition(xchgMemory32Interpreter.instructionCount == 3)
            precondition(xchgMemory32Interpreter.registerValue(1) == 0x01234567)
            precondition(xchgMemory32.readUInt32(offset: 0x2000) == 0x55667788)
            precondition(xchgMemory32Interpreter.conditionFlags == 0x2)

            // CPUID exposes a conservative x86-64 feature set and a stable vendor identity.
            let cpuidLeafZeroProgram = Data([
                0xB8, 0x00, 0x00, 0x00, 0x00,
                0xB9, 0x00, 0x00, 0x00, 0x00,
                0x0F, 0xA2,
                0x0F, 0x0B
            ])
            let cpuidLeafZeroMemory = GuestMemory(size: 0x2000)
            precondition(cpuidLeafZeroMemory.write(cpuidLeafZeroProgram, offset: 0x0800))
            let cpuidLeafZero = X86_64Interpreter(memory: cpuidLeafZeroMemory)
            try cpuidLeafZero.reset(entryPoint: 0x0800)
            let cpuidLeafZeroExit = try cpuidLeafZero.run(maxInstructions: 8)
            precondition(cpuidLeafZeroExit == .unsupportedInstruction(address: 0x080C))
            precondition(cpuidLeafZero.registerValue(0) == 0x16)
            precondition(cpuidLeafZero.registerValue(3) == 0x756E6547)
            precondition(cpuidLeafZero.registerValue(2) == 0x49656E69)
            precondition(cpuidLeafZero.registerValue(1) == 0x6C65746E)
            precondition(cpuidLeafZero.conditionFlags == 0x2)

            // Leaf 1 must report the same one-logical-processor topology as Linux getcpu/affinity.
            let cpuidLeafOneProgram = Data([
                0xB8, 0x01, 0x00, 0x00, 0x00,
                0xB9, 0x00, 0x00, 0x00, 0x00,
                0x0F, 0xA2,
                0x0F, 0x0B
            ])
            let cpuidLeafOneMemory = GuestMemory(size: 0x2000)
            precondition(cpuidLeafOneMemory.write(cpuidLeafOneProgram, offset: 0x0850))
            let cpuidLeafOne = X86_64Interpreter(memory: cpuidLeafOneMemory)
            try cpuidLeafOne.reset(entryPoint: 0x0850)
            let cpuidLeafOneExit = try cpuidLeafOne.run(maxInstructions: 8)
            precondition(cpuidLeafOneExit == .unsupportedInstruction(address: 0x085C))
            precondition(cpuidLeafOne.registerValue(0) == 0x0000_0663)
            precondition(cpuidLeafOne.registerValue(3) == 0x0001_0000)
            precondition(cpuidLeafOne.registerValue(1) == 0)
            precondition(cpuidLeafOne.registerValue(2) == ((1 << 4) | (1 << 15)))
            precondition(cpuidLeafOne.conditionFlags == 0x2)

            // Extended CPUID reports long mode, NX and SYSCALL, but never claims SSE/SSE2.
            let cpuidExtendedProgram = Data([
                0xB8, 0x01, 0x00, 0x00, 0x80,
                0x0F, 0xA2,
                0x0F, 0x0B
            ])
            let cpuidExtendedMemory = GuestMemory(size: 0x2000)
            precondition(cpuidExtendedMemory.write(cpuidExtendedProgram, offset: 0x0900))
            let cpuidExtended = X86_64Interpreter(memory: cpuidExtendedMemory)
            try cpuidExtended.reset(entryPoint: 0x0900)
            let cpuidExtendedExit = try cpuidExtended.run(maxInstructions: 8)
            precondition(cpuidExtendedExit == .unsupportedInstruction(address: 0x0907))
            precondition(cpuidExtended.registerValue(2)! & ((1 << 11) | (1 << 20) | (1 << 29)) == ((1 << 11) | (1 << 20) | (1 << 29)))
            precondition(cpuidExtended.registerValue(2)! & (1 << 26) == 0)

            // PAUSE (F3 90) is a safe no-op hint for guest spin-wait loops.
            let pauseProgram = Data([0xF3, 0x90, 0x0F, 0x0B])
            let pauseMemory = GuestMemory(size: 0x2000)
            precondition(pauseMemory.write(pauseProgram, offset: 0x0B00))
            let pause = X86_64Interpreter(memory: pauseMemory)
            try pause.reset(entryPoint: 0x0B00)
            let pauseExit = try pause.run(maxInstructions: 8)
            precondition(pauseExit == .unsupportedInstruction(address: 0x0B02))
            precondition(pause.instructionCount == 1)
            precondition(pause.conditionFlags == 0x2)

            // RDTSC returns the monotonic virtual nanosecond counter in EDX:EAX.
            let rdtscProgram = Data([0x0F, 0x31, 0x0F, 0x0B])
            let rdtscMemory = GuestMemory(size: 0x2000)
            precondition(rdtscMemory.write(rdtscProgram, offset: 0x0A00))
            let rdtsc = X86_64Interpreter(memory: rdtscMemory)
            try rdtsc.reset(entryPoint: 0x0A00)
            let rdtscExit = try rdtsc.run(maxInstructions: 8)
            precondition(rdtscExit == .unsupportedInstruction(address: 0x0A02))
            let virtualTSC = (rdtsc.registerValue(2)! << 32) | (rdtsc.registerValue(0)! & 0xFFFF_FFFF)
            precondition(virtualTSC > 0)

            // Byte memory XCHG uses the same atomic path and preserves the other RCX bits.
            let xchgMemory8Program = Data([
                0x48, 0xB8, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xB1, 0x5A,
                0x86, 0x08,
                0x0F, 0x0B
            ])
            let xchgMemory8 = GuestMemory(size: 0x4000)
            precondition(xchgMemory8.write(xchgMemory8Program, offset: 0x1400))
            precondition(xchgMemory8.writeByte(0xA5, offset: 0x2000))
            let xchgMemory8Interpreter = X86_64Interpreter(memory: xchgMemory8)
            try xchgMemory8Interpreter.reset(entryPoint: 0x1400)
            let xchgMemory8Exit = try xchgMemory8Interpreter.run(maxInstructions: 8)
            precondition(xchgMemory8Exit == .unsupportedInstruction(address: 0x140E))
            precondition(xchgMemory8Interpreter.instructionCount == 3)
            precondition(xchgMemory8Interpreter.registerValue(1)! & 0xFF == 0xA5)
            precondition(xchgMemory8.readByte(offset: 0x2000) == 0x5A)

            // Register-only 0x87 XCHG must start a native block after interpreter PUSH.
            let xchgRegisterProgram = Data([
                0xB8,0x01,0x00,0x00,0x00,
                0xBB,0x02,0x00,0x00,0x00,
                0x50,
                0x48,0x87,0xD8,
                0x0F,0x0B
            ])
            let xchgRegisterBaselineMemory = GuestMemory(size: 8192)
            precondition(xchgRegisterBaselineMemory.write(xchgRegisterProgram, offset: 0x1000))
            let xchgRegisterHybridMemory = GuestMemory(size: 8192)
            precondition(xchgRegisterHybridMemory.write(xchgRegisterProgram, offset: 0x1000))
            let blocksBeforeXCHGRegister = executor.blocksExecuted
            let xchgRegisterBaseline = X86_64Interpreter(memory: xchgRegisterBaselineMemory)
            try xchgRegisterBaseline.reset(entryPoint: 0x1000)
            let xchgRegisterBaselineExit = try xchgRegisterBaseline.run(maxInstructions: 8)
            let xchgRegisterHybrid = X86_64Interpreter(memory: xchgRegisterHybridMemory, aotExecutor: executor)
            try xchgRegisterHybrid.reset(entryPoint: 0x1000)
            let xchgRegisterHybridExit = try xchgRegisterHybrid.run(maxInstructions: 8)
            precondition(xchgRegisterHybridExit == xchgRegisterBaselineExit)
            precondition(xchgRegisterHybridExit == .unsupportedInstruction(address: 0x100E))
            precondition(xchgRegisterHybrid.instructionCount == xchgRegisterBaseline.instructionCount)
            precondition(xchgRegisterHybrid.conditionFlags == xchgRegisterBaseline.conditionFlags)
            for index in 0..<16 {
                precondition(xchgRegisterHybrid.registerValue(index) == xchgRegisterBaseline.registerValue(index))
            }
            precondition(xchgRegisterHybrid.registerValue(0) == 2)
            precondition(xchgRegisterHybrid.registerValue(3) == 1)
            guard let xchgRegisterStackPointer = xchgRegisterHybrid.registerValue(4),
                  let xchgRegisterBaselineStackPointer = xchgRegisterBaseline.registerValue(4) else {
                preconditionFailure("XCHG register test lost its stack pointer")
            }
            precondition(xchgRegisterStackPointer == xchgRegisterBaselineStackPointer)
            precondition(xchgRegisterHybridMemory.readUInt64(offset: xchgRegisterStackPointer) == 1)
            precondition(xchgRegisterBaselineMemory.readUInt64(offset: xchgRegisterBaselineStackPointer) == 1)
            precondition(executor.blocksExecuted == blocksBeforeXCHGRegister + 2)



            let baselineMemory = GuestMemory(size: 8192)
            precondition(baselineMemory.write(program, offset: 0x1000))
            let baseline = X86_64Interpreter(memory: baselineMemory)
            try baseline.reset(entryPoint: 0x1000)
            let baselineExit = try baseline.run(maxInstructions: 8)
            let hybrid = X86_64Interpreter(memory: hybridMemory, aotExecutor: executor)
            try hybrid.reset(entryPoint: 0x1000)
            let hybridExit = try hybrid.run(maxInstructions: 8)
            precondition(hybridExit == baselineExit && hybridExit == .halted)
            precondition(hybrid.instructionCount == baseline.instructionCount)
            for r in 0..<16 { precondition(hybrid.registerValue(r) == baseline.registerValue(r)) }
            precondition(executor.blocksExecuted >= 2)

            // Allocate while JIT is ready, revoke readiness, and prove the C
            // invocation guard returns before touching guest state.
            let returnInstruction: [UInt8] = [0xC0, 0x03, 0x5F, 0xD6] // AArch64 RET
            var revocationError = [CChar](repeating: 0, count: 256)
            iSteamAOTExecutableMemorySetAvailabilityOverrideForTesting(1)
            let revocationRegion = returnInstruction.withUnsafeBytes { code in
                revocationError.withUnsafeMutableBufferPointer { error in
                    iSteamAOTExecutableMemoryCreate(code.baseAddress, code.count, error.baseAddress, error.count)
                }
            }
            guard let revocationRegion else {
                preconditionFailure("Could not allocate the JIT readiness-revocation test block")
            }
            let revocationMemory = GuestMemory(size: 4096)
            var revocationCallbacks = KenranButoAOTExecutor.makeMemoryCallbacks(for: revocationMemory)
            var revocationRegisters = [UInt64](repeating: 0, count: 16)
            var revocationState = KenranButoAOTGuestState()
            let revocationStateReady = revocationRegisters.withUnsafeMutableBufferPointer { registers in
                withUnsafePointer(to: &revocationCallbacks) { callbacks in
                    iSteamAOTGuestStateInitialize(&revocationState, registers.baseAddress,
                        0x2000, 0x202, 0, 0, callbacks, 16)
                }
            }
            precondition(revocationStateReady && iSteamAOTGuestStateIsValid(&revocationState))
            revocationState.instructions_executed = 7
            revocationState.exit_reason = 1
            revocationState.exit_address = 0x1234
            revocationState.exit_rip = 0x2000
            iSteamAOTExecutableMemorySetAvailabilityOverrideForTesting(0)
            precondition(!iSteamAOTExecutableMemoryInvoke(revocationRegion, &revocationState))
            precondition(revocationState.instructions_executed == 7)
            precondition(revocationState.exit_reason == 1)
            precondition(revocationState.exit_address == 0x1234)
            precondition(revocationState.exit_rip == 0x2000)
            iSteamAOTExecutableMemorySetAvailabilityOverrideForTesting(1)
            precondition(iSteamAOTExecutableMemoryInvoke(revocationRegion, &revocationState))
            precondition(revocationState.instructions_executed == 0)
            precondition(revocationState.exit_reason == 0)
            precondition(revocationState.exit_address == 0)
            precondition(revocationState.exit_rip == 0x2000)
            iSteamAOTExecutableMemoryDestroy(revocationRegion)

            // The Swift executor must discard cached blocks after live readiness disappears.
            precondition(executor.cachedBlockCount > 0)
            iSteamAOTExecutableMemorySetAvailabilityOverrideForTesting(0)
            precondition(!executor.refreshAvailability())
            precondition(executor.cachedBlockCount == 0)
            precondition(executor.cachedExecutableBytes == 0)
            var revokedRegisters = [UInt64](repeating: 0, count: 16)
            let revokedExecution = executor.execute(guestCode: program, registers: &revokedRegisters,
                rip: 0x1000, rflags: 0x202, fsBase: 0, gsBase: 0,
                memory: hybridMemory, maximumInstructions: 8)
            precondition(revokedExecution == nil)
            precondition(executor.cachedBlockCount == 0)
            iSteamAOTExecutableMemorySetAvailabilityOverrideForTesting(-1)

            print("Kenran Butō AOT native block execution, exact-RIP side exit, differential and JIT revocation passed")
        } else {
            print("Kenran Butō AOT native execution skipped: host lacks ARM64 executable-memory support")
        }
#endif

        // Full REP/REPE/REPNE string family coverage: MOVS, CMPS, STOS, LODS and SCAS.
        func appendStringFamilyRegressionMOV64(_ opcode: UInt8, _ value: UInt64, to bytes: inout [UInt8]) {
            bytes.append(contentsOf: [0x48, opcode])
            for shift in stride(from: 0, to: 64, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }

        let repMoveMemory = GuestMemory(size: 0x8000)
        var repMoveProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x2000, to: &repMoveProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &repMoveProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &repMoveProgram)
        repMoveProgram += [0xF3, 0xA4, 0xF4] // REP MOVSB; HLT
        precondition(repMoveMemory.write(Data(repMoveProgram), offset: 0x1000))
        precondition(repMoveMemory.write(Data([0x11, 0x22, 0x33, 0x44]), offset: 0x2000))
        let repMoveInterpreter = X86_64Interpreter(memory: repMoveMemory)
        try repMoveInterpreter.reset(entryPoint: 0x1000)
        let repMoveExit = try repMoveInterpreter.run(maxInstructions: 64)
        precondition(repMoveExit == .halted)
        precondition(repMoveMemory.read(offset: 0x3000, length: 4) == Data([0x11, 0x22, 0x33, 0x44]))
        precondition(repMoveInterpreter.registerValue(6) == 0x2004)
        precondition(repMoveInterpreter.registerValue(7) == 0x3004)
        precondition(repMoveInterpreter.registerValue(1) == 0)

        let reverseMoveMemory = GuestMemory(size: 0x8000)
        var reverseMoveProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x2008, to: &reverseMoveProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3008, to: &reverseMoveProgram)
        appendStringFamilyRegressionMOV64(0xB9, 2, to: &reverseMoveProgram)
        reverseMoveProgram += [0xFD, 0xF3, 0x48, 0xA5, 0xF4] // STD; REP MOVSQ; HLT
        precondition(reverseMoveMemory.write(Data(reverseMoveProgram), offset: 0x1000))
        let reverseSource = Data((0x10...0x1F).map { UInt8($0) })
        precondition(reverseMoveMemory.write(reverseSource, offset: 0x2000))
        let reverseMoveInterpreter = X86_64Interpreter(memory: reverseMoveMemory)
        try reverseMoveInterpreter.reset(entryPoint: 0x1000)
        let reverseMoveExit = try reverseMoveInterpreter.run(maxInstructions: 64)
        precondition(reverseMoveExit == .halted)
        precondition(reverseMoveMemory.read(offset: 0x3000, length: 16) == reverseSource)
        precondition(reverseMoveInterpreter.registerValue(6) == 0x1FF8)
        precondition(reverseMoveInterpreter.registerValue(7) == 0x2FF8)
        precondition(reverseMoveInterpreter.registerValue(1) == 0)

        let repStoreMemory = GuestMemory(size: 0x8000)
        var repStoreProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xB8, 0x1122334455667788, to: &repStoreProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &repStoreProgram)
        appendStringFamilyRegressionMOV64(0xB9, 3, to: &repStoreProgram)
        repStoreProgram += [0xF3, 0x48, 0xAB, 0xF4] // REP STOSQ; HLT
        precondition(repStoreMemory.write(Data(repStoreProgram), offset: 0x1000))
        let repStoreInterpreter = X86_64Interpreter(memory: repStoreMemory)
        try repStoreInterpreter.reset(entryPoint: 0x1000)
        let repStoreExit = try repStoreInterpreter.run(maxInstructions: 64)
        precondition(repStoreExit == .halted)
        let storedQword = Data([0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
        precondition(repStoreMemory.read(offset: 0x3000, length: 24) == Data([storedQword, storedQword, storedQword].flatMap { Array($0) }))
        precondition(repStoreInterpreter.registerValue(7) == 0x3018)
        precondition(repStoreInterpreter.registerValue(1) == 0)

        let wordStoreMemory = GuestMemory(size: 0x8000)
        var wordStoreProgram: [UInt8] = [0x66, 0xB8, 0xEF, 0xBE]
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &wordStoreProgram)
        appendStringFamilyRegressionMOV64(0xB9, 2, to: &wordStoreProgram)
        wordStoreProgram += [0x66, 0xF3, 0xAB, 0xF4] // REP STOSW; HLT
        precondition(wordStoreMemory.write(Data(wordStoreProgram), offset: 0x1000))
        let wordStoreInterpreter = X86_64Interpreter(memory: wordStoreMemory)
        try wordStoreInterpreter.reset(entryPoint: 0x1000)
        let wordStoreExit = try wordStoreInterpreter.run(maxInstructions: 64)
        precondition(wordStoreExit == .halted)
        precondition(wordStoreMemory.read(offset: 0x3000, length: 4) == Data([0xEF, 0xBE, 0xEF, 0xBE]))

        let dwordStoreMemory = GuestMemory(size: 0x8000)
        var dwordStoreProgram: [UInt8] = [0xB8, 0xDD, 0xCC, 0xBB, 0xAA]
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &dwordStoreProgram)
        appendStringFamilyRegressionMOV64(0xB9, 2, to: &dwordStoreProgram)
        dwordStoreProgram += [0xF3, 0xAB, 0xF4] // REP STOSD; HLT
        precondition(dwordStoreMemory.write(Data(dwordStoreProgram), offset: 0x1000))
        let dwordStoreInterpreter = X86_64Interpreter(memory: dwordStoreMemory)
        try dwordStoreInterpreter.reset(entryPoint: 0x1000)
        let dwordStoreExit = try dwordStoreInterpreter.run(maxInstructions: 64)
        precondition(dwordStoreExit == .halted)
        precondition(dwordStoreMemory.read(offset: 0x3000, length: 8) == Data([0xDD, 0xCC, 0xBB, 0xAA, 0xDD, 0xCC, 0xBB, 0xAA]))

        let repLoadByteMemory = GuestMemory(size: 0x8000)
        var repLoadByteProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xB8, 0x1122334455667700, to: &repLoadByteProgram)
        appendStringFamilyRegressionMOV64(0xBE, 0x2000, to: &repLoadByteProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &repLoadByteProgram)
        repLoadByteProgram += [0xF3, 0xAC, 0xF4] // REP LODSB; HLT
        precondition(repLoadByteMemory.write(Data(repLoadByteProgram), offset: 0x1000))
        precondition(repLoadByteMemory.write(Data([0x11, 0x22, 0x33, 0x44]), offset: 0x2000))
        let repLoadByteInterpreter = X86_64Interpreter(memory: repLoadByteMemory)
        try repLoadByteInterpreter.reset(entryPoint: 0x1000)
        let repLoadByteExit = try repLoadByteInterpreter.run(maxInstructions: 64)
        precondition(repLoadByteExit == .halted)
        precondition(repLoadByteInterpreter.registerValue(0) == 0x1122334455667744)
        precondition(repLoadByteInterpreter.registerValue(6) == 0x2004)
        precondition(repLoadByteInterpreter.registerValue(1) == 0)

        let repLoadQwordMemory = GuestMemory(size: 0x8000)
        var repLoadQwordProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x2000, to: &repLoadQwordProgram)
        appendStringFamilyRegressionMOV64(0xB9, 1, to: &repLoadQwordProgram)
        repLoadQwordProgram += [0xF3, 0x48, 0xAD, 0xF4] // REP LODSQ; HLT
        precondition(repLoadQwordMemory.write(Data(repLoadQwordProgram), offset: 0x1000))
        precondition(repLoadQwordMemory.write(Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88]), offset: 0x2000))
        let repLoadQwordInterpreter = X86_64Interpreter(memory: repLoadQwordMemory)
        try repLoadQwordInterpreter.reset(entryPoint: 0x1000)
        let repLoadQwordExit = try repLoadQwordInterpreter.run(maxInstructions: 64)
        precondition(repLoadQwordExit == .halted)
        precondition(repLoadQwordInterpreter.registerValue(0) == 0x8877665544332211)
        precondition(repLoadQwordInterpreter.registerValue(6) == 0x2008)
        precondition(repLoadQwordInterpreter.registerValue(1) == 0)

        let repCompareMemory = GuestMemory(size: 0x8000)
        var repCompareProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x2000, to: &repCompareProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &repCompareProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &repCompareProgram)
        repCompareProgram += [0xF3, 0xA6, 0xF4] // REPE CMPSB; HLT
        precondition(repCompareMemory.write(Data(repCompareProgram), offset: 0x1000))
        precondition(repCompareMemory.write(Data([1, 2, 3, 4]), offset: 0x2000))
        precondition(repCompareMemory.write(Data([1, 2, 9, 4]), offset: 0x3000))
        let repCompareInterpreter = X86_64Interpreter(memory: repCompareMemory)
        try repCompareInterpreter.reset(entryPoint: 0x1000)
        let repCompareExit = try repCompareInterpreter.run(maxInstructions: 64)
        precondition(repCompareExit == .halted)
        precondition(repCompareInterpreter.registerValue(1) == 1)
        precondition(repCompareInterpreter.registerValue(6) == 0x2003)
        precondition(repCompareInterpreter.registerValue(7) == 0x3003)

        let repneScanMemory = GuestMemory(size: 0x8000)
        var repneScanProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xB8, 0, to: &repneScanProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &repneScanProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &repneScanProgram)
        repneScanProgram += [0xF2, 0xAE, 0xF4] // REPNE SCASB; HLT
        precondition(repneScanMemory.write(Data(repneScanProgram), offset: 0x1000))
        precondition(repneScanMemory.write(Data([0x11, 0x22, 0x00, 0x33]), offset: 0x3000))
        let repneScanInterpreter = X86_64Interpreter(memory: repneScanMemory)
        try repneScanInterpreter.reset(entryPoint: 0x1000)
        let repneScanExit = try repneScanInterpreter.run(maxInstructions: 64)
        precondition(repneScanExit == .halted)
        precondition(repneScanInterpreter.registerValue(1) == 1)
        precondition(repneScanInterpreter.registerValue(7) == 0x3003)

        let repeScanMemory = GuestMemory(size: 0x8000)
        var repeScanProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xB8, 0x11, to: &repeScanProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &repeScanProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &repeScanProgram)
        repeScanProgram += [0xF3, 0xAE, 0xF4] // REPE SCASB; HLT
        precondition(repeScanMemory.write(Data(repeScanProgram), offset: 0x1000))
        precondition(repeScanMemory.write(Data([0x11, 0x11, 0x22, 0x11]), offset: 0x3000))
        let repeScanInterpreter = X86_64Interpreter(memory: repeScanMemory)
        try repeScanInterpreter.reset(entryPoint: 0x1000)
        let repeScanExit = try repeScanInterpreter.run(maxInstructions: 64)
        precondition(repeScanExit == .halted)
        precondition(repeScanInterpreter.registerValue(1) == 1)
        precondition(repeScanInterpreter.registerValue(7) == 0x3003)

        let zeroCountMemory = GuestMemory(size: 0x8000)
        var zeroCountProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0xFFFF, to: &zeroCountProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0xFFFF, to: &zeroCountProgram)
        appendStringFamilyRegressionMOV64(0xB9, 0, to: &zeroCountProgram)
        zeroCountProgram += [0xF3, 0xA4, 0xF4]
        precondition(zeroCountMemory.write(Data(zeroCountProgram), offset: 0x1000))
        let zeroCountInterpreter = X86_64Interpreter(memory: zeroCountMemory)
        try zeroCountInterpreter.reset(entryPoint: 0x1000)
        let zeroCountExit = try zeroCountInterpreter.run(maxInstructions: 64)
        precondition(zeroCountExit == .halted)
        precondition(zeroCountInterpreter.registerValue(6) == 0xFFFF)
        precondition(zeroCountInterpreter.registerValue(7) == 0xFFFF)
        precondition(zeroCountInterpreter.registerValue(1) == 0)

        let partialRepeatMemory = GuestMemory(size: 0x8000)
        var partialRepeatProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x2000, to: &partialRepeatProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x3000, to: &partialRepeatProgram)
        appendStringFamilyRegressionMOV64(0xB9, 4, to: &partialRepeatProgram)
        let partialRepeatAddress = UInt64(0x1000 + partialRepeatProgram.count)
        partialRepeatProgram += [0xF2, 0xA4, 0xF4] // REPNE MOVSB; HLT
        precondition(partialRepeatMemory.write(Data(partialRepeatProgram), offset: 0x1000))
        precondition(partialRepeatMemory.write(Data([1, 2, 3, 4]), offset: 0x2000))
        let partialRepeatInterpreter = X86_64Interpreter(memory: partialRepeatMemory)
        try partialRepeatInterpreter.reset(entryPoint: 0x1000)
        let partialFirstExit = try partialRepeatInterpreter.run(maxInstructions: 4)
        precondition(partialFirstExit == .instructionLimit)
        precondition(partialRepeatInterpreter.instructionPointer == partialRepeatAddress)
        precondition(partialRepeatInterpreter.registerValue(1) == 3)
        precondition(partialRepeatInterpreter.registerValue(6) == 0x2001)
        precondition(partialRepeatInterpreter.registerValue(7) == 0x3001)
        precondition(partialRepeatInterpreter.instructionCount == 3)
        let partialSecondExit = try partialRepeatInterpreter.run(maxInstructions: 8)
        precondition(partialSecondExit == .halted)
        precondition(partialRepeatMemory.read(offset: 0x3000, length: 4) == Data([1, 2, 3, 4]))
        precondition(partialRepeatInterpreter.instructionCount == 5)

        let repeatFaultMemory = GuestMemory(size: 0x4000)
        var repeatFaultProgram: [UInt8] = []
        appendStringFamilyRegressionMOV64(0xBE, 0x3FFF, to: &repeatFaultProgram)
        appendStringFamilyRegressionMOV64(0xBF, 0x2000, to: &repeatFaultProgram)
        appendStringFamilyRegressionMOV64(0xB9, 2, to: &repeatFaultProgram)
        let repeatFaultAddress = UInt64(0x1000 + repeatFaultProgram.count)
        repeatFaultProgram += [0xF3, 0xA4, 0xF4]
        precondition(repeatFaultMemory.write(Data(repeatFaultProgram), offset: 0x1000))
        precondition(repeatFaultMemory.writeByte(0x5A, offset: 0x3FFF))
        let repeatFaultInterpreter = X86_64Interpreter(memory: repeatFaultMemory)
        try repeatFaultInterpreter.reset(entryPoint: 0x1000)
        let repeatFaultExit = try repeatFaultInterpreter.run(maxInstructions: 64)
        precondition(repeatFaultExit == .memoryFault(address: 0x4000))
        precondition(repeatFaultInterpreter.instructionPointer == repeatFaultAddress)
        precondition(repeatFaultInterpreter.registerValue(1) == 1)
        precondition(repeatFaultInterpreter.registerValue(6) == 0x4000)
        precondition(repeatFaultInterpreter.registerValue(7) == 0x2001)
        precondition(repeatFaultMemory.readByte(offset: 0x2000) == 0x5A)

        let fetchWindowReuseMemory = GuestMemory(size: 0x2000)
        precondition(fetchWindowReuseMemory.write(Data([0x90, 0x90, 0x90, 0xF4]), offset: 0x1000))
        let fetchWindowReuseInterpreter = X86_64Interpreter(memory: fetchWindowReuseMemory)
        try fetchWindowReuseInterpreter.reset(entryPoint: 0x1000)
        let fetchWindowReuseExit = try fetchWindowReuseInterpreter.run(maxInstructions: 4)
        precondition(fetchWindowReuseExit == .halted)
        precondition(fetchWindowReuseMemory.readPrefixCalls == 1)

        let fetchWindowSelfModifyingMemory = GuestMemory(size: 0x2000)
        precondition(fetchWindowSelfModifyingMemory.write(Data([0x90, 0xB8, 0x01, 0x00, 0x00, 0x00, 0xF4]), offset: 0x1000))
        let fetchWindowSelfModifyingInterpreter = X86_64Interpreter(memory: fetchWindowSelfModifyingMemory)
        try fetchWindowSelfModifyingInterpreter.reset(entryPoint: 0x1000)
        let fetchWindowSelfModifyingFirstExit = try fetchWindowSelfModifyingInterpreter.run(maxInstructions: 1)
        precondition(fetchWindowSelfModifyingFirstExit == .instructionLimit)
        precondition(fetchWindowSelfModifyingMemory.readPrefixCalls == 1)
        precondition(fetchWindowSelfModifyingMemory.write(Data([0xB8, 0x02, 0x00, 0x00, 0x00]), offset: 0x1001))
        let fetchWindowSelfModifyingSecondExit = try fetchWindowSelfModifyingInterpreter.run(maxInstructions: 1)
        precondition(fetchWindowSelfModifyingSecondExit == .instructionLimit)
        precondition(fetchWindowSelfModifyingInterpreter.registerValue(0) == 2)
        precondition(fetchWindowSelfModifyingMemory.readPrefixCalls == 2)

        let simdSourceBytes = (0..<16).map { UInt8($0 + 1) }
        let movdquMemory = GuestMemory(size: 0x8000)
        precondition(movdquMemory.write(Data(simdSourceBytes), offset: 0x2001))
        let movdquProgram: [UInt8] = [
            0x48, 0xBE, 0x01, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x11, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x06,
            0xF3, 0x0F, 0x7F, 0x07,
            0x0F, 0x0B
        ]
        precondition(movdquMemory.write(Data(movdquProgram), offset: 0x1000))
        let movdquInterpreter = X86_64Interpreter(memory: movdquMemory)
        try movdquInterpreter.reset(entryPoint: 0x1000)
        let movdquExit = try movdquInterpreter.run(maxInstructions: 8)
        precondition(movdquExit == .unsupportedInstruction(address: 0x101C))
        precondition(movdquMemory.read(offset: 0x2011, length: 16) == Data(simdSourceBytes))
        let loadedXMM0 = movdquInterpreter.xmmRegisterValue(0)
        precondition(loadedXMM0?.low == 0x0807060504030201)
        precondition(loadedXMM0?.high == 0x100F0E0D0C0B0A09)

        let movdqaMemory = GuestMemory(size: 0x8000)
        precondition(movdqaMemory.write(Data(simdSourceBytes), offset: 0x2000))
        let movdqaProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0x0F, 0x6F, 0x06,
            0x66, 0x0F, 0x7F, 0x07,
            0x0F, 0x0B
        ]
        precondition(movdqaMemory.write(Data(movdqaProgram), offset: 0x1000))
        let movdqaInterpreter = X86_64Interpreter(memory: movdqaMemory)
        try movdqaInterpreter.reset(entryPoint: 0x1000)
        let movdqaExit = try movdqaInterpreter.run(maxInstructions: 8)
        precondition(movdqaExit == .unsupportedInstruction(address: 0x101C))
        precondition(movdqaMemory.read(offset: 0x2010, length: 16) == Data(simdSourceBytes))

        let pxorMemory = GuestMemory(size: 0x8000)
        precondition(pxorMemory.write(Data(simdSourceBytes), offset: 0x2000))
        let pxorProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x06,
            0x66, 0x0F, 0xEF, 0xC0,
            0xF3, 0x0F, 0x7F, 0x07,
            0x0F, 0x0B
        ]
        precondition(pxorMemory.write(Data(pxorProgram), offset: 0x1000))
        let pxorInterpreter = X86_64Interpreter(memory: pxorMemory)
        try pxorInterpreter.reset(entryPoint: 0x1000)
        let pxorExit = try pxorInterpreter.run(maxInstructions: 8)
        precondition(pxorExit == .unsupportedInstruction(address: 0x1020))
        precondition(pxorMemory.read(offset: 0x2010, length: 16) == Data(repeating: 0, count: 16))
        precondition(pxorInterpreter.xmmRegisterValue(0) == X86_64SIMD128.zero)

        let sse2BitwiseMemory = GuestMemory(size: 0x8000)
        let sse2Left = Data(repeating: 0xF0, count: 16)
        let sse2Right = Data(repeating: 0xCC, count: 16)
        precondition(sse2BitwiseMemory.write(sse2Left, offset: 0x2000))
        precondition(sse2BitwiseMemory.write(sse2Right, offset: 0x2010))
        let sse2BitwiseProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x06,
            0xF3, 0x0F, 0x6F, 0x0F,
            0x66, 0x0F, 0xDB, 0xC1,
            0x48, 0xBF, 0x00, 0x21, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x7F, 0x07,
            0x66, 0x0F, 0xDF, 0xC1,
            0x48, 0xBF, 0x10, 0x21, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x7F, 0x07,
            0x66, 0x0F, 0xEB, 0xC1,
            0x48, 0xBF, 0x20, 0x21, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x7F, 0x07,
            0x0F, 0x0B
        ]
        precondition(sse2BitwiseMemory.write(Data(sse2BitwiseProgram), offset: 0x1000))
        let sse2BitwiseInterpreter = X86_64Interpreter(memory: sse2BitwiseMemory)
        try sse2BitwiseInterpreter.reset(entryPoint: 0x1000)
        let sse2BitwiseExit = try sse2BitwiseInterpreter.run(maxInstructions: 32)
        precondition(sse2BitwiseExit == .unsupportedInstruction(address: 0x1052))
        precondition(sse2BitwiseMemory.read(offset: 0x2100, length: 16) == Data(repeating: 0xC0, count: 16))
        precondition(sse2BitwiseMemory.read(offset: 0x2110, length: 16) == Data(repeating: 0x0C, count: 16))
        precondition(sse2BitwiseMemory.read(offset: 0x2120, length: 16) == sse2Right)
        precondition(sse2BitwiseInterpreter.xmmRegisterValue(0) ==
            X86_64SIMD128(low: 0xCCCCCCCCCCCCCCCC, high: 0xCCCCCCCCCCCCCCCC))

        // SSE2 packed logical operations support both register and memory sources.
        let sse2LogicLeft = Data((0..<16).map { UInt8(0xF0 | ($0 & 0x0F)) })
        let sse2LogicRight = Data((0..<16).map { UInt8(0x0F | (($0 & 0x0F) << 4)) })

        func runSSE2PackedLogic(_ opcode: UInt8, memorySource: Bool) throws -> X86_64Interpreter {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2LogicLeft, offset: 0x2000))
            precondition(memory.write(sse2LogicRight, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F]) // MOVDQU XMM1, [RDI]
            }
            program.append(contentsOf: [0x66, 0x0F, opcode, memorySource ? 0x07 : 0xC1])
            program.append(contentsOf: [0x0F, 0x0B]) // UD2 sentinel
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)
            let expected = Data(zip(sse2LogicLeft, sse2LogicRight).map { pair in
                let (lhs, rhs) = pair
                switch opcode {
                case 0xDB: return lhs & rhs       // PAND
                case 0xDF: return ~lhs & rhs      // PANDN: (~DEST) & SRC
                default: return lhs | rhs        // POR
                }
            })
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: expected))
            return interpreter
        }

        for opcode: UInt8 in [0xDB, 0xDF, 0xEB] {
            _ = try runSSE2PackedLogic(opcode, memorySource: false)
            _ = try runSSE2PackedLogic(opcode, memorySource: true)
        }

        let sse2ArithmeticLeft = Data((0..<16).map { UInt8(0xF0 + $0) })
        let sse2ArithmeticRight = Data((0..<16).map { UInt8(0x10 + $0) })

        func runSSE2PackedArithmetic(_ opcode: UInt8, memorySource: Bool) throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2ArithmeticLeft, offset: 0x2000))
            precondition(memory.write(sse2ArithmeticRight, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F])
            }
            program.append(contentsOf: [0x66, 0x0F, opcode, memorySource ? 0x07 : 0xC1])
            program.append(contentsOf: [0x0F, 0x0B])
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)

            let elementBytes: Int
            switch opcode {
            case 0xFC, 0xF8: elementBytes = 1
            case 0xFD, 0xF9: elementBytes = 2
            case 0xFE, 0xFA: elementBytes = 4
            default: elementBytes = 8
            }
            let isAddition = [0xD4, 0xFC, 0xFD, 0xFE].contains(opcode)
            let mask = elementBytes == 8 ? UInt64.max : (UInt64(1) << (elementBytes * 8)) - 1
            var expectedBytes: [UInt8] = []
            for laneStart in stride(from: 0, to: 16, by: elementBytes) {
                var lhs: UInt64 = 0
                var rhs: UInt64 = 0
                for byte in 0..<elementBytes {
                    lhs |= UInt64(sse2ArithmeticLeft[laneStart + byte]) << (byte * 8)
                    rhs |= UInt64(sse2ArithmeticRight[laneStart + byte]) << (byte * 8)
                }
                let value = (isAddition ? lhs &+ rhs : lhs &- rhs) & mask
                for byte in 0..<elementBytes {
                    expectedBytes.append(UInt8(truncatingIfNeeded: value >> (byte * 8)))
                }
            }
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expectedBytes)))
        }

        for opcode: UInt8 in [0xFC, 0xFD, 0xFE, 0xD4, 0xF8, 0xF9, 0xFA, 0xFB] {
            try runSSE2PackedArithmetic(opcode, memorySource: false)
            try runSSE2PackedArithmetic(opcode, memorySource: true)
        }

        func runSSE2PackedCompare(_ opcode: UInt8, memorySource: Bool) throws {
            let elementBytes = (opcode == 0x64 || opcode == 0x74) ? 1 :
                ((opcode == 0x65 || opcode == 0x75) ? 2 : 4)
            let leftValues: [UInt64]
            let rightValues: [UInt64]
            switch elementBytes {
            case 1:
                leftValues = [0xFF, 0x80, 0x7F, 0x00, 0x01, 0xFE, 0x80, 0x7E,
                              0x7F, 0x81, 0x00, 0xFF, 0x55, 0xAA, 0x12, 0x34]
                rightValues = [0x01, 0x7F, 0x80, 0x00, 0x01, 0xFF, 0x7F, 0x7E,
                               0x80, 0x80, 0x01, 0xFE, 0x55, 0xAB, 0x12, 0x35]
            case 2:
                leftValues = [0xFFFF, 0x8000, 0x7FFF, 0x0000, 0x0001, 0xFFFE, 0x8001, 0x7FFE]
                rightValues = [0x0001, 0x7FFF, 0x8000, 0x0000, 0x0001, 0xFFFF, 0x8000, 0x7FFF]
            default:
                leftValues = [0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 0x00000000]
                rightValues = [0x00000001, 0x7FFFFFFF, 0x80000000, 0x00000000]
            }
            func makeVector(_ values: [UInt64]) -> Data {
                Data(values.flatMap { value in
                    (0..<elementBytes).map { byte in UInt8(truncatingIfNeeded: value >> (byte * 8)) }
                })
            }
            let left = makeVector(leftValues)
            let right = makeVector(rightValues)
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(left, offset: 0x2000))
            precondition(memory.write(right, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F])
            }
            program.append(contentsOf: [0x66, 0x0F, opcode, memorySource ? 0x07 : 0xC1])
            program.append(contentsOf: [0x0F, 0x0B])
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)

            func laneValue(_ data: Data, index: Int) -> UInt64 {
                (0..<elementBytes).reduce(UInt64(0)) { partial, byte in
                    partial | (UInt64(data[index * elementBytes + byte]) << (byte * 8))
                }
            }
            func signedLane(_ value: UInt64) -> Int64 {
                switch elementBytes {
                case 1: return Int64(Int8(bitPattern: UInt8(truncatingIfNeeded: value)))
                case 2: return Int64(Int16(bitPattern: UInt16(truncatingIfNeeded: value)))
                default: return Int64(Int32(bitPattern: UInt32(truncatingIfNeeded: value)))
                }
            }
            let greaterThan = opcode >= 0x64 && opcode <= 0x66
            var expected: [UInt8] = []
            for lane in 0..<(16 / elementBytes) {
                let leftValue = laneValue(left, index: lane)
                let rightValue = laneValue(right, index: lane)
                let matches = greaterThan
                    ? signedLane(leftValue) > signedLane(rightValue)
                    : leftValue == rightValue
                expected.append(contentsOf: Array(repeating: matches ? 0xFF : 0x00, count: elementBytes))
            }
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expected)))
        }

        for opcode: UInt8 in [0x64, 0x65, 0x66, 0x74, 0x75, 0x76] {
            try runSSE2PackedCompare(opcode, memorySource: false)
            try runSSE2PackedCompare(opcode, memorySource: true)
        }

        let sse2ByteShiftSource = Data((0..<16).map { UInt8(0x10 + $0) })
        func runSSE2ByteShift(_ left: Bool, amount: UInt8) throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2ByteShiftSource, offset: 0x2000))
            let modrm: UInt8 = left ? 0xF8 : 0xD8
            let program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06,
                0x66, 0x0F, 0x73, modrm, amount,
                0x0F, 0x0B
            ]
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)
            let shift = Int(amount)
            let expected: [UInt8]
            if shift >= 16 {
                expected = [UInt8](repeating: 0, count: 16)
            } else if left {
                expected = [UInt8](repeating: 0, count: shift) + Array(sse2ByteShiftSource.prefix(16 - shift))
            } else {
                expected = Array(sse2ByteShiftSource.suffix(16 - shift)) + [UInt8](repeating: 0, count: shift)
            }
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expected)))
        }

        for amount: UInt8 in [0, 1, 7, 8, 15, 16, 255] {
            try runSSE2ByteShift(true, amount: amount)
            try runSSE2ByteShift(false, amount: amount)
        }

        func runSSE2ByteShiftREXExtension() throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2ByteShiftSource, offset: 0x2000))
            let program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x44, 0x0F, 0x6F, 0x06,
                0x66, 0x4D, 0x0F, 0x73, 0xF8, 0x03,
                0x0F, 0x0B
            ]
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)
            let expected = [UInt8](repeating: 0, count: 3) + Array(sse2ByteShiftSource.prefix(13))
            precondition(interpreter.xmmRegisterValue(8) == X86_64SIMD128(data: Data(expected)))
        }
        try runSSE2ByteShiftREXExtension()

        func runSSE2PMOVMSKB() throws {
            let source = Data([
                0x80, 0x00, 0xFF, 0x7F, 0x80, 0x81, 0x01, 0x00,
                0x7F, 0xFF, 0x80, 0x01, 0x02, 0xFE, 0x40, 0xC0
            ])
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(source, offset: 0x2000))
            let program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x0E,
                0x66, 0x0F, 0xD7, 0xC1,
                0x0F, 0x0B
            ]
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)
            let expected = source.enumerated().reduce(UInt32(0)) { partial, item in
                (item.element & 0x80) != 0 ? partial | (UInt32(1) << item.offset) : partial
            }
            precondition(interpreter.registerValue(0) == UInt64(expected))
        }
        try runSSE2PMOVMSKB()

        func runSSE2MOVMSK() throws {
            let psSource = Data([
                0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F,
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80
            ])
            let psMemory = GuestMemory(size: 0x8000)
            precondition(psMemory.write(psSource, offset: 0x2000))
            let psProgram: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x0E,
                0x0F, 0x50, 0xC1,
                0x0F, 0x0B
            ]
            precondition(psMemory.write(Data(psProgram), offset: 0x1000))
            let psInterpreter = X86_64Interpreter(memory: psMemory)
            try psInterpreter.reset(entryPoint: 0x1000)
            let psExit = try psInterpreter.run(maxInstructions: 32)
            precondition(psExit == .unsupportedInstruction(address: 0x1000 + UInt64(psProgram.count - 2)))
            precondition(psInterpreter.registerValue(0) == 9)
            precondition(psInterpreter.xmmRegisterValue(1) == X86_64SIMD128(data: psSource))
            precondition(psInterpreter.conditionFlags == 0x2)

            let pdSource = Data([
                0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7F,
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80
            ])
            let pdMemory = GuestMemory(size: 0x8000)
            precondition(pdMemory.write(pdSource, offset: 0x2000))
            let pdProgram: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x0E,
                0x66, 0x0F, 0x50, 0xC1,
                0x0F, 0x0B
            ]
            precondition(pdMemory.write(Data(pdProgram), offset: 0x1000))
            let pdInterpreter = X86_64Interpreter(memory: pdMemory)
            try pdInterpreter.reset(entryPoint: 0x1000)
            let pdExit = try pdInterpreter.run(maxInstructions: 32)
            precondition(pdExit == .unsupportedInstruction(address: 0x1000 + UInt64(pdProgram.count - 2)))
            precondition(pdInterpreter.registerValue(0) == 2)
            precondition(pdInterpreter.xmmRegisterValue(1) == X86_64SIMD128(data: pdSource))
            precondition(pdInterpreter.conditionFlags == 0x2)

            let extendedMemory = GuestMemory(size: 0x8000)
            precondition(extendedMemory.write(psSource, offset: 0x2000))
            let extendedProgram: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x49, 0xB9, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                0xF3, 0x44, 0x0F, 0x6F, 0x06,
                0x45, 0x0F, 0x50, 0xC8,
                0x0F, 0x0B
            ]
            precondition(extendedMemory.write(Data(extendedProgram), offset: 0x1000))
            let extendedInterpreter = X86_64Interpreter(memory: extendedMemory)
            try extendedInterpreter.reset(entryPoint: 0x1000)
            let extendedExit = try extendedInterpreter.run(maxInstructions: 32)
            precondition(extendedExit == .unsupportedInstruction(address: 0x1000 + UInt64(extendedProgram.count - 2)))
            precondition(extendedInterpreter.registerValue(9) == 9)
            precondition(extendedInterpreter.xmmRegisterValue(8) == X86_64SIMD128(data: psSource))
            precondition(extendedInterpreter.conditionFlags == 0x2)

            let invalidMemory = GuestMemory(size: 0x8000)
            let invalidProgram: [UInt8] = [
                0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
                0x0F, 0x50, 0x00,
                0x0F, 0x0B
            ]
            precondition(invalidMemory.write(Data(invalidProgram), offset: 0x1000))
            let invalidInterpreter = X86_64Interpreter(memory: invalidMemory)
            try invalidInterpreter.reset(entryPoint: 0x1000)
            let invalidExit = try invalidInterpreter.run(maxInstructions: 8)
            precondition(invalidExit == .unsupportedInstruction(address: 0x1000 + 10))
            precondition(invalidInterpreter.registerValue(0) == 0x1122334455667788)
            precondition(invalidInterpreter.conditionFlags == 0x2)
        }
        try runSSE2MOVMSK()

        // PSHUFD selects each destination dword from any source dword via imm8.
        let sse2ShuffleSource = Data((0..<16).map { UInt8($0 + 0x10) })
        func runSSE2ShuffleDwords(_ control: UInt8, memorySource: Bool) throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2ShuffleSource, offset: 0x2000))
            precondition(memory.write(sse2ShuffleSource, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F])
            }
            program.append(contentsOf: [0x66, 0x0F, 0x70, memorySource ? 0x07 : 0xC1, control])
            program.append(contentsOf: [0x0F, 0x0B])
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)
            let sourceWords = (0..<4).map { lane in
                Array(sse2ShuffleSource[(lane * 4)..<(lane * 4 + 4)])
            }
            let expected = (0..<4).flatMap { destinationLane in
                let sourceLane = Int((control >> (destinationLane * 2)) & 0x03)
                return sourceWords[sourceLane]
            }
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expected)))
        }

        for control: UInt8 in [0x1B, 0xE4, 0x00, 0xFF] {
            try runSSE2ShuffleDwords(control, memorySource: false)
            try runSSE2ShuffleDwords(control, memorySource: true)
        }

        let sse2ShuffleWordsDestination = Data((0..<16).map { UInt8(0x20 + $0) })
        let sse2ShuffleWordsSource = Data((0..<16).map { UInt8(0xA0 + $0) })
        func runSSE2ShuffleWords(_ prefix: UInt8, control: UInt8, memorySource: Bool) throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2ShuffleWordsDestination, offset: 0x2000))
            precondition(memory.write(sse2ShuffleWordsSource, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F])
            }
            program.append(contentsOf: [prefix, 0x0F, 0x70, memorySource ? 0x07 : 0xC1, control])
            program.append(contentsOf: [0x0F, 0x0B])
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)

            let usesHighHalf = prefix == 0xF3
            let sourceHalf = usesHighHalf
                ? Array(sse2ShuffleWordsSource.suffix(8))
                : Array(sse2ShuffleWordsSource.prefix(8))
            let sourceWords = (0..<4).map { lane in
                Array(sourceHalf[(lane * 2)..<(lane * 2 + 2)])
            }
            let shuffled = (0..<4).flatMap { destinationLane in
                let sourceLane = Int((control >> (destinationLane * 2)) & 0x03)
                return sourceWords[sourceLane]
            }
            let preserved = usesHighHalf
                ? Array(sse2ShuffleWordsDestination.prefix(8))
                : Array(sse2ShuffleWordsDestination.suffix(8))
            let expected = usesHighHalf ? preserved + shuffled : shuffled + preserved
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expected)))
        }

        for prefix: UInt8 in [0xF2, 0xF3] {
            for control: UInt8 in [0x1B, 0xE4, 0x00, 0xFF] {
                try runSSE2ShuffleWords(prefix, control: control, memorySource: false)
                try runSSE2ShuffleWords(prefix, control: control, memorySource: true)
            }
        }

        let sse2UnpackLeft = Data((0..<16).map { UInt8(0x10 + $0) })
        let sse2UnpackRight = Data((0..<16).map { UInt8(0x80 + $0) })
        func runSSE2Unpack(_ opcode: UInt8, memorySource: Bool) throws {
            let memory = GuestMemory(size: 0x8000)
            precondition(memory.write(sse2UnpackLeft, offset: 0x2000))
            precondition(memory.write(sse2UnpackRight, offset: 0x2010))
            var program: [UInt8] = [
                0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0xF3, 0x0F, 0x6F, 0x06
            ]
            if !memorySource {
                program.append(contentsOf: [0xF3, 0x0F, 0x6F, 0x0F])
            }
            program.append(contentsOf: [0x66, 0x0F, opcode, memorySource ? 0x07 : 0xC1])
            program.append(contentsOf: [0x0F, 0x0B])
            precondition(memory.write(Data(program), offset: 0x1000))
            let interpreter = X86_64Interpreter(memory: memory)
            try interpreter.reset(entryPoint: 0x1000)
            let exit = try interpreter.run(maxInstructions: 32)
            precondition(exit == .unsupportedInstruction(address: 0x1000 + UInt64(program.count - 2)))
            precondition(interpreter.conditionFlags == 0x2)

            let elementBytes: Int
            switch opcode {
            case 0x60, 0x68: elementBytes = 1
            case 0x61, 0x69: elementBytes = 2
            case 0x62, 0x6A: elementBytes = 4
            default: elementBytes = 8
            }
            let laneCount = 16 / elementBytes
            let halfLaneCount = laneCount / 2
            let usesHighHalf = [0x68, 0x69, 0x6A, 0x6D].contains(opcode)
            var expected: [UInt8] = []
            for lane in 0..<halfLaneCount {
                let sourceLane = (usesHighHalf ? halfLaneCount : 0) + lane
                let start = sourceLane * elementBytes
                expected.append(contentsOf: sse2UnpackLeft[start..<(start + elementBytes)])
                expected.append(contentsOf: sse2UnpackRight[start..<(start + elementBytes)])
            }
            precondition(interpreter.xmmRegisterValue(0) == X86_64SIMD128(data: Data(expected)))
        }

        for opcode: UInt8 in [0x60, 0x61, 0x62, 0x68, 0x69, 0x6A, 0x6C, 0x6D] {
            try runSSE2Unpack(opcode, memorySource: false)
            try runSSE2Unpack(opcode, memorySource: true)
        }

        let movsdRegisterMemory = GuestMemory(size: 0x8000)
        let movsdRegisterSource = Data((0..<16).map { UInt8($0 + 1) })
        let movsdRegisterOther = Data((0..<16).map { UInt8($0 + 0x21) })
        precondition(movsdRegisterMemory.write(movsdRegisterSource, offset: 0x2000))
        precondition(movsdRegisterMemory.write(movsdRegisterOther, offset: 0x2010))
        let movsdRegisterProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x06,
            0xF3, 0x0F, 0x6F, 0x0F,
            0xF2, 0x0F, 0x10, 0xC1,
            0x0F, 0x0B
        ]
        precondition(movsdRegisterMemory.write(Data(movsdRegisterProgram), offset: 0x1000))
        let movsdRegisterInterpreter = X86_64Interpreter(memory: movsdRegisterMemory)
        try movsdRegisterInterpreter.reset(entryPoint: 0x1000)
        let movsdRegisterExit = try movsdRegisterInterpreter.run(maxInstructions: 8)
        precondition(movsdRegisterExit == .unsupportedInstruction(address: 0x1020))
        let movsdRegisterResult = movsdRegisterInterpreter.xmmRegisterValue(0)
        precondition(movsdRegisterResult?.low == 0x2827262524232221)
        precondition(movsdRegisterResult?.high == 0x100F0E0D0C0B0A09)

        let movsdMemory = GuestMemory(size: 0x8000)
        precondition(movsdMemory.write(movsdRegisterSource, offset: 0x2000))
        precondition(movsdMemory.write(Data(repeating: 0xAA, count: 16), offset: 0x2010))
        let movsdProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0xBF, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF2, 0x0F, 0x10, 0x06,
            0xF2, 0x0F, 0x11, 0x07,
            0x0F, 0x0B
        ]
        precondition(movsdMemory.write(Data(movsdProgram), offset: 0x1000))
        let movsdInterpreter = X86_64Interpreter(memory: movsdMemory)
        try movsdInterpreter.reset(entryPoint: 0x1000)
        let movsdExit = try movsdInterpreter.run(maxInstructions: 8)
        precondition(movsdExit == .unsupportedInstruction(address: 0x101C))
        precondition(movsdMemory.read(offset: 0x2010, length: 16) ==
                     Data((0..<16).map { $0 < 8 ? UInt8($0 + 1) : 0xAA }))
        let movsdResult = movsdInterpreter.xmmRegisterValue(0)
        precondition(movsdResult?.low == 0x0807060504030201)
        precondition(movsdResult?.high == 0)

        let movapsMemory = GuestMemory(size: 0x8000)
        precondition(movapsMemory.write(Data(simdSourceBytes), offset: 0x2000))
        let movapsProgram: [UInt8] = [
            0x48, 0xBE, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xF3, 0x0F, 0x6F, 0x06,
            0x0F, 0x28, 0xC8,
            0x0F, 0x57, 0xC0,
            0x0F, 0x0B
        ]
        precondition(movapsMemory.write(Data(movapsProgram), offset: 0x1000))
        let movapsInterpreter = X86_64Interpreter(memory: movapsMemory)
        try movapsInterpreter.reset(entryPoint: 0x1000)
        let movapsExit = try movapsInterpreter.run(maxInstructions: 8)
        precondition(movapsExit == .unsupportedInstruction(address: 0x1014))
        precondition(movapsInterpreter.xmmRegisterValue(1) == X86_64SIMD128(data: Data(simdSourceBytes)))
        precondition(movapsInterpreter.xmmRegisterValue(0) == X86_64SIMD128.zero)

        // Legacy scalar MOVSS: register merges preserve upper bits, memory loads clear
        // the upper 96 bits, and memory stores write exactly four bytes.
        let movssInitial = Data((0..<16).map { UInt8($0 + 0x10) })
        let movssSource = Data((0..<16).map { UInt8($0 + 0xA0) })
        let movssMemory = GuestMemory(size: 0x8000)
        precondition(movssMemory.write(movssInitial, offset: 0x2000))
        precondition(movssMemory.write(movssSource, offset: 0x2010))
        precondition(movssMemory.write(Data(repeating: 0xCC, count: 16), offset: 0x2300))
        let movssProgram: [UInt8] = [0x48, 0xbe, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x6f, 0x0e, 0x48, 0xbe, 0x10, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x6f, 0x06, 0xf3, 0x0f, 0x10, 0xc8, 0x48, 0xbf, 0x00, 0x21, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x7f, 0x0f, 0xf3, 0x0f, 0x10, 0x16, 0x48, 0xbf, 0x00, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x7f, 0x17, 0x48, 0xbf, 0x00, 0x23, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x11, 0x07, 0x0f, 0x0b]
        precondition(movssMemory.write(Data(movssProgram), offset: 0x1000))
        let movssInterpreter = X86_64Interpreter(memory: movssMemory)
        try movssInterpreter.reset(entryPoint: 0x1000)
        let movssExit = try movssInterpreter.run(maxInstructions: 64)
        precondition(movssExit == .unsupportedInstruction(address: 0x1000 + UInt64(movssProgram.count - 2)))
        let expectedMOVSSMerge = Data(Array(movssSource.prefix(4)) + Array(movssInitial.dropFirst(4)))
        precondition(movssMemory.read(offset: 0x2100, length: 16) == expectedMOVSSMerge)
        let expectedMOVSSLoad = Data(Array(movssSource.prefix(4)) + Array(repeating: 0, count: 12))
        precondition(movssMemory.read(offset: 0x2200, length: 16) == expectedMOVSSLoad)
        let expectedMOVSSStore = Data(Array(movssSource.prefix(4)) + Array(repeating: 0xCC, count: 12))
        precondition(movssMemory.read(offset: 0x2300, length: 16) == expectedMOVSSStore)
        precondition(movssInterpreter.conditionFlags == 0x2)

        // Legacy scalar MOVSD uses the corresponding 64-bit merge/load/store rules.
        let scalarMOVSDInitial = Data((0..<16).map { UInt8($0 + 0x20) })
        let scalarMOVSDSource = Data((0..<16).map { UInt8($0 + 0xB0) })
        let scalarMOVSDMemory = GuestMemory(size: 0x8000)
        precondition(scalarMOVSDMemory.write(scalarMOVSDInitial, offset: 0x3000))
        precondition(scalarMOVSDMemory.write(scalarMOVSDSource, offset: 0x3010))
        precondition(scalarMOVSDMemory.write(Data(repeating: 0xDD, count: 16), offset: 0x3300))
        let scalarMOVSDProgram: [UInt8] = [0x48, 0xbe, 0x00, 0x30, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x6f, 0x0e, 0x48, 0xbe, 0x10, 0x30, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x6f, 0x06, 0xf2, 0x0f, 0x10, 0xc8, 0x48, 0xbf, 0x00, 0x31, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x7f, 0x0f, 0xf2, 0x0f, 0x10, 0x16, 0x48, 0xbf, 0x00, 0x32, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf3, 0x0f, 0x7f, 0x17, 0x48, 0xbf, 0x00, 0x33, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf2, 0x0f, 0x11, 0x07, 0x0f, 0x0b]
        precondition(scalarMOVSDMemory.write(Data(scalarMOVSDProgram), offset: 0x1000))
        let scalarMOVSDInterpreter = X86_64Interpreter(memory: scalarMOVSDMemory)
        try scalarMOVSDInterpreter.reset(entryPoint: 0x1000)
        let scalarMOVSDExit = try scalarMOVSDInterpreter.run(maxInstructions: 64)
        precondition(scalarMOVSDExit == .unsupportedInstruction(address: 0x1000 + UInt64(scalarMOVSDProgram.count - 2)))
        let expectedScalarMOVSDMerge = Data(Array(scalarMOVSDSource.prefix(8)) + Array(scalarMOVSDInitial.dropFirst(8)))
        precondition(scalarMOVSDMemory.read(offset: 0x3100, length: 16) == expectedScalarMOVSDMerge)
        let expectedScalarMOVSDLoad = Data(Array(scalarMOVSDSource.prefix(8)) + Array(repeating: 0, count: 8))
        precondition(scalarMOVSDMemory.read(offset: 0x3200, length: 16) == expectedScalarMOVSDLoad)
        let expectedScalarMOVSDStore = Data(Array(scalarMOVSDSource.prefix(8)) + Array(repeating: 0xDD, count: 8))
        precondition(scalarMOVSDMemory.read(offset: 0x3300, length: 16) == expectedScalarMOVSDStore)
        precondition(scalarMOVSDInterpreter.conditionFlags == 0x2)

        let misalignedDqaMemory = GuestMemory(size: 0x8000)
        let misalignedDqaProgram: [UInt8] = [
            0x48, 0xBE, 0x01, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x66, 0x0F, 0x6F, 0x06,
            0x0F, 0x0B
        ]
        precondition(misalignedDqaMemory.write(Data(misalignedDqaProgram), offset: 0x1000))
        let misalignedDqaInterpreter = X86_64Interpreter(memory: misalignedDqaMemory)
        try misalignedDqaInterpreter.reset(entryPoint: 0x1000)
        let misalignedDqaExit = try misalignedDqaInterpreter.run(maxInstructions: 8)
        precondition(misalignedDqaExit == .unsupportedInstruction(address: 0x100A))

        let (movd32Interpreter, movd32Exit) = try runProgram([
            0x48, 0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0x78, 0x56, 0x34, 0x12,
            0x66, 0x0F, 0x6E, 0xC0,
            0x66, 0x48, 0x0F, 0x7E, 0xC0,
            0xF4
        ])
        precondition(movd32Exit == .halted)
        precondition(movd32Interpreter.registerValue(0) == 0x0000_0000_FFFF_FFFF)

        let (movq64Interpreter, movq64Exit) = try runProgram([
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x66, 0x48, 0x0F, 0x6E, 0xC0,
            0x66, 0x48, 0x0F, 0x7E, 0xC0,
            0xF4
        ])
        precondition(movq64Exit == .halted)
        precondition(movq64Interpreter.registerValue(0) == 0x1122_3344_5566_7788)

        let (xmm8Interpreter, xmm8Exit) = try runProgram([
            0xB8, 0x21, 0x43, 0x65, 0x87,
            0x66, 0x44, 0x0F, 0x6E, 0xC0,
            0x66, 0x44, 0x0F, 0x7E, 0xC0,
            0xF4
        ])
        precondition(xmm8Exit == .halted)
        precondition(xmm8Interpreter.registerValue(0) == 0x8765_4321)

        // CMPXCHG register forms: equality replaces the destination; mismatch
        // copies the old destination into the accumulator and clears ZF.
        let (cmpxchg32Equal, cmpxchg32EqualExit) = try runProgram([
            0xB8, 0x44, 0x33, 0x22, 0x11,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0xB9, 0x44, 0x33, 0x22, 0x11,
            0x0F, 0xB1, 0xD9,
            0xF4
        ])
        precondition(cmpxchg32EqualExit == .halted)
        precondition(cmpxchg32Equal.registerValue(0) == 0x1122_3344)
        precondition(cmpxchg32Equal.registerValue(1) == 0x5566_7788)
        precondition(cmpxchg32Equal.conditionFlags & 0x40 != 0)

        let (cmpxchg32Mismatch, cmpxchg32MismatchExit) = try runProgram([
            0xB8, 0xDD, 0xCC, 0xBB, 0xAA,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0xB9, 0x44, 0x33, 0x22, 0x11,
            0x0F, 0xB1, 0xD9,
            0xF4
        ])
        precondition(cmpxchg32MismatchExit == .halted)
        precondition(cmpxchg32Mismatch.registerValue(0) == 0x1122_3344)
        precondition(cmpxchg32Mismatch.registerValue(1) == 0x1122_3344)
        precondition(cmpxchg32Mismatch.conditionFlags & 0x40 == 0)

        let (cmpxchg8Equal, cmpxchg8EqualExit) = try runProgram([
            0xB0, 0x12, 0xB3, 0x34, 0xB1, 0x12,
            0x0F, 0xB0, 0xD9, 0xF4
        ])
        precondition(cmpxchg8EqualExit == .halted)
        precondition(cmpxchg8Equal.registerValue(0) == 0x12)
        precondition(cmpxchg8Equal.registerValue(1) == 0x34)
        precondition(cmpxchg8Equal.conditionFlags & 0x40 != 0)

        let (cmpxchg16Equal, cmpxchg16EqualExit) = try runProgram([
            0x48, 0xB8, 0x34, 0x12, 0xCC, 0xCC, 0xBB, 0xBB, 0xAA, 0xAA,
            0x48, 0xBB, 0x78, 0x56, 0x33, 0x33, 0x22, 0x22, 0x11, 0x11,
            0x48, 0xB9, 0x34, 0x12, 0xBB, 0xBB, 0xAA, 0xAA, 0x99, 0x99,
            0x66, 0x0F, 0xB1, 0xD9,
            0xF4
        ])
        precondition(cmpxchg16EqualExit == .halted)
        precondition(cmpxchg16Equal.registerValue(0) == 0xAAAA_BBBB_CCCC_1234)
        precondition(cmpxchg16Equal.registerValue(1) == 0x9999_AAAA_BBBB_5678)
        precondition(cmpxchg16Equal.conditionFlags & 0x40 != 0)

        let (cmpxchg64Extended, cmpxchg64ExtendedExit) = try runProgram([
            0x48, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x49, 0xB8, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11,
            0x49, 0xB9, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x4D, 0x0F, 0xB1, 0xC8,
            0xF4
        ])
        precondition(cmpxchg64ExtendedExit == .halted)
        precondition(cmpxchg64Extended.registerValue(0) == 0x1122_3344_5566_7788)
        precondition(cmpxchg64Extended.registerValue(8) == 0x8877_6655_4433_2211)
        precondition(cmpxchg64Extended.conditionFlags & 0x40 != 0)

        // XADD returns the old destination in its source register and sets
        // arithmetic flags at byte, word, dword and qword widths.
        let (xadd32, xadd32Exit) = try runProgram([
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0xBB, 0x07, 0x00, 0x00, 0x00,
            0x0F, 0xC1, 0xD8,
            0xF4
        ])
        precondition(xadd32Exit == .halted)
        precondition(xadd32.registerValue(0) == 12)
        precondition(xadd32.registerValue(3) == 5)

        let (xadd8, xadd8Exit) = try runProgram([
            0xB0, 0xFE, 0xB3, 0x05,
            0x0F, 0xC0, 0xD8,
            0xF4
        ])
        precondition(xadd8Exit == .halted)
        precondition(xadd8.registerValue(0) == 0x03)
        precondition(xadd8.registerValue(3) == 0xFE)
        precondition(xadd8.conditionFlags & 0x01 != 0)

        let (xadd16, xadd16Exit) = try runProgram([
            0x48, 0xB8, 0xFE, 0xFF, 0xCC, 0xCC, 0xBB, 0xBB, 0xAA, 0xAA,
            0x48, 0xBB, 0x05, 0x00, 0x33, 0x33, 0x22, 0x22, 0x11, 0x11,
            0x66, 0x0F, 0xC1, 0xD8,
            0xF4
        ])
        precondition(xadd16Exit == .halted)
        precondition(xadd16.registerValue(0) == 0xAAAA_BBBB_CCCC_0003)
        precondition(xadd16.registerValue(3) == 0x1111_2222_3333_FFFE)
        precondition(xadd16.conditionFlags & 0x01 != 0)

        let (xadd64, xadd64Exit) = try runProgram([
            0x48, 0xB8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F,
            0x48, 0xBB, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x48, 0x0F, 0xC1, 0xD8,
            0xF4
        ])
        precondition(xadd64Exit == .halted)
        precondition(xadd64.registerValue(0) == 0x8000_0000_0000_0000)
        precondition(xadd64.registerValue(3) == 0x7FFF_FFFF_FFFF_FFFF)
        precondition(xadd64.conditionFlags & 0x800 != 0)

        // LOCK memory forms validate write permissions and preserve state on faults.
        let lockedCmpxchgMemory = GuestMemory(size: 0x4000)
        precondition(lockedCmpxchgMemory.writeUInt32(0x1122_3344, offset: 0x2000))
        let lockedCmpxchgProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x44, 0x33, 0x22, 0x11,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0xF0, 0x0F, 0xB1, 0x1F,
            0xF4
        ]
        precondition(lockedCmpxchgMemory.write(Data(lockedCmpxchgProgram), offset: 0x1000))
        let lockedCmpxchgInterpreter = X86_64Interpreter(memory: lockedCmpxchgMemory)
        try lockedCmpxchgInterpreter.reset(entryPoint: 0x1000)
        let lockedCmpxchgExit = try lockedCmpxchgInterpreter.run(maxInstructions: 32)
        precondition(lockedCmpxchgExit == .halted)
        precondition(lockedCmpxchgMemory.readUInt32(offset: 0x2000) == 0x5566_7788)
        precondition(lockedCmpxchgInterpreter.registerValue(0) == 0x1122_3344)
        precondition(lockedCmpxchgInterpreter.conditionFlags & 0x40 != 0)

        let lockedXaddMemory = GuestMemory(size: 0x4000)
        precondition(lockedXaddMemory.writeUInt32(10, offset: 0x2000))
        let lockedXaddProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x03, 0x00, 0x00, 0x00,
            0xF0, 0x0F, 0xC1, 0x07,
            0xF4
        ]
        precondition(lockedXaddMemory.write(Data(lockedXaddProgram), offset: 0x1000))
        let lockedXaddInterpreter = X86_64Interpreter(memory: lockedXaddMemory)
        try lockedXaddInterpreter.reset(entryPoint: 0x1000)
        let lockedXaddExit = try lockedXaddInterpreter.run(maxInstructions: 32)
        precondition(lockedXaddExit == .halted)
        precondition(lockedXaddMemory.readUInt32(offset: 0x2000) == 13)
        precondition(lockedXaddInterpreter.registerValue(0) == 10)

        let invalidLockedRegister = try runProgram([
            0xB8, 0x01, 0x00, 0x00, 0x00,
            0xBB, 0x02, 0x00, 0x00, 0x00,
            0xF0, 0x0F, 0xB1, 0xD9,
            0xF4
        ])
        precondition(invalidLockedRegister.1 == .unsupportedInstruction(address: 10))
        precondition(invalidLockedRegister.0.registerValue(0) == 1)
        precondition(invalidLockedRegister.0.registerValue(3) == 2)
        precondition(invalidLockedRegister.0.registerValue(1) == 0)

        let readOnlyAtomicMemory = GuestMemory(size: 0x4000)
        let readOnlyAtomicProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x44, 0x33, 0x22, 0x11,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0xF0, 0x0F, 0xB1, 0x1F,
            0xF4
        ]
        precondition(readOnlyAtomicMemory.mapTransaction(
            offset: 0x1000, length: 0x1000, permissions: 7, replaceExisting: false
        ) == .success)
        precondition(readOnlyAtomicMemory.mapTransaction(
            offset: 0x2000, length: 0x1000, permissions: 3, replaceExisting: false
        ) == .success)
        precondition(readOnlyAtomicMemory.write(Data(readOnlyAtomicProgram), offset: 0x1000))
        precondition(readOnlyAtomicMemory.writeUInt32(0x1122_3344, offset: 0x2000))
        precondition(readOnlyAtomicMemory.protect(offset: 0x1000, length: 0x1000, permissions: 5))
        precondition(readOnlyAtomicMemory.protect(offset: 0x2000, length: 0x1000, permissions: 1))
        let readOnlyAtomicInterpreter = X86_64Interpreter(memory: readOnlyAtomicMemory)
        try readOnlyAtomicInterpreter.reset(entryPoint: 0x1000)
        let readOnlyAtomicExit = try readOnlyAtomicInterpreter.run(maxInstructions: 32)
        precondition(readOnlyAtomicExit == .memoryFault(address: 0x2000))
        precondition(readOnlyAtomicInterpreter.registerValue(0) == 0x1122_3344)
        precondition(readOnlyAtomicInterpreter.conditionFlags == 0x2)
        precondition(readOnlyAtomicMemory.readUInt32(offset: 0x2000) == 0x1122_3344)

        let readOnlyAtomicFailureMemory = GuestMemory(size: 0x4000)
        let readOnlyAtomicFailureProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0xDD, 0xCC, 0xBB, 0xAA,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0xF0, 0x0F, 0xB1, 0x1F,
            0xF4
        ]
        precondition(readOnlyAtomicFailureMemory.mapTransaction(
            offset: 0x1000, length: 0x1000, permissions: 7, replaceExisting: false
        ) == .success)
        precondition(readOnlyAtomicFailureMemory.mapTransaction(
            offset: 0x2000, length: 0x1000, permissions: 3, replaceExisting: false
        ) == .success)
        precondition(readOnlyAtomicFailureMemory.write(Data(readOnlyAtomicFailureProgram), offset: 0x1000))
        precondition(readOnlyAtomicFailureMemory.writeUInt32(0x1122_3344, offset: 0x2000))
        precondition(readOnlyAtomicFailureMemory.protect(offset: 0x1000, length: 0x1000, permissions: 5))
        precondition(readOnlyAtomicFailureMemory.protect(offset: 0x2000, length: 0x1000, permissions: 1))
        let readOnlyAtomicFailureInterpreter = X86_64Interpreter(memory: readOnlyAtomicFailureMemory)
        try readOnlyAtomicFailureInterpreter.reset(entryPoint: 0x1000)
        let readOnlyAtomicFailureExit = try readOnlyAtomicFailureInterpreter.run(maxInstructions: 32)
        precondition(readOnlyAtomicFailureExit == .memoryFault(address: 0x2000))
        precondition(readOnlyAtomicFailureInterpreter.registerValue(0) == 0xAABB_CCDD)
        precondition(readOnlyAtomicFailureInterpreter.conditionFlags == 0x2)
        precondition(readOnlyAtomicFailureMemory.readUInt32(offset: 0x2000) == 0x1122_3344)

        let writableCmpxchgFailureMemory = GuestMemory(size: 0x4000)
        let writableCmpxchgFailureProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0xDD, 0xCC, 0xBB, 0xAA,
            0xBB, 0x88, 0x77, 0x66, 0x55,
            0x0F, 0xB1, 0x1F,
            0xF4
        ]
        precondition(writableCmpxchgFailureMemory.write(Data(writableCmpxchgFailureProgram), offset: 0x1000))
        precondition(writableCmpxchgFailureMemory.writeUInt32(0x1122_3344, offset: 0x2000))
        let writableCmpxchgGeneration = writableCmpxchgFailureMemory.mutationGeneration
        let writableCmpxchgFailureInterpreter = X86_64Interpreter(memory: writableCmpxchgFailureMemory)
        try writableCmpxchgFailureInterpreter.reset(entryPoint: 0x1000)
        let writableCmpxchgFailureExit = try writableCmpxchgFailureInterpreter.run(maxInstructions: 32)
        precondition(writableCmpxchgFailureExit == .halted)
        precondition(writableCmpxchgFailureInterpreter.registerValue(0) == 0x1122_3344)
        precondition(writableCmpxchgFailureInterpreter.conditionFlags & 0x40 == 0)
        precondition(writableCmpxchgFailureMemory.readUInt32(offset: 0x2000) == 0x1122_3344)
        precondition(writableCmpxchgFailureMemory.mutationGeneration == (writableCmpxchgGeneration &+ 1))

        let readOnlyXaddMemory = GuestMemory(size: 0x4000)
        let readOnlyXaddProgram: [UInt8] = [
            0x48, 0xBF, 0x00, 0x20, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0xB8, 0x03, 0x00, 0x00, 0x00,
            0xBB, 0x01, 0x00, 0x00, 0x00,
            0xBA, 0x02, 0x00, 0x00, 0x00,
            0x39, 0xD3,
            0xF0, 0x0F, 0xC1, 0x07,
            0xF4
        ]
        precondition(readOnlyXaddMemory.mapTransaction(
            offset: 0x1000, length: 0x1000, permissions: 7, replaceExisting: false
        ) == .success)
        precondition(readOnlyXaddMemory.mapTransaction(
            offset: 0x2000, length: 0x1000, permissions: 3, replaceExisting: false
        ) == .success)
        precondition(readOnlyXaddMemory.write(Data(readOnlyXaddProgram), offset: 0x1000))
        precondition(readOnlyXaddMemory.writeUInt32(10, offset: 0x2000))
        precondition(readOnlyXaddMemory.protect(offset: 0x1000, length: 0x1000, permissions: 5))
        precondition(readOnlyXaddMemory.protect(offset: 0x2000, length: 0x1000, permissions: 1))
        let readOnlyXaddInterpreter = X86_64Interpreter(memory: readOnlyXaddMemory)
        try readOnlyXaddInterpreter.reset(entryPoint: 0x1000)
        let readOnlyXaddExit = try readOnlyXaddInterpreter.run(maxInstructions: 32)
        precondition(readOnlyXaddExit == .memoryFault(address: 0x2000))
        precondition(readOnlyXaddInterpreter.registerValue(0) == 3)
        precondition(readOnlyXaddInterpreter.registerValue(3) == 1)
        precondition(readOnlyXaddInterpreter.registerValue(2) == 2)
        precondition(readOnlyXaddInterpreter.conditionFlags & 0x01 != 0)
        precondition(readOnlyXaddInterpreter.conditionFlags & 0x40 == 0)
        precondition(readOnlyXaddMemory.readUInt32(offset: 0x2000) == 10)

        let (xaddAlias, xaddAliasExit) = try runProgram([
            0xB8, 0x05, 0x00, 0x00, 0x00,
            0x0F, 0xC1, 0xC0,
            0xF4
        ])
        precondition(xaddAliasExit == .halted)
        precondition(xaddAlias.registerValue(0) == 10)

        print("x86-64 interpreter register, CMPXCHG/XADD, SSE2 XMM moves/bitwise/packed arithmetic/packed compare/MOVMSKPS/MOVMSKPD/PMOVMSKB/PSLLDQ/PSRLDQ/PSHUFD/PSHUFLW/PSHUFHW/PUNPCKBWDQ/XOR/MOVD/MOVQ, memory addressing, REP MOVS/CMPS/STOS/LODS/SCAS, FS/GS arch_prctl, 16-bit operand reads, ALU flags, stack frames, indirect control flow, instruction windows, brk syscall, budget and fault tests passed")
    }
}
