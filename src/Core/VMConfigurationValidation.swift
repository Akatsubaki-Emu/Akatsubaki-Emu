import Foundation
#if os(iOS) || os(tvOS)
import os
#endif

/// Validates resource requests before the engine allocates guest RAM or prepares
/// a native backend. These limits are safety bounds, not a promise that the
/// host device can sustain the requested configuration.
extension VMConfiguration {
    enum ValidationError: LocalizedError, Equatable {
        case emptyName
        case unsupportedArchitecture(VMConfiguration.Architecture)
        case unsupportedGPU(VMConfiguration.GPUModel)
        case memoryOutOfRange(Int)
        case insufficientAvailableMemory(requestedMB: Int, availableMB: Int, reserveMB: Int)
        case cpuCountOutOfRange(Int)
        case invalidResolution(width: Int, height: Int)
        case invalidFrameRate(Int)

        var errorDescription: String? {
            switch self {
            case .emptyName:
                return "Give this VM a name before starting it."
            case .unsupportedArchitecture(let architecture):
                return "The current QEMU launch profile only supports x86-64 guests; \(architecture.rawValue) is not wired to a compatible machine yet."
            case .unsupportedGPU(let gpu):
                return "The current iOS QEMU build only enables the non-GL VirtIO GPU path; \(gpu.rawValue) has not been verified."
            case .memoryOutOfRange(let value):
                return "VM memory must be between 256 MB and 16384 MB (requested: \(value) MB)."
            case .insufficientAvailableMemory(let requested, let available, let reserve):
                return "The app currently has \(available) MB available; this VM requests \(requested) MB of guest RAM plus a \(reserve) MB host reserve. Reduce guest RAM or close other apps and retry."
            case .cpuCountOutOfRange(let value):
                return "The virtual CPU count must be between 1 and 16 (requested: \(value))."
            case .invalidResolution(let width, let height):
                return "Display dimensions must be between 320×240 and 8192×8192 and fit the 64 MiB framebuffer limit (requested: \(width)×\(height))."
            case .invalidFrameRate(let value):
                return "The target frame rate must be 24–120 FPS, or 0 for the display maximum (requested: \(value))."
            }
        }
    }

    func validateForStart(availableMemoryBytes: UInt64? = nil) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.emptyName
        }
        guard architecture == .x86_64 else {
            throw ValidationError.unsupportedArchitecture(architecture)
        }
        if gpu != .virtioGPU {
            throw ValidationError.unsupportedGPU(gpu)
        }
        guard (256...16384).contains(memoryMB) else {
            throw ValidationError.memoryOutOfRange(memoryMB)
        }
        let availableBytes = availableMemoryBytes ?? Self.currentAvailableMemoryBytes
        if let availableBytes {
            let availableMB = Int(availableBytes / 1_048_576)
            let reserveMB = max(512, memoryMB / 4)
            guard availableMB >= memoryMB + reserveMB else {
                throw ValidationError.insufficientAvailableMemory(
                    requestedMB: memoryMB, availableMB: availableMB, reserveMB: reserveMB
                )
            }
        }
        guard (1...16).contains(cpuCount) else {
            throw ValidationError.cpuCountOutOfRange(cpuCount)
        }
        guard (320...8192).contains(displayWidth),
              (240...8192).contains(displayHeight) else {
            throw ValidationError.invalidResolution(width: displayWidth, height: displayHeight)
        }
        // The loopback VNC receiver and Metal upload path are capped at 64 MiB.
        let framebufferBytes = UInt64(displayWidth) * UInt64(displayHeight) * 4
        guard framebufferBytes <= 64 * 1024 * 1024 else {
            throw ValidationError.invalidResolution(width: displayWidth, height: displayHeight)
        }
        guard displayFPS == 0 || (24...120).contains(displayFPS) else {
            throw ValidationError.invalidFrameRate(displayFPS)
        }
    }

    private static var currentAvailableMemoryBytes: UInt64? {
#if os(iOS) || os(tvOS)
        return UInt64(os_proc_available_memory())
#else
        return nil
#endif
    }
}
