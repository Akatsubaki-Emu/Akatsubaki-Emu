import Foundation

/// Produces a deterministic, self-contained x86-64 ELF used by the in-app runtime smoke test.
/// It writes one line through Linux write(1, ...) and halts; it does not execute host code.
enum LinuxRuntimeSmokeGuest {
    static let outputText = "Kenran Butō: built-in Linux static ELF self-test passed.\n"

    static func makeELF() -> Data {
        let loadAddress: UInt64 = 0x400000
        let entryPoint = loadAddress + 0x200
        let outputAddress = loadAddress + 0x300
        let output = Array(outputText.utf8)
        var bytes = [UInt8](repeating: 0, count: 4096)

        bytes[0...3] = [0x7F, 0x45, 0x4C, 0x46]
        bytes[4] = 2
        bytes[5] = 1
        bytes[6] = 1
        put16(2, at: 16, in: &bytes)       // ET_EXEC
        put16(62, at: 18, in: &bytes)     // EM_X86_64
        put32(1, at: 20, in: &bytes)
        put64(entryPoint, at: 24, in: &bytes)
        put64(64, at: 32, in: &bytes)     // Program-header table
        put16(64, at: 52, in: &bytes)
        put16(56, at: 54, in: &bytes)
        put16(1, at: 56, in: &bytes)

        put32(1, at: 64, in: &bytes)      // PT_LOAD
        put32(5, at: 68, in: &bytes)      // PF_R | PF_X
        put64(0, at: 72, in: &bytes)
        put64(loadAddress, at: 80, in: &bytes)
        put64(loadAddress, at: 88, in: &bytes)
        put64(4096, at: 96, in: &bytes)
        put64(4096, at: 104, in: &bytes)
        put64(4096, at: 112, in: &bytes)

        let length = UInt32(output.count)
        let code: [UInt8] = [
            0xB8, 0x01, 0x00, 0x00, 0x00,                         // mov eax, SYS_write
            0xBF, 0x01, 0x00, 0x00, 0x00,                         // mov edi, stdout
            0xBE, 0x00, 0x03, 0x40, 0x00,                         // mov esi, outputAddress
            0xBA, UInt8(truncatingIfNeeded: length), 0x00, 0x00, 0x00, // mov edx, output length
            0x0F, 0x05,                                           // syscall
            0xF4                                                    // hlt
        ]
        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x300..<(0x300 + output.count), with: output)
        return Data(bytes)
    }

    private static func put16(_ value: UInt16, at offset: Int, in bytes: inout [UInt8]) {
        bytes[offset] = UInt8(truncatingIfNeeded: value)
        bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    private static func put32(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for shift in 0..<4 {
            bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8))
        }
    }

    private static func put64(_ value: UInt64, at offset: Int, in bytes: inout [UInt8]) {
        for shift in 0..<8 {
            bytes[offset + shift] = UInt8(truncatingIfNeeded: value >> (shift * 8))
        }
    }
}
