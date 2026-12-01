import Foundation

/// CPU backend boundary. A real emulator implementation must be supplied.
protocol GuestCPUBackend: AnyObject {
    var architecture: VMConfiguration.Architecture { get }
    var instructionCount: UInt64 { get }
    func reset(entryPoint: UInt64) throws
    func setInitialStackPointer(_ pointer: UInt64) throws
    func configureLinuxProcess(programBreak: UInt64, stackBase: UInt64) throws
    func run(maxInstructions: UInt64) throws -> GuestCPUExit
    func requestStop()
    func requestPause()
    func resume()
}

/// Linux user-mode process services supplied by the selected x86-64 engine.
/// Dynamic translators implement this contract instead of being special-cased
/// as the diagnostic interpreter by GuestMachine.
protocol GuestLinuxUserModeBackend: GuestCPUBackend {
    func setInitialFSBase(_ base: UInt64) throws
    func configureLinuxFileSystem(rootDirectory: URL, workingDirectory: URL) throws
    func resetLinuxFileSystem()
    func enqueueStandardInput(_ data: Data) -> Int
    func closeStandardInput()
}

extension X86_64Interpreter: GuestLinuxUserModeBackend {}

enum GuestCPUExit: Equatable {
    case instructionLimit
    case halted
    case exited(Int32)
    case interrupted
    case unsupportedInstruction(address: UInt64)
    case memoryFault(address: UInt64)
    case divideError(address: UInt64)
    case backendUnavailable(String)
}

enum GuestEngineError: LocalizedError {
    case invalidInstructionBudget
    case backendNotInstalled(VMConfiguration.Architecture)
    case memoryUnavailable
    case invalidState(String)

    var errorDescription: String? {
        switch self {
        case .invalidInstructionBudget:
            return "The guest CPU instruction budget must be greater than zero."
        case .backendNotInstalled(let architecture):
            return "No guest CPU backend is installed for \(architecture.rawValue)."
        case .memoryUnavailable:
            return "Native guest memory could not be allocated on this device."
        case .invalidState(let detail):
            return detail
        }
    }
}

final class GuestMachine {
    enum State: Equatable {
        case stopped, configured, running, paused, failed(String)
    }

    let configuration: VMConfiguration
    let memory: GuestMemory
    /// Host services available to a future CPU/network backend adapter.
    let hostBridge = HostDeviceBridge.shared
    private(set) var state: State = .stopped
    private(set) var initializationError: GuestEngineError?
    private(set) var lastExit: GuestCPUExit?
    private var cpu: GuestCPUBackend?
    private var hasLoadedImage = false
    /// Backend replacement is safe only before guest-visible process state exists.
    private var hasExecutedImage = false
    private var loadedEntryPoint: UInt64?
    private var initialStackPointer: UInt64?
    private var initialProgramBreak: UInt64?
    private var initialStackBase: UInt64?
    private var initialFSBase: UInt64?
    private var initialGuestDirectory: URL?
    private let executionLock = NSLock()
    private let activeCPULock = NSLock()
    private var activeCPU: GuestCPUBackend?
    private var pendingStopRequested = false
    private var pendingPauseRequested = false
    private let inputBackendLock = NSLock()
    private var linuxInputBackend: GuestLinuxUserModeBackend?

    private static func alignGuestAddress(_ address: UInt64) throws -> UInt64 {
        let (sum, overflow) = address.addingReportingOverflow(4095)
        guard !overflow else { throw GuestEngineError.invalidState("The ELF image end address overflows the guest address space.") }
        return sum & ~UInt64(4095)
    }

    private func withExecutionLock<T>(_ body: () throws -> T) rethrows -> T {
        executionLock.lock()
        defer { executionLock.unlock() }
        return try body()
    }

    private func setActiveCPU(_ backend: GuestCPUBackend?) {
        activeCPULock.lock()
        activeCPU = backend
        let shouldStop = backend != nil && pendingStopRequested
        let shouldPause = backend != nil && pendingPauseRequested && !shouldStop
        if backend != nil {
            pendingStopRequested = false
            pendingPauseRequested = false
        }
        activeCPULock.unlock()
        if shouldStop {
            backend?.requestStop()
        } else if shouldPause {
            backend?.requestPause()
        }
    }

