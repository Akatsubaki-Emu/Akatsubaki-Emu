// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum LinuxRuntimeSmokeGuest {
    static let outputText = "KENRAN_BUTO_RUNTIME_OK\n"

    static func makeELF() -> Data {
        let output = Array(outputText.utf8)
        let fileSize = 0x1001
        let dataAddress: UInt32 = 0x401000
        let machineAddress = dataAddress + 260
        let markerAddress: UInt32 = 0x400300
        var bytes = [UInt8](repeating: 0, count: fileSize)

        bytes.replaceSubrange(0..<16, with: [
            0x7F, 0x45, 0x4C, 0x46, // ELF magic
            0x02, 0x01, 0x01, 0x00, // ELF64, little-endian, current version, System V
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ])
        store16(2, at: 16, in: &bytes) // ET_EXEC
        store16(62, at: 18, in: &bytes) // EM_X86_64
        store32(1, at: 20, in: &bytes) // EV_CURRENT
        store64(0x400200, at: 24, in: &bytes) // entry
        store64(64, at: 32, in: &bytes) // program-header table
        store16(64, at: 52, in: &bytes) // ELF header size
        store16(56, at: 54, in: &bytes) // program-header entry size
        store16(2, at: 56, in: &bytes) // two PT_LOAD segments
        store16(64, at: 58, in: &bytes) // ELF64 section-header entry size

        // RX code/ELF page. Keep executable guest pages non-writable for iOS W^X.
        store32(1, at: 64, in: &bytes) // PT_LOAD
        store32(5, at: 68, in: &bytes) // PF_R | PF_X
        store64(0, at: 72, in: &bytes)
        store64(0x400000, at: 80, in: &bytes)
        store64(0, at: 88, in: &bytes)
        store64(0x1000, at: 96, in: &bytes)
        store64(0x1000, at: 104, in: &bytes)
        store64(0x1000, at: 112, in: &bytes)

        // RW data page. The final file byte is zero; the loader zero-fills the rest.
        store32(1, at: 120, in: &bytes) // PT_LOAD
        store32(6, at: 124, in: &bytes) // PF_R | PF_W
        store64(0x1000, at: 128, in: &bytes)
        store64(UInt64(dataAddress), at: 136, in: &bytes)
        store64(0, at: 144, in: &bytes)
        store64(1, at: 152, in: &bytes)
        store64(0x1000, at: 160, in: &bytes)
        store64(0x1000, at: 168, in: &bytes)

        func movImmediate(_ opcode: UInt8, _ value: UInt32) -> [UInt8] {
            [opcode] + (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }

        // uname(dataAddress), write sysname, machine and marker, then exit(0).
        var code: [UInt8] = []
        code += movImmediate(0xB8, 63) // mov eax, 63 (uname)
        code += movImmediate(0xBF, dataAddress)
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 1) // write sysname
        code += movImmediate(0xBF, 1)
        code += movImmediate(0xBE, dataAddress)
        code += movImmediate(0xBA, 5)
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 1) // write machine
        code += movImmediate(0xBF, 1)
        code += movImmediate(0xBE, machineAddress)
        code += movImmediate(0xBA, 6)
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 1) // write marker
        code += movImmediate(0xBF, 1)
        code += movImmediate(0xBE, markerAddress)
        code += movImmediate(0xBA, UInt32(output.count))
        code += [0x0F, 0x05]
        code += movImmediate(0xB8, 60) // exit(0)
        code += [0x31, 0xFF, 0x0F, 0x05]
        bytes.replaceSubrange(0x200..<(0x200 + code.count), with: code)
        bytes.replaceSubrange(0x300..<(0x300 + output.count), with: output)
        return Data(bytes)
    }

    private static func store16(_ value: UInt16, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<2 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    private static func store32(_ value: UInt32, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    private static func store64(_ value: UInt64, at offset: Int, in bytes: inout [UInt8]) {
        for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
}
