// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum LinuxRuntimeSmokeGuest {
    static let outputText = "KENRAN_BUTO_RUNTIME_OK\n"

    static func makeELF() -> Data {
        let output = Array(outputText.utf8)
        let fileSize = 0x1000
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
        store16(1, at: 56, in: &bytes) // one PT_LOAD
        store16(64, at: 58, in: &bytes) // ELF64 section-header entry size

        store32(1, at: 64, in: &bytes) // PT_LOAD
        store32(7, at: 68, in: &bytes) // PF_R | PF_W | PF_X (uname writes its result)
        store64(0, at: 72, in: &bytes) // file offset
        store64(0x400000, at: 80, in: &bytes) // virtual address
        store64(0, at: 88, in: &bytes) // physical address
        store64(UInt64(fileSize), at: 96, in: &bytes) // file size
        store64(UInt64(fileSize), at: 104, in: &bytes) // memory size
        store64(0x1000, at: 112, in: &bytes) // alignment

        // uname(0x400400), then write sysname, machine and marker, then exit(0).
        let code: [UInt8] = [
            0xB8, 0x3F, 0x00, 0x00, 0x00,             // mov eax, 63 (uname)
            0xBF, 0x00, 0x04, 0x40, 0x00,             // mov edi, 0x400400
            0x0F, 0x05,                               // syscall
            0xB8, 0x01, 0x00, 0x00, 0x00,             // mov eax, 1 (write)
            0xBF, 0x01, 0x00, 0x00, 0x00,             // mov edi, 1 (stdout)
            0xBE, 0x00, 0x04, 0x40, 0x00,             // mov esi, 0x400400 (sysname)
            0xBA, 0x05, 0x00, 0x00, 0x00,             // mov edx, 5
            0x0F, 0x05,                               // syscall
            0xB8, 0x01, 0x00, 0x00, 0x00,             // mov eax, 1 (write)
            0xBF, 0x01, 0x00, 0x00, 0x00,             // mov edi, 1 (stdout)
            0xBE, 0x04, 0x05, 0x40, 0x00,             // mov esi, 0x400504 (machine)
            0xBA, 0x06, 0x00, 0x00, 0x00,             // mov edx, 6
            0x0F, 0x05,                               // syscall
            0xB8, 0x01, 0x00, 0x00, 0x00,             // mov eax, 1 (write)
            0xBF, 0x01, 0x00, 0x00, 0x00,             // mov edi, 1 (stdout)
            0xBE, 0x00, 0x03, 0x40, 0x00,             // mov esi, 0x400300 (marker)
            0xBA, UInt8(truncatingIfNeeded: output.count), 0x00, 0x00, 0x00, // mov edx, marker length
            0x0F, 0x05,                               // syscall
            0xB8, 0x3C, 0x00, 0x00, 0x00,             // mov eax, 60 (exit)
            0x31, 0xFF,                               // xor edi, edi (status 0)
            0x0F, 0x05                                // syscall
        ]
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