    private func clearPendingPauseRequest() {
        activeCPULock.lock()
        pendingPauseRequested = false
        activeCPULock.unlock()
    }

    private func clearPendingExecutionRequests() {
        activeCPULock.lock()
        pendingStopRequested = false
        pendingPauseRequested = false
        activeCPULock.unlock()
    }

    /// Requests interruption without waiting for executionLock, which is held
    /// for the duration of runBatch. A pending request is consumed if the CPU
    /// enters its active window immediately after this check.
    @discardableResult
    private func requestActiveStop() -> Bool {
        activeCPULock.lock()
        let backend = activeCPU
        if backend == nil {
            pendingStopRequested = true
            pendingPauseRequested = false
        }
        activeCPULock.unlock()
        backend?.requestStop()
        return backend != nil
    }

    /// Requests a non-destructive pause. A blocked syscall is retried at its
    /// original guest instruction after resume.
    @discardableResult
    private func requestActivePause() -> Bool {
        activeCPULock.lock()
        let backend = activeCPU
        if backend == nil && !pendingStopRequested {
            pendingPauseRequested = true
        }
        activeCPULock.unlock()
        backend?.requestPause()
        return backend != nil
    }

    init(configuration: VMConfiguration, memorySize: UInt64? = nil, aotExecutor: KenranButoAOTExecuting? = nil) {
        self.configuration = configuration
        // Keep malformed or imported configurations from overflowing the
        // byte conversion or requesting unbounded host memory in this prototype.
        let maximumGuestBytes: UInt64 = 16 * 1024 * 1024 * 1024
        let requestedMB = min(max(configuration.memoryMB, 256), 16_384)
        let defaultSize = UInt64(requestedMB) * 1024 * 1024
        let requestedSize = memorySize.map { min(max($0, GuestMemory.pageSize), maximumGuestBytes) } ?? defaultSize
        self.memory = GuestMemory(size: requestedSize)
        guard self.memory.isAvailable else {
            let error = GuestEngineError.memoryUnavailable
            self.initializationError = error
            self.state = .failed(error.localizedDescription)
            return
        }
        // Ship the small x86-64 interpreter as the first runnable backend.
        // Other architectures still require a compatible backend integration.
        if configuration.architecture == .x86_64 {
            let interpreter = X86_64Interpreter(memory: self.memory, aotExecutor: aotExecutor)
            self.cpu = interpreter
            self.linuxInputBackend = interpreter
            self.state = .configured
        } else {
            let error = GuestEngineError.backendNotInstalled(configuration.architecture)
            self.initializationError = error
            self.state = .failed(error.localizedDescription)
        }
    }

    /// Host device details for a guest RPC adapter. This is not guest-visible
    /// until a backend implements a transport (virtio-serial or a virtual NIC).
    func hostDeviceInfo() -> HostDeviceBridge.DeviceInfo {
        hostBridge.deviceInfo()
    }

    func readHostSharedFile(relativePath: String) throws -> Data {
        try hostBridge.readSharedFile(relativePath: relativePath)
    }

    func writeHostSharedFile(_ data: Data, relativePath: String) throws {
        try hostBridge.writeSharedFile(data, relativePath: relativePath)
    }

    @discardableResult
    func enqueueStandardInput(_ data: Data) -> Int {
        inputBackendLock.lock()
        let backend = linuxInputBackend
        inputBackendLock.unlock()
        return backend?.enqueueStandardInput(data) ?? 0
    }

    func closeStandardInput() {
        inputBackendLock.lock()
        let backend = linuxInputBackend
        inputBackendLock.unlock()
        backend?.closeStandardInput()
    }

