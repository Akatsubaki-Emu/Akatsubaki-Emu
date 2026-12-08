import Foundation
import Dispatch

// Minimal host-only configuration and device bridge adapters. The execution
// engine under test is the production GuestMachine and native GuestMemory.
struct VMConfiguration {
    enum Architecture: String {
        case x86_64
        case arm64
        case riscv64
    }

    let architecture: Architecture
    let memoryMB: Int
}

final class HostDeviceBridge {
    struct DeviceInfo {
        let name: String
        let model: String
        let systemVersion: String
    }

    static let shared = HostDeviceBridge()

    func deviceInfo() -> DeviceInfo {
        DeviceInfo(name: "CI", model: "CI", systemVersion: "test")
    }

    func readSharedFile(relativePath: String) throws -> Data {
        throw NSError(domain: "HostDeviceBridgeStub", code: 1)
    }

    func writeSharedFile(_ data: Data, relativePath: String) throws {}
}
 
private enum RecordingLinuxBackendError: Error {
    case fileSystemSetup
}

private final class RecordingLinuxBackend: GuestLinuxUserModeBackend {
    let architecture: VMConfiguration.Architecture = .x86_64
    private let failFileSystemConfiguration: Bool
    private(set) var instructionCount: UInt64 = 0
    private(set) var resetEntryPoint: UInt64?
    private(set) var initialStackPointer: UInt64?
    private(set) var programBreak: UInt64?
    private(set) var stackBase: UInt64?
    private(set) var initialFSBase: UInt64?
    private(set) var rootDirectory: URL?
    private(set) var workingDirectory: URL?
    private(set) var fileSystemResetCount = 0
    private(set) var runCount = 0
    private(set) var stopCount = 0
    private(set) var resumeCount = 0

    init(failFileSystemConfiguration: Bool = false) {
        self.failFileSystemConfiguration = failFileSystemConfiguration
    }

    func reset(entryPoint: UInt64) throws { resetEntryPoint = entryPoint }
    func setInitialStackPointer(_ pointer: UInt64) throws { initialStackPointer = pointer }
    func configureLinuxProcess(programBreak: UInt64, stackBase: UInt64) throws {
        self.programBreak = programBreak
        self.stackBase = stackBase
    }
    func run(maxInstructions: UInt64) throws -> GuestCPUExit {
        runCount += 1
        return .instructionLimit
    }
    func requestStop() { stopCount += 1 }
    func requestPause() {}
    func resume() { resumeCount += 1 }
    func setInitialFSBase(_ base: UInt64) throws { initialFSBase = base }
    func configureLinuxFileSystem(rootDirectory: URL, workingDirectory: URL) throws {
        if failFileSystemConfiguration { throw RecordingLinuxBackendError.fileSystemSetup }
        self.rootDirectory = rootDirectory
        self.workingDirectory = workingDirectory
    }
    func resetLinuxFileSystem() { fileSystemResetCount += 1 }
    func enqueueStandardInput(_ data: Data) -> Int { data.count }
    func closeStandardInput() {}
}

private final class GuestRunResult: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Result<GuestCPUExit, Error>?

    func set(_ result: Result<GuestCPUExit, Error>) {
        lock.lock()
        storage = result
        lock.unlock()
    }

    func get() -> Result<GuestCPUExit, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ message: String) {
        lock.lock()
        storage.append(message)
        lock.unlock()
    }

    func guestStdout() -> String {
        lock.lock()
        defer { lock.unlock() }
        let prefix = "[guest stdout] "
        return storage.compactMap { message in
            guard message.hasPrefix(prefix) else { return nil }
            return String(message.dropFirst(prefix.count))
        }.joined()
    }

    func waitForMarker(_ marker: String, occurrences: Int = 1, timeout: TimeInterval = 3) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let count = guestStdout().components(separatedBy: marker).count - 1
            if count >= occurrences { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw NSError(
            domain: "NativeGuestMachineSmoke",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Guest stdout did not contain marker \(marker) \(occurrences) time(s)."]
        )
    }
}

private final class NoJITFallbackAOTExecutor: KenranButoAOTExecuting {
    private(set) var availabilityChecks = 0
    private(set) var executeAttempts = 0

    var isAvailable: Bool { false }

    func refreshAvailability() -> Bool {
        availabilityChecks += 1
        return false
    }

    func execute(
        guestCode: Data,
        registers: inout [UInt64],
        rip: UInt64,
        rflags: UInt64,
        fsBase: UInt64,
        gsBase: UInt64,
        memory: GuestMemory,
        maximumInstructions: Int
    ) -> KenranButoAOTExecutionResult? {
        executeAttempts += 1
        return nil
    }

    func invalidateAll() {}
}

private final class AvailableDecliningAOTExecutor: KenranButoAOTExecuting {
    private(set) var availabilityChecks = 0
    private(set) var executeRIPs: [UInt64] = []

    var isAvailable: Bool { true }

    func refreshAvailability() -> Bool {
        availabilityChecks += 1
        return true
    }

    func execute(
        guestCode: Data,
        registers: inout [UInt64],
        rip: UInt64,
        rflags: UInt64,
        fsBase: UInt64,
        gsBase: UInt64,
        memory: GuestMemory,
        maximumInstructions: Int
    ) -> KenranButoAOTExecutionResult? {
        executeRIPs.append(rip)
        return nil
    }

    func invalidateAll() {}
}

@main
struct NativeGuestMachineSmoke {
    private static func runToExit(_ machine: GuestMachine) throws -> GuestCPUExit {
        for _ in 0..<4 {
            let result = try machine.runBatch(maxInstructions: 256)
            if result != .instructionLimit { return result }
        }
        throw NSError(
            domain: "NativeGuestMachineSmoke",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Guest did not exit within four 256-instruction batches."]
        )
    }