    func installCPUBackend(_ backend: GuestCPUBackend) throws {
        guard memory.isAvailable else { throw GuestEngineError.memoryUnavailable }
        guard backend.architecture == configuration.architecture else {
            throw GuestEngineError.backendNotInstalled(configuration.architecture)
        }
        try withExecutionLock {
            if hasLoadedImage {
                guard !hasExecutedImage else {
                    throw GuestEngineError.invalidState("A guest CPU backend cannot be replaced after execution starts; reset or reload the guest first.")
                }
                guard let loadedEntryPoint, cpu != nil,
                      let linuxBackend = backend as? GuestLinuxUserModeBackend else {
                    throw GuestEngineError.invalidState("The selected CPU backend does not implement the Linux user-mode process contract.")
                }
                // Prepare the replacement backend completely before stopping or
                // mutating the currently installed backend. A failed adapter
                // setup must leave the existing guest session usable.
                try backend.reset(entryPoint: loadedEntryPoint)
                if let initialStackPointer { try backend.setInitialStackPointer(initialStackPointer) }
                if let initialProgramBreak, let initialStackBase {
                    try backend.configureLinuxProcess(programBreak: initialProgramBreak, stackBase: initialStackBase)
                }
                if let initialFSBase {
                    try linuxBackend.setInitialFSBase(initialFSBase)
                }
                if let initialGuestDirectory {
                    try linuxBackend.configureLinuxFileSystem(
                        rootDirectory: initialGuestDirectory,
                        workingDirectory: initialGuestDirectory
                    )
                }
            }
            cpu?.requestStop()
            backend.resume()
            cpu = backend
            inputBackendLock.lock()
            linuxInputBackend = backend as? GuestLinuxUserModeBackend
            inputBackendLock.unlock()
            state = .configured
            initializationError = nil
            lastExit = nil
        }
    }