    private static func testBackendSwitchRestoresLinuxProcessContext() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoBackendSwitch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("backend-switch-smoke.elf")
        try LinuxRuntimeSmokeGuest.makeELF().write(to: executable, options: .atomic)
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024)
        )
        let image = try machine.loadELFImage(at: executable, workingDirectory: directory)
        let replacement = RecordingLinuxBackend()
        try machine.installCPUBackend(replacement)

        precondition(replacement.resetEntryPoint == image.entryPoint,
                     "Replacement Linux backend did not receive the loaded ELF entry point")
        precondition(replacement.initialStackPointer != nil,
                     "Replacement Linux backend did not receive the Linux process stack")
        precondition(replacement.programBreak != nil && replacement.stackBase != nil,
                     "Replacement Linux backend did not receive the Linux process memory bounds")
        precondition(replacement.rootDirectory?.standardizedFileURL == directory.standardizedFileURL,
                     "Replacement Linux backend did not receive the imported guest filesystem root")
        precondition(replacement.workingDirectory?.standardizedFileURL == directory.standardizedFileURL,
                     "Replacement Linux backend did not receive the guest working directory")
        precondition(machine.state == .configured,
                     "GuestMachine did not return to configured state after backend replacement")

        let failingReplacement = RecordingLinuxBackend(failFileSystemConfiguration: true)
        do {
            try machine.installCPUBackend(failingReplacement)
            preconditionFailure("GuestMachine installed a backend whose Linux filesystem setup failed")
        } catch RecordingLinuxBackendError.fileSystemSetup {
            // A partially prepared replacement must never become the active CPU.
        } catch {
            throw error
        }
        precondition(failingReplacement.resumeCount == 0,
                     "GuestMachine resumed a backend whose Linux filesystem setup failed")
        precondition(replacement.stopCount == 0,
                     "GuestMachine stopped the active backend before replacement setup succeeded")
        precondition(machine.state == .configured,
                     "Failed backend setup changed the active guest session state")
        _ = try machine.runBatch(maxInstructions: 1)
        precondition(replacement.runCount == 1,
                     "The active backend did not remain usable after replacement setup failed")

        let rejectedReplacement = RecordingLinuxBackend()
        do {
            try machine.installCPUBackend(rejectedReplacement)
            preconditionFailure("GuestMachine replaced a backend after guest execution had started")
        } catch GuestEngineError.invalidState(let detail) {
            precondition(detail.contains("after execution starts"),
                         "Backend replacement returned an unrelated invalid-state error")
        } catch {
            throw error
        }
        precondition(rejectedReplacement.resetEntryPoint == nil,
                     "Rejected backend replacement was partially initialized")
        let continuedExit = try machine.runBatch(maxInstructions: 1)
        precondition(continuedExit == .instructionLimit,
                     "The original backend was not preserved after rejecting a late replacement")
        precondition(replacement.runCount == 2,
                     "The active backend stopped running after a late replacement was rejected")

        try machine.reset(entryPoint: image.entryPoint)
        let resetReplacement = RecordingLinuxBackend()
        try machine.installCPUBackend(resetReplacement)
        precondition(resetReplacement.resetEntryPoint == image.entryPoint,
                     "Explicit guest reset did not re-enable safe backend replacement")
        precondition(resetReplacement.rootDirectory?.standardizedFileURL == directory.standardizedFileURL,
                     "Backend replacement after reset did not restore the guest filesystem")
        machine.stop()
        precondition(resetReplacement.fileSystemResetCount == 1,
                     "GuestMachine did not release the replacement backend's filesystem state")
        print("GuestMachine restored Linux process context and rejected backend swaps after execution until reset")
    }

    private static func testBuiltInLinuxRuntimeSelfTest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoBuiltInSmoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("kenran-buto-runtime-smoke.elf")
        try LinuxRuntimeSmokeGuest.makeELF().write(to: executable, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let configuration = VMConfiguration(architecture: .x86_64, memoryMB: 256)
        let machine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024)
        )
        precondition(machine.memory.isAvailable, "Built-in smoke GuestMemory initialization failed")
        let image = try machine.loadELFImage(
            at: executable,
            arguments: [executable.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: directory
        )
        precondition(image.entryPoint == 0x400200, "Built-in Linux smoke guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "Built-in Linux runtime self-test guest did not exit successfully")
        try capture.waitForMarker("KENRAN_BUTO_RUNTIME_OK", occurrences: 1)
        precondition(capture.guestStdout() == "Linuxx86_64" + LinuxRuntimeSmokeGuest.outputText,
                     "Built-in Linux runtime self-test output did not match its expected syscall results")
        precondition(machine.memory.readByte(offset: 0x401000) == 0x4C,
                     "Built-in smoke uname sysname was not written to the RW data segment")
        precondition(machine.memory.readByte(offset: 0x401104) == 0x78,
                     "Built-in smoke uname machine was not written to the RW data segment")
        precondition(machine.memory.readByte(offset: 0x400300) == 0x4B,
                     "Built-in smoke marker was not present in the RX segment")
        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "Built-in Linux runtime self-test did not release guest memory after exit")
        precondition(machine.memory.readByte(offset: 0x401000) == 0,
                     "Built-in smoke data page was not cleared after stop")
        precondition(machine.memory.readByte(offset: 0x400200) == 0,
                     "Built-in smoke code page was not cleared after stop")
        print("Built-in iOS Linux runtime self-test ELF executed through GuestMachine: uname, write, exit and cleanup passed")
    }

    private static func testBuiltInSSE2HybridFallback() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoSSE2Fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("kenran-buto-sse2-fallback.elf")
        try LinuxRuntimeSmokeGuest.makeSSE2FallbackELF().write(to: executable, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let aot = AvailableDecliningAOTExecutor()
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: aot
        )
        precondition(machine.memory.isAvailable, "SSE2 fallback GuestMemory initialization failed")
        let image = try machine.loadELFImage(
            at: executable,
            arguments: [executable.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: directory
        )
        precondition(image.entryPoint == 0x400200, "SSE2 fallback guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "SSE2 interpreter fallback guest did not exit successfully")
        try capture.waitForMarker("KENRAN_BUTO_SSE2_FALLBACK_OK", timeout: 5)
        precondition(capture.guestStdout() == LinuxRuntimeSmokeGuest.sse2FallbackOutputText,
                     "SSE2 fallback guest output did not match its marker")
        precondition(aot.availabilityChecks > 0,
                     "Hybrid runtime did not observe the available AOT executor")
        precondition(!aot.executeRIPs.contains(image.entryPoint),
                     "AOT executor was offered the unsupported PXOR instruction")
        precondition(!aot.executeRIPs.contains(image.entryPoint + 4),
                     "AOT executor was offered the unsupported MOVDQU instruction")
        precondition(aot.executeRIPs.contains(image.entryPoint + 12),
                     "AOT executor was not consulted for the following scalar instruction")
        for offset in 0..<16 {
            precondition(machine.memory.readByte(offset: 0x401000 + UInt64(offset)) == 0,
                         "SSE2 PXOR/MOVDQU did not zero the guest data vector")
        }
        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "SSE2 fallback GuestMachine did not release guest pages")
        print("SSE2 PXOR/MOVDQU executed through interpreter fallback while AOT was available")
    }


    private static func testBuiltInScalarSSEFallback() throws {
        let executable = FileManager.default.temporaryDirectory
            .appendingPathComponent("kenran-buto-scalar-sse-fallback-\(UUID().uuidString).elf")
        try LinuxRuntimeSmokeGuest.makeScalarSSEFallbackELF().write(to: executable, options: .atomic)
        defer { try? FileManager.default.removeItem(at: executable) }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let aot = AvailableDecliningAOTExecutor()
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: aot
        )
        precondition(machine.memory.isAvailable, "Scalar SSE GuestMachine memory initialization failed")
        let image = try machine.loadELFImage(at: executable)
        precondition(image.entryPoint == 0x400200, "Scalar SSE guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "Scalar SSE GuestMachine guest did not exit successfully")
        precondition(aot.availabilityChecks > 0,
                     "Scalar SSE guest did not check the available AOT executor")
        precondition(!aot.executeRIPs.contains(image.entryPoint),
                     "AOT executor was offered the unsupported first MOVDQU instruction")
        precondition(aot.executeRIPs.contains(image.entryPoint + 0x70),
                     "AOT executor was not consulted after the interpreter handled the scalar SSE block")

        let sourceA = Data((0..<16).map { UInt8(0x10 + $0) })
        let sourceB = Data((0..<16).map { UInt8(0x20 + $0) })
        let untouched = Data(repeating: 0xA5, count: 16)
        precondition(
            machine.memory.read(offset: 0x401020, length: 16) ==
                Data(Array(sourceB.prefix(4)) + Array(sourceA.dropFirst(4))),
            "GuestMachine MOVSS register form did not preserve the destination upper 96 bits"
        )
        precondition(
            machine.memory.read(offset: 0x401030, length: 16) ==
                Data(Array(sourceB.prefix(8)) + Array(sourceA.dropFirst(8))),
            "GuestMachine MOVSD register form did not preserve the destination upper 64 bits"
        )
        precondition(
            machine.memory.read(offset: 0x401040, length: 16) ==
                Data(Array(sourceB.prefix(4)) + Array(repeating: 0, count: 12)),
            "GuestMachine MOVSS memory load did not clear the upper 96 bits"
        )
        precondition(
            machine.memory.read(offset: 0x401050, length: 16) ==
                Data(Array(sourceB.prefix(8)) + Array(repeating: 0, count: 8)),
            "GuestMachine MOVSD memory load did not clear the upper 64 bits"
        )
        precondition(
            machine.memory.read(offset: 0x401060, length: 16) ==
                Data(Array(sourceB.prefix(4)) + Array(untouched.suffix(12))),
            "GuestMachine MOVSS memory store overwrote bytes beyond its four-byte width"
        )
        precondition(
            machine.memory.read(offset: 0x401070, length: 16) ==
                Data(Array(sourceA.prefix(4)) + Array(repeating: 0, count: 4) + Array(untouched.suffix(8))),
            "GuestMachine MOVSD memory store overwrote bytes beyond its eight-byte width"
        )

        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "Scalar SSE GuestMachine stop did not release guest pages")
        print("GuestMachine verified MOVSS/MOVSD register merges, memory-load zeroing and exact-width stores")
    }


    private static func testBuiltInPackedSSE2Fallback() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoPackedSSE2Fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("kenran-buto-packed-sse2-fallback.elf")
        try LinuxRuntimeSmokeGuest.makePackedSSE2FallbackELF().write(to: executable, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let noJIT = NoJITFallbackAOTExecutor()
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: noJIT
        )
        precondition(machine.memory.isAvailable, "Packed SSE2 GuestMachine memory initialization failed")
        let image = try machine.loadELFImage(
            at: executable,
            arguments: [executable.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: directory
        )
        precondition(image.entryPoint == 0x400200, "Packed SSE2 guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "Packed SSE2 interpreter guest did not exit successfully")
        try capture.waitForMarker("KENRAN_BUTO_PACKED_SSE2_OK", timeout: 5)
        precondition(
            capture.guestStdout() == LinuxRuntimeSmokeGuest.packedSSE2FallbackOutputText,
            "Packed SSE2 guest output did not match its marker"
        )
        precondition(noJIT.availabilityChecks > 0,
                     "Packed SSE2 GuestMachine did not check AOT availability")
        precondition(noJIT.executeAttempts == 0,
                     "Packed SSE2 GuestMachine attempted native execution without JIT")

        let left = (0..<16).map { UInt8(0xF0 + $0) }
        let right: [UInt8] = [
            0x0F, 0x1E, 0x2D, 0x3C, 0xF4, 0xF5, 0xF6, 0xF7,
            0x87, 0x96, 0xA5, 0xB4, 0xFC, 0xFD, 0xFE, 0xFF
        ]
        func packed(_ lhs: [UInt8], _ rhs: [UInt8], laneBytes: Int, subtract: Bool) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: 16)
            let mask = laneBytes == 8 ? UInt64.max : (UInt64(1) << (laneBytes * 8)) - 1
            for start in stride(from: 0, to: 16, by: laneBytes) {
                var lhsLane: UInt64 = 0
                var rhsLane: UInt64 = 0
                for byte in 0..<laneBytes {
                    lhsLane |= UInt64(lhs[start + byte]) << (byte * 8)
                    rhsLane |= UInt64(rhs[start + byte]) << (byte * 8)
                }
                let arithmetic = subtract ? lhsLane &- rhsLane : lhsLane &+ rhsLane
                let value = arithmetic & mask
                for byte in 0..<laneBytes {
                    result[start + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8))
                }
            }
            return result
        }

        func comparePacked(
            _ lhs: [UInt8],
            _ rhs: [UInt8],
            laneBytes: Int,
            signedGreaterThan: Bool
        ) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: 16)
            for start in stride(from: 0, to: 16, by: laneBytes) {
                var lhsLane: UInt64 = 0
                var rhsLane: UInt64 = 0
                for byte in 0..<laneBytes {
                    lhsLane |= UInt64(lhs[start + byte]) << (byte * 8)
                    rhsLane |= UInt64(rhs[start + byte]) << (byte * 8)
                }
                let matches: Bool
                if signedGreaterThan {
                    switch laneBytes {
                    case 1:
                        matches = Int8(bitPattern: UInt8(truncatingIfNeeded: lhsLane)) >
                            Int8(bitPattern: UInt8(truncatingIfNeeded: rhsLane))
                    case 2:
                        matches = Int16(bitPattern: UInt16(truncatingIfNeeded: lhsLane)) >
                            Int16(bitPattern: UInt16(truncatingIfNeeded: rhsLane))
                    default:
                        matches = Int32(bitPattern: UInt32(truncatingIfNeeded: lhsLane)) >
                            Int32(bitPattern: UInt32(truncatingIfNeeded: rhsLane))
                    }
                } else {
                    matches = lhsLane == rhsLane
                }
                result.replaceSubrange(
                    start..<(start + laneBytes),
                    with: repeatElement(matches ? UInt8.max : 0, count: laneBytes)
                )
            }
            return result
        }

        func moveMaskBytes(_ source: [UInt8]) -> [UInt8] {
            let mask = source.enumerated().reduce(UInt32(0)) { partial, item in
                (item.element & 0x80) != 0 ? partial | (UInt32(1) << item.offset) : partial
            }
            let maskBytes = (0..<4).map { UInt8(truncatingIfNeeded: mask >> ($0 * 8)) }
            return maskBytes + [UInt8](repeating: 0xA5, count: 12)
        }

        func shiftBytes(_ source: [UInt8], count: Int, left: Bool) -> [UInt8] {
            guard count < 16 else { return [UInt8](repeating: 0, count: 16) }
            if left {
                return [UInt8](repeating: 0, count: count) + Array(source.prefix(16 - count))
            }
            return Array(source.suffix(16 - count)) + [UInt8](repeating: 0, count: count)
        }

        func unpack(_ lhs: [UInt8], _ rhs: [UInt8], laneBytes: Int, high: Bool) -> [UInt8] {
            let halfLaneCount = 8 / laneBytes
            let firstLane = high ? halfLaneCount : 0
            var result: [UInt8] = []
            for lane in firstLane..<(firstLane + halfLaneCount) {
                let start = lane * laneBytes
                result.append(contentsOf: lhs[start..<(start + laneBytes)])
                result.append(contentsOf: rhs[start..<(start + laneBytes)])
            }
            return result
        }

        func shuffleWords(_ destination: [UInt8], _ source: [UInt8], high: Bool) -> [UInt8] {
            var result = destination
            let start = high ? 8 : 0
            let words = (0..<4).map { index in
                Array(source[(start + index * 2)..<(start + index * 2 + 2)])
            }
            for index in 0..<4 {
                result.replaceSubrange(
                    (start + index * 2)..<(start + index * 2 + 2),
                    with: words[3 - index]
                )
            }
            return result
        }

        let expected: [[UInt8]] = [
            zip(left, right).map { $0 & $1 }, // PAND
            zip(left, right).map { (~$0) & $1 }, // PANDN
            zip(left, right).map { $0 | $1 }, // POR
            packed(left, right, laneBytes: 8, subtract: false), // PADDQ
            packed(left, right, laneBytes: 1, subtract: true), // PSUBB
            packed(left, right, laneBytes: 2, subtract: false), // PADDW memory source
            packed(left, right, laneBytes: 4, subtract: true), // PSUBD memory source
            Array(right[12..<16]) + Array(right[8..<12]) +
                Array(right[4..<8]) + Array(right[0..<4]), // PSHUFD 0x1B
            shuffleWords(left, right, high: false), // PSHUFLW 0x1B
            shuffleWords(left, right, high: true), // PSHUFHW 0x1B
            unpack(left, right, laneBytes: 8, high: false), // PUNPCKLQDQ
            unpack(left, right, laneBytes: 8, high: true), // PUNPCKHQDQ
            unpack(left, right, laneBytes: 1, high: false), // PUNPCKLBW
            unpack(left, right, laneBytes: 1, high: true), // PUNPCKHBW
            unpack(left, right, laneBytes: 2, high: false), // PUNPCKLWD
            unpack(left, right, laneBytes: 2, high: true), // PUNPCKHWD
            unpack(left, right, laneBytes: 4, high: false), // PUNPCKLDQ
            unpack(left, right, laneBytes: 4, high: true), // PUNPCKHDQ
            comparePacked(left, right, laneBytes: 1, signedGreaterThan: true), // PCMPGTB
            comparePacked(left, right, laneBytes: 2, signedGreaterThan: true), // PCMPGTW
            comparePacked(left, right, laneBytes: 4, signedGreaterThan: true), // PCMPGTD
            comparePacked(left, right, laneBytes: 1, signedGreaterThan: false), // PCMPEQB
            comparePacked(left, right, laneBytes: 2, signedGreaterThan: false), // PCMPEQW
            comparePacked(left, right, laneBytes: 4, signedGreaterThan: false), // PCMPEQD
            shiftBytes(left, count: 3, left: true), // PSLLDQ
            shiftBytes(left, count: 5, left: false), // PSRLDQ
            moveMaskBytes(right) // PMOVMSKB EAX, XMM1; store EAX
        ]
        for (index, bytes) in expected.enumerated() {
            let offset = UInt64(0x401020 + index * 0x10)
            precondition(
                machine.memory.read(offset: offset, length: 16) == Data(bytes),
                "Packed SSE2 GuestMachine result \(index) did not match the expected 128-bit value"
            )
        }

        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "Packed SSE2 GuestMachine stop did not release guest pages")
        print("GuestMachine verified 27 packed SSE2 logical, arithmetic, compare, shuffle, unpack, byte-shift and movemask operations with JIT unavailable")
    }

    private static func testBuiltInAtomicInstructionFallback() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoAtomicInstructionFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("kenran-buto-atomic-instructions.elf")
        try LinuxRuntimeSmokeGuest.makeAtomicInstructionELF().write(to: executable, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let noJIT = NoJITFallbackAOTExecutor()
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: noJIT
        )
        precondition(machine.memory.isAvailable, "Atomic GuestMachine memory initialization failed")
        let image = try machine.loadELFImage(
            at: executable,
            arguments: [executable.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: directory
        )
        precondition(image.entryPoint == 0x400200, "Atomic guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "Atomic interpreter guest did not exit successfully")
        try capture.waitForMarker("KENRAN_BUTO_ATOMIC_OK", timeout: 5)
        precondition(
            capture.guestStdout() == LinuxRuntimeSmokeGuest.atomicInstructionOutputText,
            "Atomic guest output did not match its marker"
        )

        let dataAddress: UInt64 = 0x401000
        precondition(machine.memory.read(offset: dataAddress, length: 4) == Data([10, 0, 0, 0]),
                     "LOCK CMPXCHG/XADD did not leave the expected final memory value")
        precondition(machine.memory.read(offset: dataAddress + 4, length: 4) == Data([7, 0, 0, 0]),
                     "LOCK XADD did not return the previous memory value in ECX")
        precondition(machine.memory.read(offset: dataAddress + 8, length: 4) == Data([5, 0, 0, 0]),
                     "Successful LOCK CMPXCHG unexpectedly changed EAX")
        precondition(machine.memory.read(offset: dataAddress + 12, length: 4) == Data([10, 0, 0, 0]),
                     "Failed LOCK CMPXCHG did not copy the old memory value into EAX")
        precondition(machine.memory.read(offset: dataAddress + 16, length: 4) == Data([10, 0, 0, 0]),
                     "Failed LOCK CMPXCHG modified its memory destination")
        precondition(noJIT.availabilityChecks > 0,
                     "Atomic GuestMachine did not check AOT availability")
        precondition(noJIT.executeAttempts == 0,
                     "Atomic GuestMachine attempted native execution without JIT")

        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "Atomic GuestMachine stop did not release guest pages")
        print("GuestMachine verified LOCK CMPXCHG and XADD semantics with JIT unavailable")
    }


    private static func testBuiltInSynchronousSignalDelivery() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KenranButoSignalDelivery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let executable = directory.appendingPathComponent("kenran-buto-signal-delivery.elf")
        try LinuxRuntimeSmokeGuest.makeSignalDeliveryELF().write(to: executable, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)],
            ofItemAtPath: executable.path
        )

        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let noJIT = NoJITFallbackAOTExecutor()
        let machine = GuestMachine(
            configuration: VMConfiguration(architecture: .x86_64, memoryMB: 256),
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: noJIT
        )
        precondition(machine.memory.isAvailable, "Signal GuestMachine memory initialization failed")
        let image = try machine.loadELFImage(
            at: executable,
            arguments: [executable.lastPathComponent],
            environment: ["PATH": "/bin"],
            workingDirectory: directory
        )
        precondition(image.entryPoint == 0x400200, "Signal guest entry point changed")
        let exit = try runToExit(machine)
        precondition(exit == .exited(0), "Synchronous signal guest did not return to exit(0)")
        try capture.waitForMarker("KENRAN_BUTO_SIGFPE_RETURN_OK", timeout: 5)
        let actualSignalOutput = capture.guestStdout()
        let alternateStackRSP = machine.memory.readUInt64(offset: 0x401200)
        let usedAlternateStack = alternateStackRSP.map {
            $0 >= 0x401800 && $0 < 0x402000
        } ?? false
        if actualSignalOutput != LinuxRuntimeSmokeGuest.signalDeliveryOutputText || !usedAlternateStack {
            print(
                "Signal smoke diagnostic: exit=\(exit), expected=\(String(reflecting: LinuxRuntimeSmokeGuest.signalDeliveryOutputText)), " +
                "actual=\(String(reflecting: actualSignalOutput)), alternateStackRSP=\(String(describing: alternateStackRSP)), " +
                "guestPages=\(machine.memory.allocatedPageCount)"
            )
        }
        precondition(
            actualSignalOutput == LinuxRuntimeSmokeGuest.signalDeliveryOutputText,
            "Nested SIGFPE/SIGSEGV handlers or rt_sigreturn did not preserve guest execution order"
        )
        guard let alternateStackRSP else {
            preconditionFailure("SIGSEGV handler did not record its stack pointer")
        }
        precondition(
            usedAlternateStack,
            "Nested SIGSEGV handler did not execute on the configured alternate signal stack (RSP=\(alternateStackRSP))"
        )
        precondition(noJIT.availabilityChecks > 0, "Signal guest did not probe no-JIT AOT availability")
        precondition(noJIT.executeAttempts == 0, "Signal guest attempted native execution without JIT")

        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0,
                     "Signal GuestMachine stop did not release guest pages")
        print("GuestMachine delivered nested SIGFPE/SIGSEGV frames, verified SA_ONSTACK, and restored guest context with rt_sigreturn on the no-JIT interpreter path")
    }

    static func main() throws {
        guard CommandLine.arguments.count == 4 else {
            throw NSError(domain: "NativeGuestMachineSmoke", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Expected runtime, stdin and file-I/O smoke ELF paths."])
        }
        let guestURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let stdinGuestURL = URL(fileURLWithPath: CommandLine.arguments[2])
        let fileIOGuestURL = URL(fileURLWithPath: CommandLine.arguments[3])
        let capture = LogCapture()
        let observer = NotificationCenter.default.addObserver(
            forName: .emulationLogDidWrite,
            object: EmulationLog.shared,
            queue: nil
        ) { notification in
            if let message = notification.userInfo?["message"] as? String {
                capture.append(message)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let configuration = VMConfiguration(architecture: .x86_64, memoryMB: 256)
        let machine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024)
        )
        precondition(machine.memory.isAvailable, "Native GuestMemory initialization failed")

        let image = try machine.loadELFImage(at: guestURL)
        precondition(image.entryPoint == 0x401000, "Unexpected runtime smoke entry point")
        let firstExit = try runToExit(machine)
        precondition(firstExit == .exited(0), "Native GuestMachine did not exit with status 0")
        precondition(machine.state == .stopped, "GuestMachine did not enter stopped state")
        precondition(machine.memory.readByte(offset: 0x402000) == 0x4C, "uname sysname was not written into native guest memory")
        precondition(machine.memory.readByte(offset: 0x402104) == 0x78, "uname machine was not written into native guest memory")
        precondition(machine.memory.readByte(offset: 0x401100) == 0x4B, "Runtime marker is missing from the executable segment")
        precondition(machine.memory.allocatedPageCount > 0, "Guest memory pages were not allocated")
        try capture.waitForMarker("KENRAN_BUTO_RUNTIME_OK", occurrences: 1)
        let firstOutput = capture.guestStdout()
        precondition(firstOutput.contains("Linux"), "Native guest stdout is missing uname sysname")
        precondition(firstOutput.contains("x86_64"), "Native guest stdout is missing uname machine")
        precondition(firstOutput.contains("KENRAN_BUTO_RUNTIME_OK"), "Native guest stdout is missing runtime marker")

        try machine.reset(entryPoint: image.entryPoint)
        let secondExit = try runToExit(machine)
        precondition(secondExit == .exited(0), "Second native GuestMachine launch did not exit with status 0")
        try capture.waitForMarker("KENRAN_BUTO_RUNTIME_OK", occurrences: 2)

        machine.stop()
        precondition(machine.memory.allocatedPageCount == 0, "GuestMachine stop did not release native guest pages")
        precondition(machine.memory.readByte(offset: 0x402000) == 0, "Guest data memory was not zeroed after stop")
        precondition(machine.memory.readByte(offset: 0x401000) == 0, "Guest executable memory was not zeroed after stop")

        let stdinMachine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024)
        )
        precondition(stdinMachine.memory.isAvailable, "Native stdin GuestMemory initialization failed")
        let stdinImage = try stdinMachine.loadELFImage(at: stdinGuestURL)
        precondition(stdinImage.entryPoint == 0x401000, "Unexpected stdin smoke entry point")
        let input = Data("hello\n".utf8)
        let stdinResult = GuestRunResult()
        let stdinCompleted = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            do {
                stdinResult.set(.success(try runToExit(stdinMachine)))
            } catch {
                stdinResult.set(.failure(error))
            }
            stdinCompleted.signal()
        }

        do {
            try capture.waitForMarker("KENRAN_BUTO_STDIN_READY", timeout: 5)
        } catch {
            stdinMachine.stop()
            _ = stdinCompleted.wait(timeout: .now() + .seconds(1))
            throw error
        }
        precondition(stdinMachine.enqueueStandardInput(input) == input.count,
                     "Native GuestMachine rejected input for its blocked read(0)")
        guard stdinCompleted.wait(timeout: .now() + .seconds(5)) == .success else {
            stdinMachine.stop()
            _ = stdinCompleted.wait(timeout: .now() + .seconds(1))
            preconditionFailure("Native GuestMachine did not wake blocked read(0) after console input arrived")
        }
        guard let stdinOutcome = stdinResult.get() else {
            preconditionFailure("Native stdin guest did not publish its execution result")
        }
        let stdinExit: GuestCPUExit
        switch stdinOutcome {
        case .success(let exit):
            stdinExit = exit
        case .failure(let error):
            throw error
        }
        precondition(stdinExit == .exited(0), "Native stdin guest did not exit with status 0")
        let readResult = stdinMachine.memory.readUInt64(offset: 0x402010)
        let writeResult = stdinMachine.memory.readUInt64(offset: 0x402018)
        let bufferWord = stdinMachine.memory.readUInt64(offset: 0x402020)
        print("Native stdin diagnostics read=\(String(describing: readResult)) write=\(String(describing: writeResult)) buffer=\(String(describing: bufferWord))")
        precondition(readResult == UInt64(input.count),
                     "Native read(0) returned \(String(describing: readResult)); expected \(input.count)")
        precondition(bufferWord == 0x0000_0A6F_6C6C_6568,
                     "Native read(0) did not place hello\\n in the guest stack buffer")
        precondition(writeResult == UInt64(input.count),
                     "Native write(1) returned \(String(describing: writeResult)); expected \(input.count)")
        // EmulationLog posts asynchronously; wait for the guest's final write
        // before asserting on the captured stream.
        try capture.waitForMarker("KENRAN_BUTO_STDIN_OK", timeout: 3)
        let stdinOutput = capture.guestStdout()
        precondition(stdinOutput.contains("KENRAN_BUTO_STDIN_READY"),
                     "Native GuestMachine did not announce its blocking read(0)")
        precondition(stdinOutput.contains("KENRAN_BUTO_STDIN_ECHO:hello\n"),
                     "Native GuestMachine did not echo asynchronously queued stdin")
        precondition(stdinOutput.contains("KENRAN_BUTO_STDIN_OK"),
                     "Native GuestMachine did not write the stdin completion marker")
        stdinMachine.stop()
        precondition(stdinMachine.memory.allocatedPageCount == 0,
                     "Native stdin GuestMachine stop did not release guest pages")
        print("C-backed GuestMachine woke blocked read(0), echoed asynchronous input and released guest pages")
        let stoppingMachine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024)
        )
        precondition(stoppingMachine.memory.isAvailable, "Native stop GuestMemory initialization failed")
        let stoppingImage = try stoppingMachine.loadELFImage(at: stdinGuestURL)
        precondition(stoppingImage.entryPoint == 0x401000, "Unexpected stdin stop smoke entry point")
        let stoppingResult = GuestRunResult()
        let stoppingRunCompleted = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            do {
                stoppingResult.set(.success(try runToExit(stoppingMachine)))
            } catch {
                stoppingResult.set(.failure(error))
            }
            stoppingRunCompleted.signal()
        }

        do {
            try capture.waitForMarker("KENRAN_BUTO_STDIN_READY", occurrences: 2, timeout: 5)
        } catch {
            stoppingMachine.stop()
            _ = stoppingRunCompleted.wait(timeout: .now() + .seconds(1))
            throw error
        }

        let stoppingCompleted = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            stoppingMachine.stop()
            stoppingCompleted.signal()
        }
        guard stoppingCompleted.wait(timeout: .now() + .seconds(5)) == .success else {
            stoppingMachine.requestStop()
            _ = stoppingRunCompleted.wait(timeout: .now() + .seconds(1))
            preconditionFailure("GuestMachine.stop did not interrupt a blocked read(0)")
        }
        guard stoppingRunCompleted.wait(timeout: .now() + .seconds(5)) == .success else {
            preconditionFailure("Guest execution did not finish after GuestMachine.stop")
        }
        guard let stoppingOutcome = stoppingResult.get() else {
            preconditionFailure("Stopped guest did not publish its execution result")
        }
        switch stoppingOutcome {
        case .success(let exit):
            precondition(exit == .interrupted, "Guest executed post-read instructions after stop")
        case .failure(let error):
            throw error
        }
        precondition(stoppingMachine.state == .stopped, "GuestMachine.stop did not set stopped state")
        precondition(stoppingMachine.memory.allocatedPageCount == 0,
                     "GuestMachine.stop did not release blocked guest pages")
        let completionCount = capture.guestStdout().components(separatedBy: "KENRAN_BUTO_STDIN_OK").count - 1
        precondition(completionCount == 1, "Guest executed the post-read completion write after stop")
        print("C-backed GuestMachine interrupted blocked read(0) before guest code resumed and released guest pages")
        let pauseMachine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024)
        )
        precondition(pauseMachine.memory.isAvailable, "Native pause GuestMemory initialization failed")
        let pauseImage = try pauseMachine.loadELFImage(at: stdinGuestURL)
        precondition(pauseImage.entryPoint == 0x401000, "Unexpected stdin pause smoke entry point")
        let pauseResult = GuestRunResult()
        let pauseRunCompleted = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            do {
                pauseResult.set(.success(try runToExit(pauseMachine)))
            } catch {
                pauseResult.set(.failure(error))
            }
            pauseRunCompleted.signal()
        }

        do {
            try capture.waitForMarker("KENRAN_BUTO_STDIN_READY", occurrences: 3, timeout: 5)
        } catch {
            pauseMachine.stop()
            _ = pauseRunCompleted.wait(timeout: .now() + .seconds(1))
            throw error
        }

        let pauseCompleted = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            pauseMachine.pause()
            pauseCompleted.signal()
        }
        guard pauseCompleted.wait(timeout: .now() + .seconds(5)) == .success else {
            pauseMachine.stop()
            _ = pauseRunCompleted.wait(timeout: .now() + .seconds(1))
            preconditionFailure("GuestMachine.pause did not suspend blocked read(0)")
        }
        guard pauseRunCompleted.wait(timeout: .now() + .seconds(5)) == .success else {
            preconditionFailure("Guest execution did not finish after GuestMachine.pause")
        }
        guard let pauseOutcome = pauseResult.get() else {
            preconditionFailure("Paused guest did not publish its execution result")
        }
        switch pauseOutcome {
        case .success(let exit):
            precondition(exit == .interrupted, "Paused guest did not side-exit cleanly")
        case .failure(let error):
            throw error
        }
        precondition(pauseMachine.state == .paused, "GuestMachine.pause did not preserve paused state")
        precondition(pauseMachine.memory.allocatedPageCount > 0,
                     "GuestMachine.pause unexpectedly cleared guest memory")
        let pausedCompletionCount = capture.guestStdout().components(separatedBy: "KENRAN_BUTO_STDIN_OK").count - 1
        precondition(pausedCompletionCount == 1, "Paused guest completed its blocked read before resume")

        let resumeInput = Data("resume\n".utf8)
        precondition(pauseMachine.enqueueStandardInput(resumeInput) == resumeInput.count,
                     "Paused guest rejected input queued before resume")
        precondition(pauseMachine.resume(), "GuestMachine.resume did not resume the paused guest")
        let resumedExit = try runToExit(pauseMachine)
        precondition(resumedExit == .exited(0), "Paused guest did not resume its original read(0)")
        try capture.waitForMarker("KENRAN_BUTO_STDIN_OK", occurrences: 2, timeout: 5)
        let resumedOutput = capture.guestStdout()
        precondition(resumedOutput.contains("KENRAN_BUTO_STDIN_ECHO:resume\n"),
                     "Paused guest did not echo input after re-executing read(0)")
        let resumedCompletionCount = resumedOutput.components(separatedBy: "KENRAN_BUTO_STDIN_OK").count - 1
        precondition(resumedCompletionCount == 2, "Paused guest did not emit exactly one completion marker after resume")
        pauseMachine.stop()
        precondition(pauseMachine.memory.allocatedPageCount == 0,
                     "GuestMachine.stop did not release pages after pause/resume")

        let fileSystemRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kenran-fileio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: fileSystemRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fileSystemRoot) }
        let fixtureURL = fileSystemRoot.appendingPathComponent("sample.txt")
        try Data("KENRAN_BUTO_FILE_IO_OK\n".utf8).write(to: fixtureURL)

        let fileSystemProbe = LinuxGuestFileSystem()
        try fileSystemProbe.configure(rootDirectory: fileSystemRoot, workingDirectory: fileSystemRoot)
        let atCurrentWorkingDirectory = UInt64(bitPattern: Int64(-100))
        let openedFixture = fileSystemProbe.openAt(
            directoryDescriptor: atCurrentWorkingDirectory,
            path: "/sample.txt",
            flags: 0,
            mode: 0
        )
        precondition(openedFixture >= 3, "Guest filesystem could not open a file inside its root")
        precondition(fileSystemProbe.close(fd: UInt64(openedFixture)) == 0,
                     "Guest filesystem could not close an opened file")
        let nestedDirectory = fileSystemRoot.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        precondition(fileSystemProbe.changeDirectory("nested") == 0,
                     "Guest filesystem could not change its virtual working directory")
        precondition(fileSystemProbe.currentWorkingDirectoryData() == Data("/nested\0".utf8),
                     "Guest getcwd path did not remain inside the sandbox root")
        precondition(fileSystemProbe.changeDirectory("..") == 0,
                     "Guest filesystem could not move from a nested directory to its parent")
        precondition(fileSystemProbe.changeDirectory("..") == -13,
                     "Guest filesystem allowed its working directory to escape the sandbox root")

        let appendURL = fileSystemRoot.appendingPathComponent("append.txt")
        try Data("before".utf8).write(to: appendURL)
        let appendDescriptor = fileSystemProbe.openAt(
            directoryDescriptor: atCurrentWorkingDirectory,
            path: "/append.txt",
            flags: 1 | 0x400,
            mode: 0
        )
        precondition(appendDescriptor >= 3, "Guest filesystem could not open a file with O_APPEND")
        precondition(fileSystemProbe.seek(fd: UInt64(appendDescriptor), offset: 0, whence: 0) == 0,
                     "Guest lseek could not reset the O_APPEND descriptor offset")
        precondition(fileSystemProbe.write(fd: UInt64(appendDescriptor), data: Data("after".utf8)) == 5,
                     "Guest filesystem O_APPEND write failed")
        precondition(fileSystemProbe.close(fd: UInt64(appendDescriptor)) == 0,
                     "Guest filesystem could not close its appended file")
        let appendedContents = try Data(contentsOf: appendURL)
        precondition(appendedContents == Data("beforeafter".utf8),
                     "Guest O_APPEND did not preserve existing file contents")
        precondition(fileSystemProbe.openAt(
            directoryDescriptor: atCurrentWorkingDirectory,
            path: "../outside.txt",
            flags: 0,
            mode: 0
        ) == -13, "Guest filesystem allowed parent-directory traversal")
        let outsideURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kenran-outside-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: outsideURL) }
        try Data("outside".utf8).write(to: outsideURL)
        try FileManager.default.createSymbolicLink(
            atPath: fileSystemRoot.appendingPathComponent("escape").path,
            withDestinationPath: "../\(outsideURL.lastPathComponent)"
        )
        precondition(fileSystemProbe.openAt(
            directoryDescriptor: atCurrentWorkingDirectory,
            path: "/escape",
            flags: 0,
            mode: 0
        ) == -40, "Guest filesystem followed a symbolic link outside its root")
        fileSystemProbe.reset()
        try FileManager.default.removeItem(at: fixtureURL)
        precondition(!FileManager.default.fileExists(atPath: fixtureURL.path),
                     "File-I/O smoke guest must start without a companion sample.txt file")

        let fileSystemAOT = NoJITFallbackAOTExecutor()
        let fileSystemMachine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: fileSystemAOT
        )
        precondition(fileSystemMachine.memory.isAvailable, "Native file-I/O GuestMemory initialization failed")
        let fileSystemImage = try fileSystemMachine.loadELFImage(
            at: fileIOGuestURL,
            workingDirectory: fileSystemRoot
        )
        precondition(fileSystemImage.entryPoint == 0x401000, "Unexpected file-I/O smoke entry point")
        let fileSystemExit = try runToExit(fileSystemMachine)
        precondition(fileSystemExit == .exited(0), "Guest file-I/O smoke did not exit with status 0")
        precondition(fileSystemAOT.availabilityChecks > 0,
                     "GuestMachine did not check AOT availability on the no-JIT path")
        precondition(fileSystemAOT.executeAttempts == 0,
                     "GuestMachine attempted AOT execution after AOT reported unavailable")
        try capture.waitForMarker("KENRAN_BUTO_FILE_IO_CREATED", timeout: 5)
        precondition(capture.guestStdout().contains("KENRAN_BUTO_FILE_IO_CREATED\n"),
                     "First guest launch did not create its persistent file")
        precondition(FileManager.default.fileExists(atPath: fixtureURL.path),
                     "Guest openat(O_CREAT|O_EXCL) did not create sample.txt in its per-game sandbox")
        let guestCreatedContents = try Data(contentsOf: fixtureURL)
        precondition(guestCreatedContents == Data("KENRAN_BUTO_FILE_IO_OK\n".utf8),
                     "First guest launch did not persist the expected file contents")
        fileSystemMachine.stop()
        precondition(fileSystemMachine.memory.allocatedPageCount == 0,
                     "Guest file-I/O stop did not release native guest pages")

        let persistenceAOT = NoJITFallbackAOTExecutor()
        let persistenceMachine = GuestMachine(
            configuration: configuration,
            memorySize: UInt64(64 * 1024 * 1024),
            aotExecutor: persistenceAOT
        )
        precondition(persistenceMachine.memory.isAvailable,
                     "Native persistence GuestMemory initialization failed")
        let persistenceImage = try persistenceMachine.loadELFImage(
            at: fileIOGuestURL,
            workingDirectory: fileSystemRoot
        )
        precondition(persistenceImage.entryPoint == 0x401000,
                     "Unexpected persistent file-I/O smoke entry point")
        let persistenceExit = try runToExit(persistenceMachine)
        precondition(persistenceExit == .exited(0),
                     "Second guest launch did not read its persistent file successfully")
        precondition(persistenceAOT.availabilityChecks > 0,
                     "Second GuestMachine did not check AOT availability on the no-JIT path")
        precondition(persistenceAOT.executeAttempts == 0,
                     "Second GuestMachine attempted AOT execution after AOT reported unavailable")
        try capture.waitForMarker("KENRAN_BUTO_FILE_IO_PERSISTED", timeout: 5)
        let persistentOutput = capture.guestStdout()
        precondition(persistentOutput.contains("KENRAN_BUTO_FILE_IO_OK\n"),
                     "Second guest launch did not read back the first launch's file contents")
        precondition(persistentOutput.contains("KENRAN_BUTO_FILE_IO_PERSISTED\n"),
                     "Second guest launch did not emit its persistent-state marker")
        let persistedContents = try Data(contentsOf: fixtureURL)
        precondition(persistedContents == Data("KENRAN_BUTO_FILE_IO_OK\n".utf8),
                     "Second guest launch changed the persistent file contents")
        persistenceMachine.stop()
        precondition(persistenceMachine.memory.allocatedPageCount == 0,
                     "Second guest file-I/O stop did not release native guest pages")
        print("C-backed GuestMachine created a sandboxed file, then reopened and read it on a second launch")
        print("Both file-I/O launches completed through interpreter fallback with AOT unavailable")
        print("Guest filesystem traversal and symlink escapes were rejected")
        print("C-backed GuestMachine paused and resumed blocked read(0) without delivering EINTR")
        print("C-backed GuestMachine loaded, ran twice, captured stdout and released guest pages")
        try testBackendSwitchRestoresLinuxProcessContext()
        try testBuiltInLinuxRuntimeSelfTest()
        try testBuiltInSSE2HybridFallback()
        try testBuiltInScalarSSEFallback()
        try testBuiltInPackedSSE2Fallback()
        try testBuiltInAtomicInstructionFallback()
        try testBuiltInSynchronousSignalDelivery()
    }
}