    /// Loads an ELF64 image into guest memory and initializes the CPU at its
    /// entry point. Loading requires a compatible, real CPU backend to be installed.
    @discardableResult
    func loadELFImage(at url: URL, arguments: [String] = [], environment: [String: String] = [:],
                      workingDirectory: URL? = nil) throws -> ELF64Loader.Image {
        guard memory.isAvailable else { throw GuestEngineError.memoryUnavailable }
        return try withExecutionLock {
            guard let cpu else {
                let error = GuestEngineError.backendNotInstalled(configuration.architecture)
                state = .failed(error.localizedDescription)
                throw error
            }
            do {
                hasLoadedImage = false
                hasExecutedImage = false
                loadedEntryPoint = nil
                initialStackPointer = nil
                initialProgramBreak = nil
                initialStackBase = nil
                initialFSBase = nil
                initialGuestDirectory = nil
                guard configuration.architecture == .x86_64 else {
                    throw GuestEngineError.backendNotInstalled(configuration.architecture)
                }
                guard let linuxBackend = cpu as? GuestLinuxUserModeBackend else {
                    throw GuestEngineError.invalidState("The selected CPU backend does not implement the Linux user-mode process contract.")
                }
                try cpu.reset(entryPoint: 0)
                let image = try ELF64Loader().load(url, into: memory,
                                                   expectedArchitecture: configuration.architecture)
                let stackBuilder = LinuxProcessStackBuilder()
                let stack = try stackBuilder.build(
                    executablePath: url.path,
                    arguments: arguments,
                    environment: environment,
                    memory: memory,
                    entryPoint: image.entryPoint,
                    programHeaders: .init(address: image.programHeaderAddress,
                                          entrySize: image.programHeaderEntrySize,
                                          count: image.programHeaderCount),
                    maximumImageAddress: image.maximumGuestAddress
                )
                try cpu.reset(entryPoint: image.entryPoint)
                try cpu.setInitialStackPointer(stack.stackPointer)
                if let fsBase = image.initialFSBase { try linuxBackend.setInitialFSBase(fsBase) }
                let programBreak = try Self.alignGuestAddress(image.maximumGuestAddress)
                try cpu.configureLinuxProcess(programBreak: programBreak, stackBase: stack.stackBase)
                let guestDirectory = workingDirectory ?? url.deletingLastPathComponent()
                try linuxBackend.configureLinuxFileSystem(
                    rootDirectory: guestDirectory,
                    workingDirectory: guestDirectory
                )
                initialStackPointer = stack.stackPointer
                initialProgramBreak = programBreak
                initialStackBase = stack.stackBase
                initialFSBase = image.initialFSBase
                initialGuestDirectory = guestDirectory
                loadedEntryPoint = image.entryPoint
                hasLoadedImage = true
                lastExit = nil
                state = .configured
                return image
            } catch {
                memory.clear()
                initialFSBase = nil
                initialGuestDirectory = nil
                _ = try? cpu.reset(entryPoint: 0)
                state = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    /// Resets CPU registers only. Loaded guest memory is deliberately preserved.
    func reset(entryPoint: UInt64) throws {
        guard memory.isAvailable else { throw GuestEngineError.memoryUnavailable }
        try withExecutionLock {
            guard hasLoadedImage else {
                throw GuestEngineError.invalidState("Load a valid ELF image before resetting the guest CPU.")
            }
            guard let cpu else {
                let error = GuestEngineError.backendNotInstalled(configuration.architecture)
                state = .failed(error.localizedDescription)
                throw error
            }
            do {
                try cpu.reset(entryPoint: entryPoint)
                if let initialStackPointer { try cpu.setInitialStackPointer(initialStackPointer) }
                if let initialFSBase {
                    guard let linuxBackend = cpu as? GuestLinuxUserModeBackend else {
                        throw GuestEngineError.invalidState("The selected CPU backend does not implement the Linux user-mode process contract.")
                    }
                    try linuxBackend.setInitialFSBase(initialFSBase)
                }
                if let initialGuestDirectory, let linuxBackend = cpu as? GuestLinuxUserModeBackend {
                    try linuxBackend.configureLinuxFileSystem(
                        rootDirectory: initialGuestDirectory,
                        workingDirectory: initialGuestDirectory
                    )
                }
                if let initialProgramBreak, let initialStackBase {
                    try cpu.configureLinuxProcess(programBreak: initialProgramBreak, stackBase: initialStackBase)
                }
                loadedEntryPoint = entryPoint
                hasExecutedImage = false
                lastExit = nil
                state = .configured
            } catch {
                state = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    /// A caller can pause between bounded execution batches as well.
    /// Pausing preserves guest registers and memory; resume retries an interrupted syscall.
    @discardableResult
    func runBatch(maxInstructions: UInt64) throws -> GuestCPUExit {
        guard maxInstructions > 0 else { throw GuestEngineError.invalidInstructionBudget }
        guard memory.isAvailable else { throw GuestEngineError.memoryUnavailable }
        return try withExecutionLock {
            guard hasLoadedImage else {
                throw GuestEngineError.invalidState("Load a valid ELF image before running the guest CPU.")
            }
            guard state == .configured else {
                throw GuestEngineError.invalidState("The guest must be configured before running; resume a paused guest or load/reset an image first.")
            }
            guard let cpu else {
                let error = GuestEngineError.backendNotInstalled(configuration.architecture)
                state = .failed(error.localizedDescription)
                throw error
            }

            setActiveCPU(cpu)
            defer { setActiveCPU(nil) }
            hasExecutedImage = true
            state = .running
            do {
                let exit = try cpu.run(maxInstructions: maxInstructions)
                lastExit = exit
                switch exit {
                case .instructionLimit: state = .configured
                case .interrupted: state = .paused
                case .halted, .exited(_): state = .stopped
                case .unsupportedInstruction, .memoryFault, .divideError, .backendUnavailable:
                    state = .failed(String(describing: exit))
                }
                return exit
            } catch {
                state = .failed(error.localizedDescription)
                throw error
            }
        }
    }

    /// Requests a pause without waiting for the current instruction batch.
    /// The run loop acknowledges it as an interrupted exit.
    func requestPause() {
        _ = requestActivePause()
    }

    func pause() {
        // Preserve a blocked guest read: it is retried from the same RIP on resume.
        requestPause()
        withExecutionLock {
            if state == .configured {
                state = .paused
            }
            clearPendingPauseRequest()
        }
    }

    /// Signals the active interpreter without waiting for its execution lock.
    func requestStop() {
        _ = requestActiveStop()
    }

    func stop() {
        requestStop()
        withExecutionLock {
            cpu?.requestStop()
            (cpu as? GuestLinuxUserModeBackend)?.resetLinuxFileSystem()
            memory.clear()
            hasLoadedImage = false
            hasExecutedImage = false
            loadedEntryPoint = nil
            initialStackPointer = nil
            initialProgramBreak = nil
            initialStackBase = nil
            initialFSBase = nil
            initialGuestDirectory = nil
            state = .stopped
            lastExit = nil
            clearPendingExecutionRequests()
        }
    }

    /// Resumes a paused interpreter without resetting registers or guest memory.
    @discardableResult
    func resume() -> Bool {
        withExecutionLock {
            guard state == .paused, let cpu else { return false }
            cpu.resume()
            state = .configured
            return true
        }
    }

}
